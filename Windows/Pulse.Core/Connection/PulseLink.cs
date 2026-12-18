namespace Pulse.Core;

// Serialized by the app's single background worker. Deadlines use monotonic milliseconds.
public sealed class PulseLink : IAsyncDisposable
{
    readonly IDesktop desktop;
    readonly Func<long> now;
    LocalComposer? active;
    Task<Endpoint?>? discovery;
    long retryAt;
    int failures;
    LinkState state = LinkState.Connecting;

    public PulseLink(IDesktop desktop) : this(desktop, () => Environment.TickCount64) { }
    internal PulseLink(IDesktop desktop, Func<long> now)
    {
        this.desktop = desktop;
        this.now = now;
    }

    void Reset()
    {
        retryAt = 0;
        failures = 0;
    }

    void Retry()
    {
        failures = Math.Min(failures + 1, 3);
        retryAt = now() + (1000 << (failures - 1));
    }

    public async Task<Display> TickAsync(bool enabled, bool refresh, Func<string?, Reading> read, CancellationToken token)
    {
        if (!enabled || refresh)
        {
            await DisconnectAsync();
            Reset();
        }
        token.ThrowIfCancellationRequested();
        if (!enabled) return new(read(null), state = LinkState.Disabled);
        if (now() < retryAt) return new(read(null), state);

        Reading? reading = null;
        try
        {
            if (active == null)
            {
                // A single slow OS query must neither stall the tray nor leave an
                // unbounded number of blocked WMI calls after a wake or retry.
                var pending = discovery ??= Task.Run(desktop.Find);
                Endpoint? endpoint;
                try { endpoint = await pending.WaitAsync(TimeSpan.FromMilliseconds(750), token); }
                finally { if (pending.IsCompleted) discovery = null; }
                if (endpoint == null)
                {
                    Retry();
                    state = desktop.IsRunning ? LinkState.WaitingForConnection : LinkState.WaitingForDesktop;
                    return new(read(null), state);
                }
                active = new LocalComposer(desktop, endpoint);
            }
            string? title;
            using (var probe = Deadline(token))
                title = await active.PrepareAsync(probe.Token);

            reading = read(title);
            token.ThrowIfCancellationRequested();
            using var paint = Deadline(token);
            state = await active.PaintAsync(reading, paint.Token);
            Reset();
        }
        catch (Exception e) when (LocalComposer.Recoverable(e) || e is TimeoutException)
        {
            token.ThrowIfCancellationRequested();
            await DisconnectAsync();
            state = LinkState.Reconnecting;
            Retry();
        }
        return new(reading ?? read(null), state);
    }

    static CancellationTokenSource Deadline(CancellationToken token)
    {
        var limit = CancellationTokenSource.CreateLinkedTokenSource(token);
        limit.CancelAfter(1500);
        return limit;
    }

    async Task DisconnectAsync()
    {
        if (active == null) return;
        using var previous = active;
        active = null;
        using var limit = new CancellationTokenSource(450);
        await previous.ClearAsync(limit.Token);
    }

    public async ValueTask DisposeAsync() => await DisconnectAsync();
}
