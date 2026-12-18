namespace Pulse.Core;

// Serialized by the app's single background worker. Deadlines use monotonic milliseconds.
public sealed class PulseLink : IAsyncDisposable
{
    readonly Func<IDesktop> createDesktop;
    readonly Func<long> now;
    LocalComposer? active;
    sealed record Scan(IDesktop Desktop, Endpoint? Endpoint);
    readonly List<Task<Scan>> pending = [];
    Task<Scan>? discovery;
    long started;
    long retryAt;
    int failures;
    LinkState state = LinkState.Connecting;

    public PulseLink(Func<IDesktop> createDesktop) : this(createDesktop, () => Environment.TickCount64) { }
    internal PulseLink(Func<IDesktop> createDesktop, Func<long> now)
    {
        this.createDesktop = createDesktop;
        this.now = now;
    }

    void Reset()
    {
        retryAt = 0;
        failures = 0;
    }

    internal void Recheck()
    {
        if (active != null) return; // PrepareAsync always verifies the current owner
        discovery = null;
        Reset();
    }

    void Retry()
    {
        failures = Math.Min(failures + 1, 3);
        retryAt = now() + (1000 << (failures - 1));
    }

    async Task<Scan> DiscoverAsync(CancellationToken token)
    {
        // WMI can outlive its wait. Each lookup owns a separate verification
        // cache so a late result cannot replace a newer process registration.
        // Allow at most one replacement while a previous provider is stuck.
        if (discovery != null && now() - started >= 3000)
        {
            if (discovery.IsCompletedSuccessfully)
            {
                var result = await discovery;
                if (result.Endpoint == null || !result.Desktop.Owns(result.Endpoint)) discovery = null;
            }
            else if (!discovery.IsCompleted && !pending.Any(job => job != discovery && !job.IsCompleted))
                discovery = null;
        }
        pending.RemoveAll(job => job != discovery && job.IsCompleted);
        if (discovery == null)
        {
            if (pending.Count >= 2) throw new TimeoutException();
            started = now();
            discovery = Task.Run(() =>
            {
                var desktop = createDesktop();
                return new Scan(desktop, desktop.Find());
            });
            pending.Add(discovery);
        }
        try { return await discovery.WaitAsync(TimeSpan.FromMilliseconds(750), token); }
        finally { if (discovery.IsCompleted) discovery = null; }
    }

    public async Task<Display> TickAsync(bool enabled, bool refresh, Func<string?, Reading> read, CancellationToken token)
    {
        if (!enabled || refresh)
        {
            await DisconnectAsync();
            Reset();
        }
        token.ThrowIfCancellationRequested();
        if (!enabled)
        {
            discovery = null;
            return new(read(null), state = LinkState.Disabled);
        }
        if (now() < retryAt) return new(read(null), state);

        Reading? reading = null;
        try
        {
            if (active == null)
            {
                var (desktop, endpoint) = await DiscoverAsync(token);
                token.ThrowIfCancellationRequested();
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
