using System.Text;

namespace Jfplay;

internal sealed record PlayerSettings(string Name, string Path, string Args, string Close);

// jfplay.ini: global keys first, then one [section] per player.
// Comments are lines starting with ; or #. Values are taken as written (no quotes needed).
// Unknown, misplaced or repeated keys are errors, so a typo never goes unnoticed.
internal sealed class Settings
{
    private static readonly string[] GlobalKeys = ["player", "close_at_end", "allow_network_paths"];
    private static readonly string[] PlayerKeys = ["path", "args", "close"];

    public required PlayerSettings SelectedPlayer { get; init; }

    public bool CloseAtEnd { get; init; }

    public bool AllowNetworkPaths { get; init; }

    public static Settings Load(string file)
    {
        if (!File.Exists(file))
        {
            throw new JfplayException("The settings file is missing:\n\n" + file);
        }

        var global = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var sections = new Dictionary<string, Dictionary<string, string>>(StringComparer.OrdinalIgnoreCase);
        var current = global;
        var lineNumber = 0;
        foreach (var rawLine in ReadText(file).Split('\n'))
        {
            lineNumber++;
            var line = rawLine.Trim();
            if (line.Length == 0 || line[0] is ';' or '#')
            {
                continue;
            }

            if (line[0] == '[' && line[^1] == ']')
            {
                var name = line[1..^1].Trim();
                if (name.Length == 0 || !sections.TryAdd(name, current = new(StringComparer.OrdinalIgnoreCase)))
                {
                    throw Error(file, lineNumber, $"the section [{name}] is empty or appears twice");
                }

                continue;
            }

            var equals = line.IndexOf('=');
            if (equals <= 0)
            {
                throw Error(file, lineNumber, "expected key = value");
            }

            var key = line[..equals].Trim();
            var inGlobal = ReferenceEquals(current, global);
            if (!(inGlobal ? GlobalKeys : PlayerKeys).Contains(key, StringComparer.OrdinalIgnoreCase))
            {
                throw Error(file, lineNumber, inGlobal
                    ? $"unknown setting \"{key}\" (allowed before the first [section]: {string.Join(", ", GlobalKeys)})"
                    : $"unknown setting \"{key}\" in a player section (allowed: {string.Join(", ", PlayerKeys)}; " +
                      $"{string.Join(", ", GlobalKeys)} must come before the first [section])");
            }

            if (!current.TryAdd(key, line[(equals + 1)..].Trim()))
            {
                throw Error(file, lineNumber, $"\"{key}\" is set twice");
            }
        }

        var playerName = Get(global, "player");
        if (string.IsNullOrEmpty(playerName))
        {
            throw new JfplayException($"jfplay.ini has no \"player = ...\" line at the top:\n\n{file}");
        }

        if (!sections.TryGetValue(playerName, out var section))
        {
            throw new JfplayException(
                $"jfplay.ini says player = {playerName}, but has no [{playerName}] section.\n\n" +
                $"Sections found: {string.Join(", ", sections.Keys)}\n\n{file}");
        }

        var player = new PlayerSettings(
            playerName,
            Required(section, "path", playerName, file),
            Required(section, "args", playerName, file),
            Get(section, "close") ?? "");
        if (!player.Args.Contains("{file}", StringComparison.OrdinalIgnoreCase))
        {
            throw new JfplayException($"The args line of [{playerName}] in jfplay.ini must contain {{file}}:\n\n{file}");
        }

        return new Settings
        {
            SelectedPlayer = player,
            CloseAtEnd = YesNo(global, "close_at_end", defaultValue: false, file),
            AllowNetworkPaths = YesNo(global, "allow_network_paths", defaultValue: false, file),
        };
    }

    // UTF-8 or UTF-16 (with a byte order mark), else UTF-8, else the Windows ANSI code page
    // (older editors save that way, and it would otherwise garble accented player paths).
    private static string ReadText(string file)
    {
        var bytes = File.ReadAllBytes(file);
        try
        {
            using var reader = new StreamReader(new MemoryStream(bytes), new UTF8Encoding(false, throwOnInvalidBytes: true), detectEncodingFromByteOrderMarks: true);
            return reader.ReadToEnd();
        }
        catch (DecoderFallbackException)
        {
            Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
            return Encoding.GetEncoding(0).GetString(bytes);
        }
    }

    private static string? Get(Dictionary<string, string> values, string key) =>
        values.TryGetValue(key, out var value) ? value : null;

    private static string Required(Dictionary<string, string> section, string key, string playerName, string file)
    {
        var value = Get(section, key);
        return string.IsNullOrEmpty(value)
            ? throw new JfplayException($"The [{playerName}] section of jfplay.ini needs a \"{key} = ...\" line:\n\n{file}")
            : value;
    }

    private static bool YesNo(Dictionary<string, string> values, string key, bool defaultValue, string file)
    {
        var value = Get(values, key);
        return value?.ToLowerInvariant() switch
        {
            null or "" => defaultValue,
            "yes" or "true" or "on" or "1" => true,
            "no" or "false" or "off" or "0" => false,
            _ => throw new JfplayException($"In jfplay.ini, {key} must be yes or no, not \"{value}\":\n\n{file}"),
        };
    }

    private static JfplayException Error(string file, int line, string problem) =>
        new($"jfplay.ini line {line}: {problem}.\n\n{file}");
}
