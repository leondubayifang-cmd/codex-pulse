using System.ComponentModel;
using System.Diagnostics;
using System.Text;
using System.Threading.Channels;

namespace Pulse.Core;

public sealed class StatsProcess
{
    readonly Channel<string> pending = Channel.CreateBounded<string>(32);

    public StatsProcess(Func<StatsMessage, Task> receive)
        : this(receive, new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "PulseStats.exe"))) { }

    internal StatsProcess(Func<StatsMessage, Task> receive, ProcessStartInfo start)
    {
        start.UseShellExecute = false;
        start.CreateNoWindow = true;
        start.RedirectStandardInput = start.RedirectStandardOutput = true;
        start.StandardInputEncoding = start.StandardOutputEncoding = new UTF8Encoding(false);
        Completion = Task.Run(() => Pump(start, receive));
    }

    // A single writer preserves show / command / hide order without blocking WPF.
    // Closing stdin on exit lets the helper commit its index or finish the update handoff.
    async Task Write(StreamWriter input)
    {
        using (input)
        {
            input.AutoFlush = true;
            await foreach (var command in pending.Reader.ReadAllAsync())
                await input.WriteLineAsync(command);
        }
    }

    async Task Pump(ProcessStartInfo start, Func<StatsMessage, Task> receive)
    {
        try
        {
            using var child = Process.Start(start);
            if (child == null) return;
            var writer = Write(child.StandardInput);
            try
            {
                while (await child.StandardOutput.ReadLineAsync() is string line)
                    if (StatsMessage.Parse(line) is { } message) await receive(message);
            }
            finally
            {
                Stop();
                await writer;
            }
        }
        catch (Exception e) when (e is IOException or Win32Exception or UnauthorizedAccessException
            or InvalidOperationException or OperationCanceledException) { }
        finally { Stop(); }
    }

    public Task Completion { get; }
    public bool Send(string line) => pending.Writer.TryWrite(line);
    public void Stop() => pending.Writer.TryComplete();
}
