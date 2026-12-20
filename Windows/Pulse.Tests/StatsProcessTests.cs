using System.Diagnostics;
using System.Text;
using System.Text.Json;
using Pulse.Core;

namespace Pulse.Tests;

internal static class StatsProcessTests
{
    // A real child process (this test binary) makes BOMs, ordering and missing EOF visible.
    public static void Fixture()
    {
        Console.InputEncoding = Console.OutputEncoding = new UTF8Encoding(false);
        while (Console.ReadLine() is { } line)
        {
            Console.WriteLine("invalid");
            Console.WriteLine(JsonSerializer.Serialize(new { type = "data", line }));
        }
        Console.WriteLine("""{"type":"data","line":"EOF ✓"}""");
    }

    public static async Task Run()
    {
        var start = new ProcessStartInfo(Environment.ProcessPath!);
        if (Path.GetFileNameWithoutExtension(start.FileName) == "dotnet")
            start.ArgumentList.Add(typeof(StatsProcessTests).Assembly.Location);
        start.ArgumentList.Add("--stats-fixture");
        List<string> received = [];
        var child = new StatsProcess(message =>
        {
            if (message is Snapshot data) received.Add(JsonElement.Parse(data.Json).GetProperty("line").GetString()!);
            return Task.CompletedTask;
        }, start);
        string[] lines = ["""{"type":"show"}""", """{"type":"assign","ids":["x"],"project":"中文"}""", """{"type":"hide"}"""];
        foreach (string line in lines)
            if (!child.Send(line)) throw new Exception("lost queued command");
        child.Stop();
        await child.Completion.WaitAsync(TimeSpan.FromSeconds(8));
        if (child.Send(lines[0]) || !received.SequenceEqual(lines.Append("EOF ✓")))
            throw new Exception("helper must receive ordered UTF-8 messages then EOF");

        var missing = new StatsProcess(_ => Task.CompletedTask,
            new ProcessStartInfo(Path.Combine(AppContext.BaseDirectory, "Missing.exe")));
        await missing.Completion.WaitAsync(TimeSpan.FromSeconds(3));
        if (missing.Send(lines[0])) throw new Exception("missing process should stop accepting work");
    }
}
