namespace Pulse.Core;

/// <summary>One worker owns all sockets and log cursors, including during a wake or retry.</summary>
public sealed class PulseMonitor(IDesktop desktop, Func<string?, Reading> read, Action<Display> publish, bool enabled)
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
        try { wake.Release(); }
        catch (SemaphoreFullException) { } // pending request already wakes the worker
    }

    public async Task RunAsync(CancellationToken quit)
    {
        await using var link = new PulseLink(desktop);
        int previous = 0;
        try
        {
            while (!quit.IsCancellationRequested)
            {
                int current;
                using var tick = CancellationTokenSource.CreateLinkedTokenSource(quit);
                lock (gate)
                {
                    current = generation;
                    operation = tick;
                }
                try
                {
                    var result = await link.TickAsync(inline, previous != current, read, tick.Token);
                    if (!tick.IsCancellationRequested) publish(result);
                }
                catch (OperationCanceledException) when (tick.IsCancellationRequested) { }
                finally
                {
                    lock (gate) operation = null;
                    previous = current;
                }
                await wake.WaitAsync(1000, quit);
            }
        }
        catch (OperationCanceledException) when (quit.IsCancellationRequested) { }
    }
}
