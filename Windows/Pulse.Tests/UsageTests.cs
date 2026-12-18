using System.Text.Json;
using Pulse.Core;

namespace Pulse.Tests;

public static class UsageTests
{
    static readonly DateTimeOffset Epoch = DateTimeOffset.UnixEpoch;
    static string Row(object row) => JsonSerializer.Serialize(row) + "\r\n";
    static string Event(double time, string type, object? info = null, string? id = null) =>
        Row(new { type = "event_msg", timestamp = Epoch.AddSeconds(time), payload = new { type, info, turn_id = id } });

    static string Count(int time, long output, long total, long? cache = null, bool first = false, string? id = null)
    {
        var counters = new { output_tokens = output, total_tokens = total, input_tokens = total - output, cached_input_tokens = cache };
        return Event(time, "token_count", new { total_token_usage = counters, last_token_usage = first ? counters : null }, id);
    }

    static void Check(bool passed, string description)
    {
        if (!passed) throw new InvalidOperationException("Session reader: " + description);
    }

    static void Sampling()
    {
        var meter = new UsageMeter();
        void Ingest(string line) => meter.Ingest(UsageEvent.Parse(System.Text.Encoding.UTF8.GetBytes(line))!.Value);
        Reading At(double seconds) => meter.Snapshot(Epoch.AddSeconds(seconds), "sample");

        Ingest(Count(0, 800, 4_000));
        Ingest(Event(1, "turn_started", id: "a"));
        Check(At(1) is { State: "thinking", Speed: "等待输出", Grade: "neutral" },
            "active turn is ready for stream sampling before the first count");
        Ingest(Count(13, 1_015, 5_000));
        Check(At(13) is { State: "estimated", Speed: "17.9", Grade: "caution" },
            "one recent interval gives an estimate below 18 without rounding up");
        Ingest(Count(25, 1_535, 6_000));
        Check(At(33) is { State: "live", Speed: "30.6", Grade: "good" },
            "two 12s intervals at age 8s use measured speed, not the estimate's grade");
        Ingest(Count(35, 1_535, 6_000));
        Check(At(37) is { State: "estimated", Speed: "43.3", Grade: "good" },
            "age 12s uses the last short interval and duplicate counts do not renew it");
        Check(At(37.1) is { State: "thinking", Grade: "neutral" }, "stale interval cannot stand in for new output");
        Ingest(Count(55, 2_075, 7_000));
        Check(At(55) is { State: "estimated", Speed: "18", Grade: "normal" }, "30s maximum for a recent interval");
        Ingest(Count(86, 2_385, 8_000));
        Check(At(86).State == "thinking", "long gap suppressed");
        Ingest(Count(87, 2_415, 8_100));
        Ingest(Count(88, 2_415, 8_200));
        Check(At(88) is { State: "thinking", Grade: "neutral" }, "input-only update cannot revive live output");
        Ingest(Event(96, "turn_completed", id: "a"));
        Ingest(Event(97, "task_complete", id: "a"));
        Ingest(Count(98, 2_700, 9_000));
        Check(At(100) is { State: "average", Speed: "17", Grade: "neutral", Turn: "4.2K" },
            "turn average uses all 1615 tokens over 95s, frozen at first completion");
        Ingest(Event(105, "task_started", id: "b"));
        Ingest(Count(106, 2_700, 9_000));
        Ingest(Event(107, "task_complete", id: "b"));
        Check(At(107) is { State: "waiting", Speed: "—" }, "finished without new output");
        Ingest(Event(108.8, "task_started", id: "c"));
        Ingest(Count(109, 2_900, 10_000));
        Ingest(Event(109, "turn_aborted", id: "c"));
        Check(At(109) is { State: "waiting", Speed: "—" }, "sub-second replay cannot inflate a turn rate");
        Ingest(Event(110, "task_started", id: "d"));
        Ingest(Count(111, 20, 100));
        Ingest(Count(112, 40, 200));
        Ingest(Event(113, "task_complete", id: "d"));
        Check(At(113) is { State: "waiting", Speed: "—", Turn: "—" }, "counter rollback invalidates the baseline");
        Ingest(Event(114, "task_started", id: "e"));
        Ingest(Count(115, 140, 400, id: "d"));
        Check(At(115) is { State: "thinking", Turn: "—" }, "a previous turn's late count cannot start sampling");
        Ingest(Count(116, 90, 300, id: "e"));
        Check(At(116) is { State: "estimated", Speed: "25", Turn: "100" }, "correct turn retains its own baseline");

        meter = new UsageMeter();
        Ingest(Count(0, 200, 300));
        Ingest(Count(4, 300, 500));
        Check(At(4) is { State: "waiting", Speed: "采样中", TurnKey: null }, "partial log without a turn start is still sampling");
        Ingest(Count(8, 400, 650));
        Check(At(8) is { State: "live", Speed: "25" }, "two fresh measured intervals still work in a partial log");
        Ingest(Event(9, "task_complete"));
        Check(At(9) is { State: "waiting", Speed: "—" }, "partial log cannot report a full-turn average");
    }

    public static void Run()
    {
        Sampling();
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
            File.WriteAllText(index, Row(new { id = "M", thread_name = "前台" }) +
                Row(new { id = "offline", thread_name = "Remote" }) + Row(new { id = "other", thread_name = "Other" }));
            var file = Rollout("m");
            File.WriteAllText(file, Meta("m") + Event(0, "task_started") + Count(5, 100, 500, 200, first: true) +
                Count(8, 100, 500, 200, first: true) + Count(10, 150, 1000, 425));
            File.WriteAllText(Rollout("child"), Meta("child", "/root/test") + Count(9, 5, 10));
            File.SetLastWriteTimeUtc(file, Epoch.UtcDateTime);
            Check(Read(10) is { Session: "前台", Speed: "15", Turn: "1K", Cache: "50%", State: "live",
                Grade: "caution", TurnGrade: "good", CacheGrade: "neutral" }, "live rate, duplicate counts, ignore child");
            Check(Read(19) is { State: "estimated", Speed: "10", Grade: "caution" }, "single interval fallback");
            Check(Read(20, "Remote") is { Session: "", Turn: "—" }, "never show another chat for a known remote title");

            File.AppendAllText(file, Event(21, "task_complete") + Event(25, "turn_started", id: "t2") +
                Count(26, 150, 1000) + Count(27, 210, 1500, 1270) + Event(28, "turn_started", id: "t2") +
                "{not json}\n" + Count(29, 270, 2000, 1700)[..^1]);
            var active = Read(29, "前台");
            Check(active is { Speed: "30", Turn: "500", State: "estimated" }, "incomplete record, duplicate start");
            Check(active.TurnKey == 25_000, "unique title permits stream sampling even if session id casing varies");
            Check(Read(29, "Unknown").TurnKey == null, "no stream on recent fallback");
            File.AppendAllText(file, "\n" + Event(30, "task_complete", id: "t1") + Count(15, 50, 150));
            Check(Read(30, "前台") is { Speed: "30", Grade: "good", Turn: "1K", Cache: "98%", CacheGrade: "good" },
                "completed partial record, mismatched completion and out-of-order count");
            File.AppendAllText(file, Event(31, "turn_aborted", id: "t2"));
            var aborted = Read(31, "前台");
            Check(aborted is { State: "average", Speed: "20", Grade: "neutral" }, "aborted turn");
            Check(aborted.TurnKey == null, "no stream on aborted turn");

            File.WriteAllText(file, Meta("m") + Event(32, "task_started") + Count(33, 500, 40_000) +
                Count(35, 600, 41_000) + Count(37, 670, 42_000));
            Check(Read(37, "前台") is { Turn: "—", Cache: "—", Grade: "good" }, "replacement, inherited baseline");
            File.AppendAllText(file, Count(38, 2, 5, 4));
            Check(Read(38, "前台") is { State: "thinking", Turn: "—", Cache: "—" }, "counter rollback and invalid cache");

            File.WriteAllText(Rollout("other"), Meta("other") + Event(40, "task_started") + Count(41, 5, 105, 90, true));
            File.SetLastWriteTimeUtc(file, Epoch.UtcDateTime);
            Check(Read(45).Session == "Other", "resumed main journal");
            Check(Read(45, "前台").Session == "前台", "title takes priority over activity");
            File.AppendAllText(index, Row(new { id = "other", thread_name = "前台" }));
            var ambiguous = Read(47, "前台");
            Check(ambiguous is { Turn: "105", CacheGrade: "normal" }, "duplicate title selects most recent main");
            Check(ambiguous.TurnKey == null, "no stream on ambiguous titles");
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
            Check(Read(75) is { Turn: "410", Cache: "90%", State: "average", Speed: "22" },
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
