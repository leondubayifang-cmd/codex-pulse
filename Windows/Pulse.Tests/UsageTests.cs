using System.Text.Json;
using Pulse.Core;

namespace Pulse.Tests;

public static class UsageTests
{
    static readonly DateTimeOffset Epoch = DateTimeOffset.UnixEpoch;
    static string Row(object row) => JsonSerializer.Serialize(row) + "\r\n";
    static string Event(double time, string type, object? info = null, string? id = null) =>
        Row(new { type = "event_msg", timestamp = Epoch.AddSeconds(time), payload = new { type, info, turn_id = id } });

    static string Count(int time, long output, long total, long? cache = null, bool first = false)
    {
        var counters = new { output_tokens = output, total_tokens = total, input_tokens = total - output, cached_input_tokens = cache };
        return Event(time, "token_count", new { total_token_usage = counters, last_token_usage = first ? counters : null });
    }

    static void Check(bool passed, string description)
    {
        if (!passed) throw new InvalidOperationException("Session reader: " + description);
    }

    public static void Run()
    {
        var home = Directory.CreateTempSubdirectory("pulse-usage-");
        try
        {
            var reader = new SessionReader(home.FullName);
            Reading Read(int seconds, string? title = null) => reader.Read(title, Epoch.AddSeconds(seconds));
            Check(Read(0) is { State: "waiting", Cache: "—", Turn: "—" }, "waiting for first session");

            var folder = home.CreateSubdirectory("sessions/2026/01/02");
            string Meta(string id, string path = "/root") =>
                Row(new { type = "session_meta", payload = new { id, agent_path = path } });
            string Rollout(string id) => Path.Combine(folder.FullName, $"rollout-2026-01-02-{id}.jsonl");
            var index = Path.Combine(home.FullName, "session_index.jsonl");
            File.WriteAllText(index, Row(new { id = "m", thread_name = "前台" }) +
                Row(new { id = "offline", thread_name = "Remote" }) + Row(new { id = "other", thread_name = "Other" }));
            var file = Rollout("m");
            File.WriteAllText(file, Meta("m") + Event(0, "task_started") + Count(5, 100, 500, 200, first: true) +
                Count(8, 100, 500, 200, first: true) + Count(10, 150, 1000, 425));
            File.WriteAllText(Rollout("child"), Meta("child", "/root/test") + Count(9, 5, 10));
            File.SetLastWriteTimeUtc(file, Epoch.UtcDateTime);
            Check(Read(10) is { Session: "前台", Speed: "15", Turn: "1K", Cache: "50%", State: "live",
                Grade: "caution", TurnGrade: "good", CacheGrade: "neutral" }, "live rate, duplicate counts, ignore child");
            Check(Read(19) is { State: "last", Speed: "10", Grade: "neutral" }, "stale sample");
            Check(Read(20, "Remote") is { Session: "", Turn: "—" }, "never show another chat for a known remote title");

            File.AppendAllText(file, Event(21, "task_complete") + Event(25, "turn_started", id: "t2") +
                Count(26, 150, 1000) + Count(27, 210, 1500, 1270) + Event(28, "turn_started", id: "t2") +
                "{not json}\n" + Count(29, 270, 2000, 1700)[..^1]);
            Check(Read(29, "前台") is { Speed: "30", Turn: "500", State: "last" }, "incomplete record, duplicate start");
            File.AppendAllText(file, "\n" + Event(30, "task_complete", id: "t1") + Count(15, 50, 150));
            Check(Read(30, "前台") is { Speed: "30", Grade: "good", Turn: "1K", Cache: "98%", CacheGrade: "good" },
                "completed partial record, mismatched completion and out-of-order count");
            File.AppendAllText(file, Event(31, "turn_aborted", id: "t2"));
            Check(Read(31, "前台").State == "last", "aborted turn");

            File.WriteAllText(file, Meta("m") + Event(32, "task_started") + Count(33, 500, 40_000) +
                Count(35, 600, 41_000) + Count(37, 670, 42_000));
            Check(Read(37, "前台") is { Turn: "—", Cache: "—", Grade: "good" }, "replacement, inherited baseline");
            File.AppendAllText(file, Count(38, 2, 5, 4));
            Check(Read(38, "前台") is { State: "waiting", Turn: "—", Cache: "—" }, "counter rollback and invalid cache");

            File.WriteAllText(Rollout("other"), Meta("other") + Event(40, "task_started") + Count(41, 5, 105, 90, true));
            File.SetLastWriteTimeUtc(file, Epoch.UtcDateTime);
            Check(Read(45).Session == "Other", "resumed main journal");
            Check(Read(45, "前台").Session == "前台", "title takes priority over activity");
            File.AppendAllText(index, Row(new { id = "other", thread_name = "前台" }));
            Check(Read(47, "前台") is { Turn: "105", CacheGrade: "normal" }, "duplicate title selects most recent main");
            File.Delete(Rollout("other"));

            File.WriteAllText(file, Meta("m") + Count(50, 100, 200) + Event(51, "turn_started") +
                Row(new { type = "response_item", text = new string('x', 5_000_000) }) +
                Count(53, 145, 5_000_200, 0) + Count(55, 195, 8_000_200, 0));
            reader = new SessionReader(home.FullName);
            Reading restored = Read(55);
            for (int i = 0; i < 10 && restored.Turn == "—"; i++) restored = Read(55);
            Check(restored is { Turn: "8M", TurnGrade: "caution", Speed: "23.7", Grade: "normal" },
                "cold recovery across giant tool output");
            File.AppendAllText(file, Count(57, 405, 8_000_405));
            for (int i = 0; i < 5; i++) Check(Read(57).Grade == "normal", "repeated polls must not accelerate color change");
            File.AppendAllText(file, Count(59, 605, 8_000_605));
            Check(Read(59).Grade == "normal", "two consecutive new readings");
            File.AppendAllText(file, Count(61, 805, 8_000_805));
            Check(Read(61).Grade == "good", "three consecutive new readings");

            File.WriteAllText(file, Meta("m", "/root/child") + Count(62, 10, 200, 190));
            Check(Read(62).Cache == "—", "active file replaced by a child must not retain its old identity");
            File.Delete(file);
            Check(Read(63) is { Turn: "—", Session: "" }, "deleted file clears readings");
            File.WriteAllText(Rollout("nested"), Row(new { type = "session_meta", payload = new
                { id = "nested", source = new { subagent = new { thread_spawn = new { depth = 1 } } } } }) + Count(64, 10, 200));
            File.WriteAllText(Rollout("child2"), Row(new { type = "session_meta", payload = new
                { id = "child2", thread_source = "subagent" } }) + Count(64, 10, 200));
            Check(Read(69).Session == "", "all child source formats ignored");
            File.WriteAllText(file, Meta("m") + Event(69, "turn_started") + Count(70, 20, 100, 40, true));
            Check(Read(71) is { Session: "前台", Turn: "100" }, "discover first journal promptly after waiting");
            var replaced = File.GetLastWriteTimeUtc(file);
            File.WriteAllText(file, Meta("m") + Event(69, "turn_started") + Count(70, 20, 100, 60, true));
            File.SetLastWriteTimeUtc(file, replaced);
            Check(Read(71).Cache == "75%", "same-size replacement recovers fresh counters");

            File.AppendAllText(file,
                "{not json\n" + Event(72, "token_count", new { total_token_usage = 42 }) +
                Event(72, "token_count", new { total_token_usage = new { total_tokens = 1e30, output_tokens = 1 } }) +
                Event(72, "token_count").Replace("token_count", "\\ud800") + Count(72, 500, 499) +
                Row(new { type = "event_msg", timestamp = "invalid", payload = 7 }));
            using (var stream = new FileStream(file, FileMode.Append)) stream.Write([0xff, 0xee, 10]);
            Check(Read(72) is { Turn: "100", Cache: "75%" }, "bad UTF-8, wrong types and invalid counters");
            File.AppendAllText(file, Count(73, 80, 300, 220));
            Check(Read(73) is { Turn: "300", Cache: "100%", State: "live", Grade: "normal" },
                "valid sample after malformed rows");

            File.AppendAllText(file, Row(new { type = "response_item", text = new string('x', 2_621_440) }) +
                Count(74, 110, 410, 270) + Event(74, "task_complete"));
            _ = Read(74);
            Check(Read(75) is { Turn: "410", Cache: "90%", State: "last", Speed: "30" },
                "drain a large append even when no further records arrive");

            // A resumed older conversation must not wait for a long history sweep.
            var old = home.CreateSubdirectory("sessions/2025/01/02");
            string oldId = Guid.CreateVersion7(new DateTimeOffset(2025, 1, 2, 12, 0, 0, TimeSpan.Zero)).ToString();
            File.WriteAllText(Path.Combine(old.FullName, $"rollout-{oldId}.jsonl"),
                Meta(oldId) + Event(74, "turn_started") + Count(75, 15, 95, 60, true));
            File.AppendAllText(index, Row(new { id = oldId, thread_name = "Resumed" }));
            for (int i = 0; i < 130; i++) File.WriteAllText(Rollout("agent" + i), Meta("agent" + i, "/root/test"));
            reader = new SessionReader(home.FullName);
            Check(Read(75, "Resumed") is { Session: "Resumed", Turn: "95" }, "cold lookup by title across years");
        }
        finally { home.Delete(recursive: true); }
    }
}
