using System.Threading.Channels;
using Pulse.Core;

namespace Pulse.Tests;

static class MonitorTests
{
    sealed class Host(int port) : IDesktop
    {
        public int Finds;
        public volatile bool Available = true;
        public Endpoint? Find()
        {
            Interlocked.Increment(ref Finds);
            return Available ? new(2, 52, port) : null;
        }
        public bool Owns(Endpoint endpoint) => endpoint.Port == port;
    }

    public static async Task Run()
    {
        await using var desktop = new SampleDesktop { Pages = ["Test"] };
        var host = new Host(desktop.Port);
        var updates = Channel.CreateUnbounded<Display>();
        using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
        async Task Next(LinkState state)
        {
            while ((await updates.Reader.ReadAsync(timeout.Token)).State != state) { }
        }

        var worker = new PulseMonitor(() => host, _ => new("12", "9K", "88%", "caution", "live"),
            data => updates.Writer.TryWrite(data), enabled:false);
        using var quit = new CancellationTokenSource();
        var run = Task.Run(() => worker.RunAsync(quit.Token));
        await Next(LinkState.Disabled);
        if (host.Finds != 0) throw new Exception("disabled startup queried desktop");
        worker.SetEnabled(true);
        await Next(LinkState.Connected);
        worker.Wake();
        await Next(LinkState.Connected);
        if (desktop.Cleared == "Test" || host.Finds != 1)
            throw new Exception("resume tore down a healthy connection");
        worker.Refresh();
        await Next(LinkState.Connected);
        if (host.Finds < 2) throw new Exception("explicit retry did not revalidate");
        worker.SetEnabled(false);
        await Next(LinkState.Disabled);
        if (desktop.Cleared != "Test") throw new Exception("disable left label");
        desktop.Pages = ["Restarted"];
        worker.SetEnabled(true);
        await Next(LinkState.Connected);
        quit.Cancel();
        await run.WaitAsync(timeout.Token);
        if (desktop.Cleared != "Restarted") throw new Exception("exit left label");

        // A setting can change while a slow log read is in progress.
        int paints = desktop.Paints;
        var stopped = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        PulseMonitor? during = null;
        during = new PulseMonitor(() => host, title =>
        {
            if (title != null) during!.SetEnabled(false);
            return new("12", "9K", "88%", "caution", "live");
        }, x => { if (x.State == LinkState.Disabled) stopped.TrySetResult(); }, enabled:true);
        using var quitSecond = new CancellationTokenSource();
        var second = Task.Run(() => during.RunAsync(quitSecond.Token));
        await stopped.Task.WaitAsync(timeout.Token);
        quitSecond.Cancel();
        await second.WaitAsync(timeout.Token);
        if (desktop.Paints != paints) throw new Exception("disabled while reading, still painted a stale frame");

        // Only an activation sample can make this host available. The first
        // activation must bypass the pending retry without polling once attached.
        host.Available = false;
        int samples = 0;
        bool Activated()
        {
            host.Available = true;
            return ++samples == 1;
        }
        using var quitWaiting = new CancellationTokenSource();
        var waiting = new PulseMonitor(() => host, _ => new("12", "9K", "88%", "caution", "live"),
            x => updates.Writer.TryWrite(x), true, Activated);
        while (updates.Reader.TryRead(out _)) { }
        var pending = Task.Run(() => waiting.RunAsync(quitWaiting.Token));
        await Next(LinkState.WaitingForDesktop);
        if ((await updates.Reader.ReadAsync(timeout.Token)).State != LinkState.Connected)
            throw new Exception("activation did not bypass backoff");
        await Next(LinkState.Connected);
        quitWaiting.Cancel();
        await pending.WaitAsync(timeout.Token);
        if (samples != 1) throw new Exception("foreground sampling continued while connected");
    }
}
