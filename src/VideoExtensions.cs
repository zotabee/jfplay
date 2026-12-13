namespace Jfplay;

internal static partial class Program
{
    // Jellyfin's own list of video file extensions (Emby.Naming/Common/NamingOptions.cs, v12.4),
    // without .strm and .asx (text files holding URLs, not videos) and with .bdmv (Blu-ray entry file).
    internal static readonly HashSet<string> VideoExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".001", ".3g2", ".3gp", ".amv", ".asf", ".avi", ".bdmv", ".bin", ".bivx", ".divx", ".dv",
        ".dvr-ms", ".f4v", ".fli", ".flv", ".ifo", ".img", ".iso", ".m2t", ".m2ts", ".m2v", ".m4v", ".mkv",
        ".mk3d", ".mov", ".mp4", ".mpe", ".mpeg", ".mpg", ".mts", ".mxf", ".nrg", ".nsv", ".nuv", ".ogm",
        ".ogv", ".pva", ".qt", ".rec", ".rm", ".rmvb", ".svq3", ".tp", ".ts", ".ty", ".viv", ".vob", ".vp3",
        ".webm", ".wmv", ".wtv", ".xvid",
    };
}
