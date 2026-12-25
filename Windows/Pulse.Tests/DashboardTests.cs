using System.Text.Json;
using Pulse.Core;
using Pulse.Windows;

namespace Pulse.Tests;

static class DashboardTests
{
    static void Check(bool ok, string reason)
    {
        if (!ok) throw new InvalidOperationException(reason);
    }

    public static void Run()
    {
        const string sample = """
            {"type":"summary","net":true,"partial":true,
             "today":{"total":1200,"input":1000,"cached":400,"output":200,"inputUSD":1.23,"cachedUSD":0.45,"outputUSD":3,"savedUSD":0,"unpriced":0},
             "month":{"total":3500000,"input":3000000,"cached":1500000,"output":500000,"inputUSD":1.23,"cachedUSD":0.45,"outputUSD":3,"savedUSD":0,"unpriced":7000}}
            """;
        var usage = (Summary)StatsMessage.Parse(sample)!;
        Check(usage.Partial && usage.Net, "incomplete net summary");
        Check((usage.Today with { Total = 8_673_126 }).Tokens(false) == "8.67M", "dashboard precision");
        Check(TrayLabels.History(usage.Today, usage.Net) == ("800", "$4.23"), "exclude cached price and tokens");
        Check(TrayLabels.History(usage.Today, false) == ("1.2K", "$4.68"), "include cached price and tokens once");
        Check(TrayLabels.History(usage.Month, usage.Net) == ("2M", "$4.23+"), "display priced fraction");
        Check(TrayLabels.History(usage.Month with { InputUSD = 0, CachedUSD = 0, OutputUSD = 0 }, false)
            == ("3.5M", "—"), "unknown rates must not look free");
        Check(TrayLabels.History(usage.Today with { InputUSD = 0.00003, OutputUSD = 0 }, true).Estimate == "<$0.01",
            "sub-cent costs must not look free");
        Check(StatsMessage.Parse(sample.Replace("\"cached\":400", "\"cached\":1500")) == null, "no negative net usage");
        Check(StatsMessage.Parse(sample.Replace("\"unpriced\":0", "\"other\":0")) == null, "no silent price defaults");
        foreach (string bad in new[] { "null", "{", "{\"type\":\"install\"}", "{\"type\":\"summary\"}", "[]" })
            Check(StatsMessage.Parse(bad) == null, "reject malformed or outbound messages");
        foreach (var code in new[] { "assign", "mode", "index" })
        {
            string line = JsonSerializer.Serialize(new { type = "statsError", message = code });
            Check(StatsMessage.Parse(line) is StatsError error && error.Message == code && error.ToJson() == line,
                "forward known statistics failures");
        }
        Check(StatsMessage.Parse("""{"type":"statsError","message":"unknown"}""") == null, "ignore unknown errors");
        const string data = """{"type":"data","threads":[{"title":"</script>\n中文"}],"rows":[]}""";
        Check(StatsMessage.Parse(data) is Snapshot { Json: data }, "keep the snapshot as JSON data");
        Check(StatsMessage.Parse("""{"type":"quitForUpdate"}""") is QuitForUpdate, "helper may request quit");

        const string page = "https://pulse.invalid/dashboard";
        Check(DashboardProtocol.Read(page, """{"type":"ready"}""") is { Type: "ready", Payload: null }, "local ready");
        Check(DashboardProtocol.Read(page, """{"type":"manual"}""") is { Type: "manual", Payload: null }, "manual stays native");
        Check(DashboardProtocol.Read(page, """{"type":"install"}""") is { Type: "install", Payload: null }, "install stays native");
        foreach (string origin in new[] { "about:blank", page + "#other", page + ".html", "https://pulse.invalid.evil/dashboard" })
            Check(DashboardProtocol.Read(origin, """{"type":"check"}""") == null, "only embedded page");
        foreach (string bad in new[]
        {
            "null", "not JSON", "[]", """{"type":"quitForUpdate"}""", """{"type":"show"}""",
            """{"type":"hide"}""", """{"type":"check","type":"install"}""", """{"type":"check","url":"remote"}""",
            """{"type":"manual","url":"file:///x"}""", """{"type":"install","pid":100,"path":"fake"}""",
            """{"type":"auto","enabled":"true"}""", """{"type":"mode","net":1}""",
            """{"type":"assign","ids":[],"project":"x"}""", """{"type":"assign","ids":[""],"project":"x"}""",
            """{"type":"assign","ids":["abc",42],"project":"x"}""", """{"type":"assign","ids":["abc"],"project":"x\n"}""",
            JsonSerializer.Serialize(new { type = "assign", ids = new[] { "abc" }, project = new string('文',81) }),
            JsonSerializer.Serialize(new { type = "assign", ids = Enumerable.Repeat("abc",501), project = "p" })
        }) Check(DashboardProtocol.Read(page, bad) == null, "reject unsafe or malformed command");
        foreach (string good in new[]
        {
            """{"type":"assign","ids":["a","b"],"project":"写作 \"1\""}""", """{"type":"assign","ids":["x"],"project":""}""",
            """{"type":"check"}""", """{"type":"auto","enabled":false}""", """{"type":"mode","net":true}"""
        })
        {
            var outbound = DashboardProtocol.Read(page, "\n" + good + "\n")?.Payload;
            Check(outbound != null && !outbound.Contains('\n') &&
                JsonElement.DeepEquals(JsonElement.Parse(good), JsonElement.Parse(outbound)), "single-line typed forwarding");
        }
        var host = JsonElement.Parse(DashboardProtocol.Host(true, false, true));
        Check(host.GetProperty("type").GetString() == "host" && host.GetProperty("language").GetString() == "en"
            && host.GetProperty("page").GetString() == "settings" && host.GetProperty("dark").GetBoolean()
            && host.GetProperty("version").GetString() == "1.9.1", "send native settings and installed version");
        List<string> sent = [];
        var channel = new DashboardChannel(sent.Add);
        Check(channel.Receive(page, """{"type":"check"}""") == null && sent.Count == 0, "not ready");
        Check(channel.Receive(page, """{"type":"ready"}""") == "ready", "dashboard shown");
        channel.Receive(page, """{"type":"ready"}""");
        channel.Receive(page, """{"type":"check"}""");
        Check(channel.Receive(page, """{"type":"install"}""") == "install", "only the host may confirm");
        channel.Close();
        channel.Close();
        Check(channel.Receive(page, """{"type":"ready"}""") == null && !channel.Ready &&
            channel.Receive(page, """{"type":"manual"}""") == null, "stale callbacks cannot act");
        Check(sent.SequenceEqual(["""{"type":"show"}""", """{"type":"check"}""", """{"type":"hide"}"""]),
            "one show and one hide, no install before confirmation");
        Check(!JsonElement.Parse(DashboardProtocol.Host(false, true, null)).TryGetProperty("page", out _),
            "theme change preserves the open page");
        const string update = """{"type":"update","status":"available","version":"1.9.2","notes":"<tag>","auto":true,"message":"","progress":0}""";
        var state = (UpdateState)StatsMessage.Parse(update)!;
        Check(JsonElement.DeepEquals(JsonElement.Parse(update), JsonElement.Parse(state.ToJson())), "update survives bridge");
        Check((state with { Version = "1.9.1" }).Install(true) == null, "ignore stale release");
        Check(state.Available && state.Install(false) == null, "available still needs confirmation");
        foreach (string status in new[] { "idle", "checking", "current", "downloading", "installing", "manual", "error" })
        {
            var inactive = (UpdateState)StatsMessage.Parse(update.Replace("available", status))!;
            Check(!inactive.Available && inactive.Install(true) == null, "never install from " + status);
        }
        Check(TrayLabels.Period(usage, false, true).Contains("部分") &&
            TrayLabels.Period(usage, false, false).Contains("Partial"), "partial summary warning in both languages");
        Check(TrayLabels.Period(null, false, true) != TrayLabels.Period(null, true, true), "distinguish pending and unavailable");
        Check(TrayLabels.Update(state, false).Contains("1.9.2") &&
            TrayLabels.Update(state with { Status = "downloading", Progress = 12 }, true).Contains("12%"), "update version and progress");
        Check(!TrayLabels.Hint(new("等待输出","—","—","neutral","thinking"), LinkState.Connected, false).Contains("等待"),
            "English tooltip");
        var install = JsonElement.Parse(state.Install(true)!);
        Check(install.GetProperty("type").GetString() == "install" && install.GetProperty("pid").GetInt32() == Environment.ProcessId
            && install.GetProperty("path").GetString() == Environment.ProcessPath, "trusted executable identity");
    }
}
