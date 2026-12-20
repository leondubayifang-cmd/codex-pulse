using System.Text.Json;

namespace Pulse.Core;

public sealed record Totals(long Total, long Cached, double InputUSD, double CachedUSD, double OutputUSD, long Unpriced)
{
    public string Tokens(bool net)
    {
        double value = Total - (net ? Cached : 0);
        string[] units = ["", "K", "M", "B", "T"];
        int unit = 0;
        while (value >= 1000 && unit < units.Length - 1) { value /= 1000; unit++; }
        return value.ToString(value < 10 ? "0.##" : value < 100 ? "0.#" : "0",
            System.Globalization.CultureInfo.InvariantCulture) + units[unit];
    }
    public bool Valid => Total >= 0 && Cached >= 0 && Cached <= Total && Unpriced >= 0 && Unpriced <= Total
        && InputUSD >= 0 && CachedUSD >= 0 && OutputUSD >= 0 && double.IsFinite(Cost(false));

    public double Cost(bool net) => InputUSD + OutputUSD + (net ? 0 : CachedUSD);
}

public sealed record Summary(Totals Today, Totals Month, bool Partial, bool Net) : StatsMessage;
public sealed record Snapshot(string Json) : StatsMessage;
public sealed record StatsError(string Message) : StatsMessage
{
    public string ToJson() => JsonSerializer.Serialize(new { type = "statsError", message = Message });
}
public sealed record QuitForUpdate : StatsMessage;
public sealed record UpdateState(string Status, string Version, string Notes, bool Auto, string Message, int Progress) : StatsMessage
{
    public bool Available => Status == "available" && System.Version.TryParse(Version, out var next) &&
        next > System.Version.Parse(DashboardProtocol.Version);

    public string? Install(bool confirmed) => confirmed && Available && Environment.ProcessPath is string path
        ? JsonSerializer.Serialize(new { type = "install", pid = Environment.ProcessId, path }) : null;

    public string ToJson() => JsonSerializer.Serialize(new { type = "update", Status, Version, Notes, Auto, Message, Progress },
        JsonSerializerOptions.Web);
}

public abstract record StatsMessage
{
    private static readonly JsonSerializerOptions Options = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        RespectRequiredConstructorParameters = true, RespectNullableAnnotations = true
    };

    // Keep large snapshots as one JSON message. Never construct script from conversation titles or notes.
    public static StatsMessage? Parse(string line)
    {
        try
        {
            using var doc = JsonDocument.Parse(line);
            var root = doc.RootElement;
            return root.Field("type").Text() switch
            {
                "summary" when root.Deserialize<Summary>(Options) is { Today.Valid: true, Month.Valid: true } summary => summary,
                "update" => root.Deserialize<UpdateState>(Options),
                "statsError" when root.Field("message").Text() is "assign" or "mode" or "index"
                    => new StatsError(root.GetProperty("message").GetString()!),
                "data" => new Snapshot(line),
                "quitForUpdate" => new QuitForUpdate(),
                _ => null
            };
        }
        catch (Exception e) when (e is JsonException or InvalidOperationException) { return null; }
    }
}
