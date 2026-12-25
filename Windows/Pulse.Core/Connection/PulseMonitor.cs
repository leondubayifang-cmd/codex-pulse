namespace Pulse.Core;

/// <summary>One worker owns all sockets and log cursors, including during a wake or retry.</summary>
public sealed class PulseMonitor(Func<IDesktop> createDesktop, Func<string?, Reading> read, Action<Display> publish,
                                 bool enabled, Func<bool>? desktopActivated = null)
{
    readonly SemaphoreSlim wake = new(0, 1);
    readonly object gate = new();
    CancellationTokenSource? operation;
    volatile bool inline = enabled;
    int generation;

    public void SetEnabled(bool value)
    {
        inline = value;
        Refresh();
    }

    public void Refresh()
    {
        lock (gate)
        {
            generation++;
            operation?.Cancel();
        }
        Signal();
    }

    // System events request an early ownership check, never an unconditional
    // removal of a healthy label or cancellation of an ongoing display update.
    public void Wake()
    {
        if (inline) Signal();
    }

    void Signal()
    {
        try { wake.Release(); }
        catch (SemaphoreFullException) { } // pending request already wakes the worker
    }

    async Task<bool> WaitAsync(bool waiting, CancellationToken quit)
    {
        if (!waiting || desktopActivated == null) return await wake.WaitAsync(1000, quit);
        for (int i = 0; i < 4; i++)
        {
            if (await wake.WaitAsync(250, quit)) return true;
            if (inline && desktopActivated()) return true;
        }
        return false;
    }

    public async Task RunAsync(CancellationToken quit)
    {
        await using var link = new PulseLink(createDesktop);
        int previous = 0;
        try
        {
            while (!quit.IsCancellationRequested)
            {
                int current;
                bool waiting = false;
                using var tick = CancellationTokenSource.CreateLinkedTokenSource(quit);
                lock (gate)
                {
                    current = generation;
                    operation = tick;
                }
                try
                {
                    var result = await link.TickAsync(inline, previous != current, read, tick.Token);
                    waiting = result.State is LinkState.WaitingForDesktop or LinkState.WaitingForConnection
                        or LinkState.MissingStoreIdentity or LinkState.MissingPortFile
                        or LinkState.Reconnecting or LinkState.NoPage or LinkState.NoToolbar
                        or LinkState.UnrecognizedToolbar;
                    if (!tick.IsCancellationRequested) publish(result);
                }
                catch (OperationCanceledException) when (tick.IsCancellationRequested) { }
                finally
                {
                    lock (gate) operation = null;
                    previous = current;
                }
                if (await WaitAsync(waiting, quit)) link.Recheck();
            }
        }
        catch (OperationCanceledException) when (quit.IsCancellationRequested) { }
    }
}
