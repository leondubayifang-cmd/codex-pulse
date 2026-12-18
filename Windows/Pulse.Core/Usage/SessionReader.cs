using System.Buffers;
using System.Text.Json;

namespace Pulse.Core;

public sealed record Reading(string Speed, string Turn, string Cache, string Grade, string State,
    string Session = "", string TurnGrade = "neutral", string CacheGrade = "neutral", long? TurnKey = null);

/// <summary>Single-consumer reader for a local Codex home. No login files or network requests.</summary>
public sealed class SessionReader(string home)
{
    sealed record Candidate(string Id, DateTime Modified);
    readonly Dictionary<string, string> titles = new(StringComparer.OrdinalIgnoreCase);
    readonly Dictionary<string, Candidate> journals = new();
    readonly Dictionary<string, DateTime> excluded = new();
    readonly Stack<(FileSystemInfo Item, int Depth)> pending = new();
    (long Size, DateTime Modified)? indexStamp;
    DateTimeOffset? lastScan;
    JournalTail? tail;
    string? previousTarget;

    public Reading Read(string? title, DateTimeOffset now)
    {
        try
        {
            RefreshTitles();
            // A known remote title with no local journal must not fall back to another window.
            var matching = string.IsNullOrEmpty(title) ? [] :
                titles.Where(x => x.Value == title).Select(x => x.Key).Take(2).ToArray();
            string? match = matching.Length > 0 ? title : null;
            string? target = matching.Length == 1 ? matching[0] : null;
            if (target != previousTarget && target != null && !journals.Values.Any(x =>
                string.Equals(x.Id, target, StringComparison.OrdinalIgnoreCase)))
                FindByCreationDate(target, titles[target]);
            previousTarget = target;
            RefreshCatalog(now, match);

            var selected = journals.Where(x => match == null || titles.GetValueOrDefault(x.Value.Id) == match)
                .OrderByDescending(x => x.Value.Modified).FirstOrDefault();
            if (selected.Key != null && File.Exists(selected.Key))
            {
                if (tail?.Path != selected.Key) tail = new(selected.Key);
                string id = selected.Value.Id;
                var reading = tail.Poll(id, titles.GetValueOrDefault(id, "本地会话"), now);
                // A recent or ambiguously named log is useful for counters,
                // but cannot identify the assistant output in this window.
                if (reading != null)
                    return string.Equals(id, target, StringComparison.OrdinalIgnoreCase)
                        ? reading : reading with { TurnKey = null };
            }
            if (selected.Key != null) journals.Remove(selected.Key);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            tail = null;
            return new("读取受限", "—", "—", "neutral", "error");
        }
        tail = null;
        return new("等待会话", "—", "—", "neutral", "waiting");
    }

    void RefreshTitles()
    {
        var info = new FileInfo(Path.Combine(home, "session_index.jsonl"));
        if (!info.Exists || (info.Attributes & FileAttributes.ReparsePoint) != 0)
        {
            titles.Clear();
            indexStamp = null;
            return;
        }
        var stamp = (info.Length, info.LastWriteTimeUtc);
        if (stamp == indexStamp) return;
        using var file = JournalLines.Open(info.FullName);
        titles.Clear();
        indexStamp = null;
        const int limit = 4 * 1024 * 1024;
        JournalLines.Scan(file, Math.Max(0, info.Length - limit), limit, info.Length, (row, _) =>
        {
            using var doc = JsonDocument.Parse(row);
            if (doc.RootElement.Field("id").Text() is { Length: > 0 and <= 256 } id &&
                doc.RootElement.Field("thread_name").Text() is { Length: > 0 and <= 4096 } title)
                titles[id] = title;
        });
        indexStamp = stamp;
    }

    // UUIDv7 carries the creation day. Probe adjacent days for timezone offsets,
    // so reopening a named session does not wait for the entire catalog sweep.
    void FindByCreationDate(string id, string title)
    {
        if (!Guid.TryParseExact(id, "D", out var guid) || guid.Version != 7) return;
        static bool RegularDay(DirectoryInfo folder)
        {
            for (int i = 0; i < 4; i++)
            {
                if (!folder.Exists || (folder.Attributes & FileAttributes.ReparsePoint) != 0) return false;
                if (folder.Parent == null) return false;
                folder = folder.Parent;
            }
            return true;
        }

        long ms = Convert.ToInt64(guid.ToString("N")[..12], 16);
        if (ms > DateTimeOffset.MaxValue.ToUnixTimeMilliseconds() - 86_400_000) return;
        var utc = DateTimeOffset.FromUnixTimeMilliseconds(ms);
        foreach (int shift in new[] { 0, -1, 1 })
        {
            var day = utc.AddDays(shift);
            var folder = new DirectoryInfo(Path.Combine(home, "sessions",
                FormattableString.Invariant($"{day:yyyy/MM/dd}")));
            if (!RegularDay(folder)) continue;
            foreach (var entry in folder.EnumerateFiles("rollout-*.jsonl"))
            {
                if ((entry.Attributes & FileAttributes.ReparsePoint) == 0 &&
                    entry.Name.Contains(id, StringComparison.OrdinalIgnoreCase)) Consider(entry, title);
            }
        }
    }

    void RefreshCatalog(DateTimeOffset now, string? match)
    {
        var delay = TimeSpan.FromSeconds(journals.Count == 0 ? 1 : 5);
        if (pending.Count == 0 && (lastScan == null || now < lastScan || now - lastScan >= delay))
        {
            var root = new DirectoryInfo(Path.Combine(home, "sessions"));
            if (!root.Exists) { journals.Clear(); return; }
            lastScan = now;
            pending.Push((root, 0));
        }
        // Newest folders first. Keep scanning older days for resumed threads.
        int budget = 128;
        while (budget-- > 0 && pending.TryPop(out var work))
        {
            try
            {
                if ((work.Item.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                if (work.Item is DirectoryInfo folder)
                {
                    var items = work.Depth < 3
                        ? folder.EnumerateDirectories().Where(d => d.Name.All(char.IsAsciiDigit)).OrderBy(d => d.Name)
                            .Cast<FileSystemInfo>()
                        : folder.EnumerateFiles("rollout-*.jsonl").OrderBy(f => f.LastWriteTimeUtc);
                    foreach (var item in items) pending.Push((item, work.Depth + 1));
                }
                else Consider((FileInfo)work.Item, match);
            }
            catch (Exception ex) when (work.Depth > 0 && ex is IOException or UnauthorizedAccessException)
            {
                // The desktop can move or archive a journal during the sweep.
                journals.Remove(work.Item.FullName);
            }
        }
    }

    void Consider(FileInfo item, string? match)
    {
        string path = item.FullName;
        var modified = item.LastWriteTimeUtc;
        if (journals.TryGetValue(path, out var previous) && previous.Modified == modified) return;
        if (excluded.TryGetValue(path, out var skipped) && skipped == modified) return;
        journals.Remove(path);
        excluded.Remove(path);

        string? evict = null;
        if (journals.Count >= 128)
        {
            var oldest = journals.OrderBy(x => match != null && titles.GetValueOrDefault(x.Value.Id) == match)
                .ThenBy(x => x.Value.Modified).First();
            if (modified < oldest.Value.Modified && !(match != null && titles.Any(x => x.Value == match &&
                item.Name.Contains(x.Key, StringComparison.OrdinalIgnoreCase)))) return;
            evict = oldest.Key;
        }
        using var file = JournalLines.Open(path);
        if (MainSessionId(file) is not { } id)
        {
            if (excluded.Count >= 4096) excluded.Clear();
            excluded[path] = modified;
            return;
        }
        if (evict != null) journals.Remove(evict);
        journals[path] = new(id, modified);
    }

    internal static string? MainSessionId(FileStream file)
    {
        file.Position = 0;
        int limit = (int)Math.Min(file.Length, JournalLines.Block);
        var buffer = ArrayPool<byte>.Shared.Rent(limit);
        int pos = 0;
        try
        {
            while (pos < limit)
            {
                int count = file.Read(buffer, pos, Math.Min(32768, limit - pos));
                if (count == 0) return null;
                int end = Array.IndexOf(buffer, (byte)'\n', pos, count);
                pos += count;
                if (end < 0) continue;
                using var doc = JsonDocument.Parse(buffer.AsMemory(0, end));
                if (doc.RootElement.Field("type").Text() != "session_meta") return null;
                var meta = doc.RootElement.Field("payload");
                var source = meta.Field("source");
                if (source.Text() == "subagent" || source.Field("subagent").ValueKind != JsonValueKind.Undefined ||
                    meta.Field("thread_source").Text() == "subagent" ||
                    meta.Field("agent_path").Text()?.StartsWith("/root/", StringComparison.Ordinal) == true) return null;
                return meta.Field("id").Text() is { Length: > 0 and <= 256 } id ? id : null;
            }
        }
        catch (JsonException) { }
        catch (InvalidOperationException) { }
        finally
        {
            Array.Clear(buffer, 0, pos);
            ArrayPool<byte>.Shared.Return(buffer);
        }
        return null;
    }
}
