using System.Globalization;
using System.Text;

namespace Pulse.Core;

public sealed record DesktopLaunch(int Port, string? Profile);

/// Policy over OS-supplied values only. The Windows adapter verifies the session,
/// user and launch time using the same open process handle as the package lookup.
public static class DesktopPolicy
{
    // PackageOrigin_Store in appmodel.h. A sideloaded package may use the same name.
    public const int Store = 3;
    public const string PackageFamily = "OpenAI.Codex_2p2nqsd0c76g0";

    // A hint for diagnostics and for blocking a duplicate launch. Never authorizes a connection.
    public static bool LooksLikeDesktop(string image) =>
        image.EndsWith(@"\app\ChatGPT.exe", StringComparison.OrdinalIgnoreCase) ||
        image.EndsWith(@"\app\Codex.exe", StringComparison.OrdinalIgnoreCase);

    public static bool IsStoreDesktop(string family, int origin, string root, string image)
    {
        if (origin != Store || family != PackageFamily || string.IsNullOrEmpty(root)) return false;
        var app = root.TrimEnd('\\') + @"\app\";
        return image.Equals(app + "ChatGPT.exe", StringComparison.OrdinalIgnoreCase) ||
               image.Equals(app + "Codex.exe", StringComparison.OrdinalIgnoreCase);
    }

    // Accept only a single unambiguous Electron declaration on the main process.
    // Never try a default port or infer one from the list of listening sockets.
    public static DesktopLaunch? ParseArgs(IReadOnlyList<string> argv)
    {
        if (argv.Count is < 2 or > 4096) return null;
        int? port = null;
        bool address = false;
        string? profile = null;
        for (int i = 1; i < argv.Count; i++)
        {
            string arg = argv[i];
            if (arg == "--") break;
            if (arg.Length == 0 || arg[0] is not ('-' or '/')) continue;
            string key = arg.Split('=', 2)[0].TrimStart('-', '/').ToLowerInvariant();
            switch (key)
            {
                case "type":
                    return null;
                case "remote-debugging-address":
                    if (address || arg != "--remote-debugging-address=127.0.0.1") return null;
                    address = true;
                    break;
                case "remote-debugging-port":
                    const string prefix = "--remote-debugging-port=";
                    if (port.HasValue || !arg.StartsWith(prefix, StringComparison.Ordinal)) return null;
                    string value = arg[prefix.Length..];
                    port = value == "0" ? 0 : Port(value);
                    if (!port.HasValue) return null;
                    break;
                case "user-data-dir":
                    const string dir = "--user-data-dir=";
                    if (profile != null || !arg.StartsWith(dir, StringComparison.Ordinal) || arg.Length == dir.Length)
                        return null;
                    profile = arg[dir.Length..];
                    break;
                default:
                    // Includes private pipes and malformed or ambiguous declarations.
                    if (key.StartsWith("remote-debugging-", StringComparison.Ordinal)) return null;
                    break;
            }
        }
        return port.HasValue ? new(port.Value, profile) : null;
    }

    // MSIX can redirect AppData even for an explicit profile argument.
    // Only consider the corresponding path in this exact Store package.
    public static string? Mirror(string profile, string roaming, string local)
    {
        if (local.Length < 3 || roaming.Length < 3) return null;
        foreach (var (root, kind) in new[] { (roaming, "Roaming"), (local, "Local") })
        {
            string prefix = root.TrimEnd('\\') + "\\";
            if (!profile.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) continue;
            string suffix = profile[prefix.Length..].TrimEnd('\\');
            if (suffix.Contains('/') || suffix.Contains(':') ||
                suffix.Split('\\').Any(item => item.Length == 0 || item.EndsWith('.') || item.EndsWith(' ')) ||
                suffix.StartsWith(@"Packages\", StringComparison.OrdinalIgnoreCase)) return null;
            return local.TrimEnd('\\') + @"\Packages\" + PackageFamily + @"\LocalCache\" + kind + "\\" + suffix;
        }
        return null;
    }

    public static int? ActivePort(ReadOnlySpan<byte> bytes)
    {
        int lf = bytes.IndexOf((byte)'\n');
        if (lf is < 4 or > 6) return null;
        if (bytes[lf - 1] == '\r') lf--;
        return Port(Encoding.ASCII.GetString(bytes[..lf]));
    }

    private static int? Port(string s) =>
        s.Length is 4 or 5 && s[0] != '0' && s.All(char.IsAsciiDigit) &&
        int.TryParse(s, NumberStyles.None, CultureInfo.InvariantCulture, out int port) &&
        port is >= 1024 and <= 65535 ? port : null;
}
