using Pulse.Core;
using System.Text.Json;

namespace Pulse.Tests;

static class LinkTests
{
    sealed class Desktop : IDesktop
    {
        public Endpoint? Current;
        public bool IsRunning { get; set; }
        public ManualResetEventSlim? Delay;
        public int Checks;
        public Endpoint? Find() { Checks++; Delay?.Wait(TimeSpan.FromSeconds(5)); return Current; }
        public bool Owns(Endpoint endpoint) => Current == endpoint;
    }

    static void Expect(bool result, string reason)
    {
        if (!result) throw new Exception(reason);
    }

    public static async Task Run()
    {
        const string direct = "app://-/index.html";
        string shell = $"codex-frame://prod/desktop-frame/public/installed/{new string('a',64)}/shell.html?desktopFrame=1";
        Expect(ComposerPages.Accepts(direct) && ComposerPages.Accepts(shell + "#initialRoute=%2Fthread"), "main surfaces");
        foreach (var bad in new[] {
            "https://example.com", direct + ".backup", "app://user@-/index.html", direct + "?detached",
            direct + "#initialRoute=thread&initialRoute=%2Favatar-overlay", direct + "#/avatar-overlay",
            shell + "&desktopFrame=1", shell.Replace("prod", "prod:8888"), shell.Replace("=1", "=2"),
            shell + "#detached=1", shell + "&initialRoute=avatar-overlay", direct + "?x=%xx" })
            Expect(!ComposerPages.Accepts(bad), "reject " + bad);

        string socket = "ws://127.0.0.1:9123/devtools/page/";
        object Target(string id, string? ws = null, string type = "page") =>
            new { id, type, url = direct, webSocketDebuggerUrl = (ws ?? socket) + id };
        var list = JsonSerializer.SerializeToUtf8Bytes(new[] {
            Target("P1"), Target("P1"), Target("bad?id"), Target("../A"), Target("P2", type:"worker"),
            Target("P3", socket.Replace("9123","9124")), Target("P4", socket.Replace("127.0.0.1","localhost")),
            Target("P5", socket.Replace("ws:", "wss:")), Target("P6", socket.Replace("127.", "user@127.")) });
        Expect(ComposerPages.Parse(list, 9123).SequenceEqual(["P1"]), "exact socket only, unique ids");
        await using var server = new SampleDesktop();
        var host = new Desktop();
        long now = 0;
        await using var link = new PulseLink(host, () => now);
        string? title = null;
        Reading Read(string? value)
        {
            title = value;
            return new("23.4", "2.1K", "90%", "normal", "live", "never-send-this-title");
        }

        async Task Check(LinkState expected, bool enabled = true, bool reset = false)
        {
            var result = await link.TickAsync(enabled, reset, Read, default);
            Expect(result.State == expected, $"expected {expected} at {now}, got {result.State}");
            Expect(result.Reading.Speed == "23.4", "tray reading available without connection");
        }
        await Check(LinkState.Disabled, false);
        Expect(host.Checks == 0, "do not discover while disabled");
        await Check(LinkState.WaitingForDesktop);
        host.IsRunning = true;
        await Check(LinkState.WaitingForConnection, reset:true);
        host.Current = new(5, 123, server.Port);
        now = 1000;
        await Check(LinkState.NoPage);
        server.Pages = ["A","B"];
        server.Hidden = true;
        await Check(LinkState.NoPage);
        Expect(server.Paints == 0, "multiple hidden windows must not show another thread");
        server.Hidden = false;
        server.Focused = "B";
        await Check(LinkState.Connected);
        Expect(title == "Title B" && server.LastPaint == "B", "follow focus");
        Expect(!server.Script.Contains("never-send-this-title") && server.Script.Contains("23.4")
            && server.Script.Contains("[data-composer-leading-controls]"), "only compact metrics and bundled layout");
        server.Focused = "A";
        server.Result = "editing";
        await Check(LinkState.Editing);
        Expect(server.Cleared == "B" && server.LastPaint == "A", "remove before switching");
        server.Result = "noSpace";
        await Check(LinkState.NoSpace);
        server.Result = "noToolbar";
        await Check(LinkState.NoToolbar);
        server.Pages = ["R"];
        server.Result = "visible";
        await Check(LinkState.Connected);
        Expect(server.LastPaint == "R", "remount after page replacement");

        server.Drop = true;
        await Check(LinkState.Reconnecting);
        int attempts = host.Checks;
        foreach (int delay in new[] {1000,2000,4000,4000})
        {
            now += delay - 1;
            await Check(LinkState.Reconnecting);
            Expect(host.Checks == attempts, "retry too early");
            now++;
            await Check(LinkState.Reconnecting);
            Expect(host.Checks == ++attempts, "missed retry");
        }
        server.Drop = false;
        await Check(LinkState.Connected, reset:true);
        int paints = server.Paints;
        host.Current = host.Current with { Started = 124 };
        await Check(LinkState.Reconnecting);
        Expect(server.Paints == paints, "stale process must never receive readings");
        now += 1000;
        await Check(LinkState.Connected);
        await Check(LinkState.Disabled, false);
        Expect(server.Cleared == "R", "disable removes readings");
        server.Redirect = true;
        await Check(LinkState.Reconnecting);
        Expect(server.Unexpected == 0, "never follow redirects");
        server.Redirect = false;
        server.RedirectSocket = true;
        await Check(LinkState.Reconnecting, reset:true);
        Expect(server.Unexpected == 0, "do not follow WebSocket redirects");
        server.RedirectSocket = false;
        await Check(LinkState.Connected, reset:true);
        server.Stall = true;
        await Check(LinkState.Reconnecting);
        server.Stall = false;
        now += 1000;
        await Check(LinkState.Connected);
        server.Pages = [];
        await Check(LinkState.NoPage);
        server.Pages = ["C"];
        await Check(LinkState.Connected);
        await link.DisposeAsync();
        Expect(server.Cleared == "C", "shutdown removes readings");

        using var gate = new ManualResetEventSlim();
        var slow = new Desktop { Delay = gate, Current = host.Current };
        await using var delayed = new PulseLink(slow, () => now);
        var first = await Task.Run(() => delayed.TickAsync(true, false, Read, default))
            .WaitAsync(TimeSpan.FromSeconds(3));
        Expect(first.State == LinkState.Reconnecting && first.Reading.Speed == "23.4", "WMI timeout releases tray");
        await delayed.TickAsync(true, true, Read, default);
        Expect(slow.Checks == 1, "do not accumulate blocked WMI operations");
        gate.Set();
        var recovered = await delayed.TickAsync(true, true, Read, default);
        Expect(recovered.State == LinkState.Connected, "recover when WMI is available");
    }
}
