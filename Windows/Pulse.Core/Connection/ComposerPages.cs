using System.Text.Json;
using System.Text.RegularExpressions;

namespace Pulse.Core;

internal static partial class ComposerPages
{
    internal const int ByteLimit = 2_000_000;

    [GeneratedRegex(@"\Acodex-frame://prod/desktop-frame/public/installed/[a-f0-9]{64}/shell\.html\z")]
    private static partial Regex ProductionShell();

    static bool Overlay(string route) =>
        route.Split(['/', '?', '#'], StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() == "avatar-overlay";

    public static bool Accepts(string url)
    {
        if (url.Length is 0 or > 16384 || url.Any(char.IsControl)) return false;
        for (int i = 0; i < url.Length; i++)
            if (url[i] == '%' && !Uri.IsHexEncoding(url, i)) return false;
        var parts = url.Split('#', 2);
        string hash = parts.Length == 2 ? parts[1] : "";
        var main = parts[0].Split('?', 2);
        bool direct = main[0] == "app://-/index.html";
        if (!direct && !ProductionShell().IsMatch(main[0])) return false;
        if (Overlay(Uri.UnescapeDataString(hash))) return false;
        var query = main.Length == 2 ? main[1] : "";
        int flags = 0;
        foreach (var (component, isQuery) in new[] { (query, true), (hash, false) })
        {
            foreach (var pair in component.TrimStart('?').Split('&'))
            {
                var fields = pair.Split('=', 2);
                string key = Uri.UnescapeDataString(fields[0]);
                string value = fields.Length == 2 ? Uri.UnescapeDataString(fields[1]) : "";
                if (key == "detached" || (key == "initialRoute" && Overlay(value))) return false;
                if (!direct && isQuery && key == "desktopFrame" && (++flags > 1 || value != "1")) return false;
            }
        }
        return direct || flags == 1;
    }

    internal static string? Text(JsonElement obj, string key) =>
        obj.ValueKind == JsonValueKind.Object && obj.TryGetProperty(key, out var v) &&
        v.ValueKind == JsonValueKind.String ? v.GetString() : null;

    internal static List<string> Parse(ReadOnlyMemory<byte> bytes, int port)
    {
        if (bytes.Length >= ByteLimit || port is < 1024 or > 65535) throw new InvalidDataException();
        using var data = JsonDocument.Parse(bytes);
        if (data.RootElement.ValueKind != JsonValueKind.Array) throw new InvalidDataException();
        var result = new List<string>();
        foreach (var target in data.RootElement.EnumerateArray())
        {
            if (Text(target,"type") != "page" || Text(target, "id") is not {Length: > 0 and <= 200} id ||
                id.Any(c => !char.IsAsciiLetterOrDigit(c) && c != '-' && c != '_') ||
                Text(target,"url") is not string url || !Accepts(url) ||
                Text(target,"webSocketDebuggerUrl") != SocketUrl(port, id) || result.Contains(id)) continue;
            result.Add(id);
            if (result.Count > 24) throw new InvalidDataException();
        }
        return result;
    }

    public static string SocketUrl(int port, string id) => $"ws://127.0.0.1:{port}/devtools/page/{id}";
}
