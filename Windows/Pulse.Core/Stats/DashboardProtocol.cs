using System.Text.Json;
using System.Text.Json.Serialization;

namespace Pulse.Core;

public sealed record DashboardCommand(string Type, string? Payload = null);

public static class DashboardProtocol
{
    public const string Page = "https://pulse.invalid/dashboard";
    public const string Releases = "https://github.com/leondubayifang-cmd/codex-pulse/releases/latest";
    public static string Version => typeof(DashboardProtocol).Assembly.GetName().Version!.ToString(3);

    static readonly JsonSerializerOptions HostOptions = new() { DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull };

    public static string Host(bool dark, bool chinese, bool? settings) => JsonSerializer.Serialize(new
    {
        type = "host", dark, language = chinese ? "zh" : "en",
        page = settings == null ? null : settings.Value ? "settings" : "overview", version = Version
    }, HostOptions);

    // Only the embedded document can request commands. Rebuild each helper request
    // from its typed fields, keeping process identity and URLs entirely native.
    public static DashboardCommand? Read(string source, string json)
    {
        if (source != Page || json.Length > 256 * 1024) return null;
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { AllowDuplicateProperties = false, MaxDepth = 4 });
            var root = doc.RootElement;
            if (root.Field("type").Text() is not string type) return null;
            int count = root.GetPropertyCount();
            switch (type)
            {
                case "ready" or "manual" or "install" when count == 1:
                    return new(type);
                case "check" when count == 1:
                    return new(type, JsonSerializer.Serialize(new { type }));
                case "auto" when count == 2 && root.Field("enabled").ValueKind is JsonValueKind.True or JsonValueKind.False:
                    return new(type, JsonSerializer.Serialize(new { type, enabled = root.GetProperty("enabled").GetBoolean() }));
                case "mode" when count == 2 && root.Field("net").ValueKind is JsonValueKind.True or JsonValueKind.False:
                    return new(type, JsonSerializer.Serialize(new { type, net = root.GetProperty("net").GetBoolean() }));
                case "assign" when count == 3 && root.Field("project").Text() is string project:
                    var ids = root.Field("ids");
                    if (ids.ValueKind != JsonValueKind.Array || ids.GetArrayLength() is 0 or > 500 ||
                        project.EnumerateRunes().Count() > 80 || project.Any(char.IsControl) ||
                        ids.EnumerateArray().Any(item => item.Text() is not { Length: > 0 and <= 256 } id ||
                            id.Any(ch => char.IsWhiteSpace(ch) || char.IsControl(ch)))) return null;
                    return new(type, JsonSerializer.Serialize(new { type, ids, project }));
            }
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { }
        return null;
    }
}

// One channel per window. Closing it permanently rejects late WebView callbacks.
public sealed class DashboardChannel(Action<string> send)
{
    bool closed;
    public bool Ready { get; private set; }

    public string? Receive(string source, string json)
    {
        if (closed || DashboardProtocol.Read(source, json) is not { } command) return null;
        if (!Ready)
        {
            if (command.Type != "ready") return null;
            Ready = true;
            send("""{"type":"show"}""");
            return "ready";
        }
        if (command.Payload != null) send(command.Payload);
        return command.Type is "install" or "manual" ? command.Type : null;
    }

    public void Close()
    {
        closed = true;
        if (Ready) send("""{"type":"hide"}""");
        Ready = false;
    }
}
