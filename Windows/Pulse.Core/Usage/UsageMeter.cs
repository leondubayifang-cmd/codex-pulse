using System.Globalization;
using System.Text.Json;

namespace Pulse.Core;

internal static class JournalJson
{
    internal static JsonElement Field(this JsonElement json, string key) =>
        json.ValueKind == JsonValueKind.Object && json.TryGetProperty(key, out var value) ? value : default;

    internal static string? Text(this JsonElement json) =>
        json.ValueKind == JsonValueKind.String ? json.GetString() : null;

    internal static long? Number(this JsonElement json) =>
        json.ValueKind == JsonValueKind.Number && json.TryGetInt64(out var number) && number >= 0 ? number : null;
}

internal readonly record struct Counters(long Total, long Output, long? Input, long? Cached)
{
    public double? CachePercent => Input > 0 && Cached <= Input ? 100d * Cached / Input : null;
}

internal readonly record struct UsageEvent(DateTimeOffset Time, string Kind, string? Id, Counters? Usage, bool First)
{
    public bool StartsTurn => Kind is "task_started" or "turn_started";

    // Reduce a rollout record to timing and counters. Keep no messages, tool output or prompts.
    public static UsageEvent? Parse(ReadOnlyMemory<byte> row)
    {
        if (row.Span.IndexOf("\"event_msg\""u8) < 0) return null;
        using var doc = JsonDocument.Parse(row);
        var json = doc.RootElement;
        var timestamp = json.Field("timestamp");
        if (json.Field("type").Text() != "event_msg" || timestamp.ValueKind != JsonValueKind.String ||
            !timestamp.TryGetDateTimeOffset(out var time)) return null;

        var payload = json.Field("payload");
        var kind = payload.Field("type").Text();
        var id = payload.Field("turn_id").Text();
        if (kind is "task_started" or "turn_started" or "task_complete" or "turn_completed" or "turn_aborted")
            return new(time, kind, id, null, false);
        if (kind != "token_count") return null;

        var info = payload.Field("info");
        var current = info.Field("total_token_usage");
        var last = info.Field("last_token_usage");
        if (current.Field("total_tokens").Number() is not long total ||
            current.Field("output_tokens").Number() is not long output || output > total) return null;
        var first = last.Field("total_tokens").Number() == total && last.Field("output_tokens").Number() == output;
        return new(time, kind, id, new Counters(total, output, current.Field("input_tokens").Number(),
            current.Field("cached_input_tokens").Number()), first);
    }
}

// Keep these rules in sync with PulseCore's UsageMeter, InlineMetrics and SpeedStabilizer.
internal sealed class UsageMeter
{
    readonly record struct Interval(DateTimeOffset End, double Seconds, long Output);
    readonly List<Interval> intervals = new(3);
    Counters? counts;
    (DateTimeOffset At, long Output)? anchor;
    DateTimeOffset latest;
    DateTimeOffset? start, gradedAt;
    long? baseline, turn;
    bool ended;
    string? turnId;
    int turnNumber;
    string confirmed = "neutral", pending = "";
    int pendingCount;

    public bool HasStart => start.HasValue;
    public bool HasBaseline => baseline.HasValue;

    public void Ingest(UsageEvent row)
    {
        if (row.Time < latest) return;
        if (row.StartsTurn)
        {
            if (row.Id != null && row.Id == turnId) return;
            start = row.Time;
            turnNumber++;
            turnId = row.Id;
            baseline = counts?.Total;
            turn = null;
            ended = false;
            intervals.Clear();
            anchor = counts is { } previous ? (row.Time, previous.Output) : null;
        }
        else if (row.Usage is { } next)
        {
            Count(row.Time, next, row.First);
        }
        else
        {
            if (row.Id != null && turnId != null && row.Id != turnId) return;
            ended = true;
        }
        latest = row.Time;
    }

    void Count(DateTimeOffset time, Counters next, bool first)
    {
        var previous = counts;
        counts = next;
        if (previous is { } old)
        {
            if (next.Total < old.Total || next.Output < old.Output)
            {
                turn = baseline = null;
                intervals.Clear();
                anchor = (time, next.Output);
                return;
            }
            // Limit updates can repeat counters. They must not move the sampling clock.
            if (next.Total == old.Total && next.Output == old.Output) return;
        }
        else if (first && start is { } began)
        {
            baseline = 0;
            anchor = (began, 0);
        }
        if (!ended) turn = next.Total - baseline;
        if (anchor is { } from)
        {
            var duration = (time - from.At).TotalSeconds;
            if (duration < 0.5) return;
            if (intervals.Count == 3) intervals.RemoveAt(0);
            intervals.Add(new(time, duration, next.Output - from.Output));
        }
        anchor = (time, next.Output);
    }

    public Reading Snapshot(DateTimeOffset now, string title)
    {
        var state = "waiting";
        var speed = "采样中";
        var grade = "neutral";
        if (intervals.Count > 0)
        {
            var last = intervals[^1];
            int first = intervals.FindLastIndex(i => i.Seconds > 12) + 1;
            bool live = !ended && (now - last.End).TotalSeconds is >= 0 and <= 8 && intervals.Count - first >= 2;
            if (!live) first = intervals.Count - 1;
            double seconds = 0, output = 0;
            for (int i = first; i < intervals.Count; i++)
            {
                seconds += intervals[i].Seconds;
                output += intervals[i].Output;
            }
            var rate = output / seconds;
            speed = live && rate is >= 10 and < 100
                ? (Math.Floor(rate * 10) / 10).ToString("0.#", CultureInfo.InvariantCulture)
                : Compact(rate);
            state = live ? "live" : "last";
            if (live) grade = Stabilize(rate, last.End);
        }
        if (state != "live") pendingCount = 0;
        double? cache = counts?.CachePercent;
        string turnGrade = turn switch { null => "neutral", < 1_000_000 => "good", < 8_000_000 => "normal", _ => "caution" };
        string cacheGrade = cache switch
        {
            null => "neutral", < 90 => turnNumber <= 2 ? "neutral" : "caution", < 98 => "normal", _ => "good"
        };
        return new(speed, turn is { } tokens ? Compact(tokens) : "—",
            cache is { } hit ? Math.Round(hit).ToString(CultureInfo.InvariantCulture) + "%" : "—",
            grade, state, title, turnGrade, cacheGrade);
    }

    string Stabilize(double rate, DateTimeOffset end)
    {
        if (end <= gradedAt) return confirmed;
        gradedAt = end;
        string proposed = rate switch { < 18 => "caution", < 30 => "normal", _ => "good" };
        pendingCount = pending == proposed ? pendingCount + 1 : 1;
        pending = proposed;
        if (confirmed == "neutral" || confirmed == proposed || pendingCount >= 3)
        {
            confirmed = proposed;
            pendingCount = 0;
        }
        return confirmed;
    }

    static string Compact(double value)
    {
        string[] suffixes = ["", "K", "M", "B", "T", "P", "E"];
        int unit = 0;
        while (value >= 999.95 && unit < suffixes.Length - 1) { value /= 1000; unit++; }
        return value.ToString(value >= (unit == 0 ? 10 : 100) ? "0" : "0.#", CultureInfo.InvariantCulture) + suffixes[unit];
    }
}
