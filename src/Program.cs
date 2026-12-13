// jfplay.exe: opens jfplay: links made by the jfplay userscript in the desktop player chosen in jfplay.ini.
//
// Link format: jfplay:v1/<start position in ms>/<UTF-8 file path as hex>
// Hex keeps the link free of characters that browsers or Windows would escape or misread.
//
//   jfplay.exe jfplay:v1/...         open the file in the player (this is what the browser runs)
//   jfplay.exe --register            make jfplay: links open with this jfplay.exe (current user, no admin)
//   jfplay.exe --unregister          remove that again
//   jfplay.exe --dry-run jfplay:...  print the player and its arguments instead of starting it
//   jfplay.exe                       show status

using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;

namespace Jfplay;

internal static partial class Program
{
    private const string Scheme = "jfplay";
    private const string LinkPrefix = "jfplay:v1/";
    private const string ClassesKey = @"Software\Classes\" + Scheme;
    private const string SettingsFileName = "jfplay.ini";
    private const int MaxHexLength = 2 * 32767 * 4;

    // Folders Jellyfin treats as one video (DVD / Blu-ray structures), in the order they are tried.
    private static readonly string[] DiscEntryFiles =
    [
        @"VIDEO_TS\VIDEO_TS.IFO",
        @"BDMV\index.bdmv",
        "VIDEO_TS.IFO",
        "index.bdmv",
    ];

    private static int Main(string[] args)
    {
        var dryRun = args.Length > 0 && args[0] == "--dry-run";
        if (dryRun)
        {
            args = args[1..];
        }

        try
        {
            switch (args)
            {
                case [var link] when link.StartsWith(Scheme + ":", StringComparison.OrdinalIgnoreCase):
                    return Play(link, dryRun);
                case ["--register"] when !dryRun:
                    Register();
                    return 0;
                case ["--unregister"] when !dryRun:
                    Unregister();
                    return 0;
                default:
                    ShowStatus(dryRun);
                    return 0;
            }
        }
        catch (JfplayException e)
        {
            ReportError(e.Message, dryRun);
            return 1;
        }
        catch (Exception e)
        {
            ReportError("Unexpected error:\n\n" + e, dryRun);
            return 2;
        }
    }

    private static int Play(string link, bool dryRun)
    {
        var (startMs, path) = ParseLink(link);
        var settings = Settings.Load(SettingsPath);
        var target = ResolveMediaTarget(path, settings.AllowNetworkPaths);
        var player = settings.SelectedPlayer;
        var exe = ResolveExecutable(player);
        var arguments = BuildArguments(player, target, startMs, settings.CloseAtEnd);

        if (dryRun)
        {
            WriteConsole(Console.OpenStandardOutput(), exe + "\n" + arguments);
            return 0;
        }

        Process? process;
        try
        {
            process = Process.Start(new ProcessStartInfo(exe, arguments)
            {
                UseShellExecute = false,
                WorkingDirectory = Path.GetDirectoryName(exe)!,
            });
        }
        catch (Win32Exception e)
        {
            throw new JfplayException(
                $"Could not start the player \"{player.Name}\":\n\n{exe}\n\n{e.Message}\n\n" +
                $"The path line in jfplay.ini must point to the player's .exe file:\n\n{SettingsPath}");
        }

        using (process)
        {
            // Let the player come to the front over the browser.
            if (process is not null)
            {
                AllowSetForegroundWindow(process.Id);
            }
        }

        return 0;
    }

    private static string SettingsPath => Path.Combine(AppContext.BaseDirectory, SettingsFileName);

    internal static (long StartMs, string Path) ParseLink(string link)
    {
        if (!link.StartsWith(LinkPrefix, StringComparison.OrdinalIgnoreCase))
        {
            throw new JfplayException(
                "This jfplay link has a format this jfplay.exe does not know.\n" +
                "Update the userscript and jfplay.exe to the same version.\n\n" + Shorten(link));
        }

        var parts = link[LinkPrefix.Length..].TrimEnd('/').Split('/');
        if (parts.Length != 2
            || parts[0].Length is 0 or > 12 || !parts[0].All(char.IsAsciiDigit)
            || parts[1].Length is 0 or > MaxHexLength || parts[1].Length % 2 != 0 || !parts[1].All(char.IsAsciiHexDigit))
        {
            throw new JfplayException("This jfplay link is damaged:\n\n" + Shorten(link));
        }

        try
        {
            var startMs = long.Parse(parts[0], NumberStyles.None, CultureInfo.InvariantCulture);
            var path = new UTF8Encoding(encoderShouldEmitUTF8Identifier: false, throwOnInvalidBytes: true)
                .GetString(Convert.FromHexString(parts[1]));
            return (startMs, path);
        }
        catch (Exception e) when (e is FormatException or OverflowException or DecoderFallbackException)
        {
            throw new JfplayException("This jfplay link is damaged:\n\n" + Shorten(link));
        }
    }

    internal static string ResolveMediaTarget(string path, bool allowNetworkPaths)
    {
        // Windows file names never contain characters below U+0020 or a double quote.
        if (path.Any(c => c < ' ' || c == '"'))
        {
            throw new JfplayException("The file path contains characters jfplay does not accept.");
        }

        var isDrivePath = path.Length >= 3 && char.IsAsciiLetter(path[0]) && path[1] == ':' && path[2] == '\\';
        var isDevicePath = path.StartsWith(@"\\?\", StringComparison.Ordinal) || path.StartsWith(@"\\.\", StringComparison.Ordinal);
        var isUncPath = !isDevicePath && path.StartsWith(@"\\", StringComparison.Ordinal);
        if (isUncPath && !allowNetworkPaths)
        {
            throw new JfplayException(
                "This video is on a network share:\n\n" + Shorten(path) + "\n\n" +
                "Set allow_network_paths = yes in jfplay.ini to allow \\\\server\\share paths.");
        }

        if (!isDrivePath && !isUncPath)
        {
            throw new JfplayException("This is not a local file path:\n\n" + Shorten(path));
        }

        var full = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));

        if (File.Exists(full))
        {
            var extension = Path.GetExtension(full);
            if (!VideoExtensions.Contains(extension))
            {
                throw new JfplayException("jfplay only opens video files, and this is not one:\n\n" + Shorten(full));
            }

            return full;
        }

        if (Directory.Exists(full))
        {
            foreach (var entry in DiscEntryFiles)
            {
                var candidate = Path.Combine(full, entry);
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }

            throw new JfplayException("This folder has no DVD or Blu-ray structure to open:\n\n" + Shorten(full));
        }

        throw new JfplayException(
            "File not found:\n\n" + Shorten(full) + "\n\n" +
            "jfplay opens the file the Jellyfin server sees, so it only works when the server runs on this PC " +
            "(or its paths also exist here).");
    }

    internal static string ResolveExecutable(PlayerSettings player)
    {
        var raw = Environment.ExpandEnvironmentVariables(player.Path.Trim().Trim('"'));
        if (Path.IsPathFullyQualified(raw))
        {
            if (File.Exists(raw))
            {
                return raw;
            }
        }
        else if (raw.Length > 0 && raw.IndexOfAny(['\\', '/', ':']) < 0)
        {
            var name = Path.HasExtension(raw) ? raw : raw + ".exe";
            foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            {
                var folder = Environment.ExpandEnvironmentVariables(dir.Trim('"'));
                if (!Path.IsPathFullyQualified(folder))
                {
                    continue;
                }

                var candidate = Path.Combine(folder, name);
                if (File.Exists(candidate))
                {
                    return candidate;
                }
            }
        }

        throw new JfplayException(
            $"The player \"{player.Name}\" was not found:\n\n{raw}\n\n" +
            $"Fix the path line in the [{player.Name}] section of jfplay.ini, or choose another player:\n\n{SettingsPath}");
    }

    internal static string BuildArguments(PlayerSettings player, string target, long startMs, bool closeAtEnd)
    {
        // {file} goes in last, so text inside a file name is never treated as a placeholder.
        // An empty {close} may leave two spaces between arguments; Windows ignores that.
        var template = player.Args
            .Replace("{close}", closeAtEnd ? player.Close : "", StringComparison.OrdinalIgnoreCase)
            .Replace("{startms}", startMs.ToString(CultureInfo.InvariantCulture), StringComparison.OrdinalIgnoreCase)
            .Replace("{start}", (startMs / 1000).ToString(CultureInfo.InvariantCulture), StringComparison.OrdinalIgnoreCase)
            .Trim();
        return template.Replace("{file}", target, StringComparison.OrdinalIgnoreCase);
    }

    private static void Register()
    {
        var exe = Environment.ProcessPath ?? throw new JfplayException("Cannot find the path of jfplay.exe.");
        using var root = Registry.CurrentUser.CreateSubKey(ClassesKey);
        root.SetValue("", "URL:jfplay Protocol");
        root.SetValue("URL Protocol", "");
        using (var icon = root.CreateSubKey("DefaultIcon"))
        {
            icon.SetValue("", $"\"{exe}\",0");
        }

        using (var command = root.CreateSubKey(@"shell\open\command"))
        {
            command.SetValue("", $"\"{exe}\" \"%1\"");
        }
    }

    private static void Unregister() => Registry.CurrentUser.DeleteSubKeyTree(ClassesKey, throwOnMissingSubKey: false);

    private static void ShowStatus(bool toConsole)
    {
        using var command = Registry.CurrentUser.OpenSubKey(ClassesKey + @"\shell\open\command");
        var registered = command?.GetValue("") as string;
        var text =
            $"jfplay {typeof(Program).Assembly.GetName().Version?.ToString(2)}\n\n" +
            "Opens jfplay: links from the jfplay userscript in the player chosen in jfplay.ini.\n\n" +
            "jfplay: links: " + (registered is null ? "not registered (run jfplay.exe --register)" : "open with\n" + registered) + "\n\n" +
            "Settings:\n" + SettingsPath + (File.Exists(SettingsPath) ? "" : " (missing)");
        if (toConsole)
        {
            WriteConsole(Console.OpenStandardOutput(), text);
        }
        else
        {
            MessageBox(0, text, "jfplay", MbIconInformation | MbSetForeground);
        }
    }

    private static void ReportError(string message, bool toConsole)
    {
        if (toConsole)
        {
            WriteConsole(Console.OpenStandardError(), message);
        }
        else
        {
            MessageBox(0, message, "jfplay", MbIconError | MbSetForeground | MbTopMost);
        }
    }

    // jfplay.exe has no console window; --dry-run output is UTF-8 so file names survive redirection.
    private static void WriteConsole(Stream stream, string text)
    {
        using var writer = new StreamWriter(stream, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
        writer.WriteLine(text);
    }

    private static string Shorten(string text) => text.Length <= 300 ? text : text[..300] + "...";

    private const uint MbIconError = 0x10;
    private const uint MbIconInformation = 0x40;
    private const uint MbSetForeground = 0x10000;
    private const uint MbTopMost = 0x40000;

    [LibraryImport("user32.dll", EntryPoint = "MessageBoxW", StringMarshalling = StringMarshalling.Utf16)]
    private static partial int MessageBox(nint hWnd, string text, string caption, uint type);

    [LibraryImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static partial bool AllowSetForegroundWindow(int processId);
}

internal sealed class JfplayException(string message) : Exception(message);
