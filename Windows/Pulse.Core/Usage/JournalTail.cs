using System.Buffers;
using System.Security.Cryptography;
using System.Text.Json;

namespace Pulse.Core;

// Process only complete UTF-8 records. Overlap at the end keeps a row on its
// starting block. Skip oversized tool output without storing a transcript.
internal static class JournalLines
{
    const int RowLimit = 256 * 1024;
    public const int Block = 2 * 1024 * 1024;

    public static FileStream Open(string path) => new(path, FileMode.Open, FileAccess.Read,
        FileShare.ReadWrite | FileShare.Delete);

    public static long Scan(FileStream input, long start, long length, long size,
        Action<ReadOnlyMemory<byte>, long> visit)
    {
        long end = Math.Min(size, start + length);
        if (start >= end) return start;
        long origin = Math.Max(0, start - 1);
        int count = checked((int)(Math.Min(size, end + RowLimit) - origin));
        var buffer = ArrayPool<byte>.Shared.Rent(count);
        try
        {
            input.Position = origin;
            input.ReadExactly(buffer.AsSpan(0, count));
            int pos = 0;
            if (origin < start)
            {
                int skip = Array.IndexOf(buffer, (byte)'\n', 0, count);
                if (skip == -1) return end;
                pos = skip + 1;
            }
            while (origin + pos < end)
            {
                int next = Array.IndexOf(buffer, (byte)'\n', pos, count - pos);
                if (next == -1) return count - pos > RowLimit ? end : origin + pos;
                if (next > pos && next - pos <= RowLimit)
                {
                    try { visit(buffer.AsMemory(pos, next - pos), origin + pos); }
                    catch (JsonException) { } // A malformed row cannot invalidate later samples.
                    catch (InvalidOperationException) { } // Invalid UTF-8 or unpaired surrogate.
                }
                pos = next + 1;
            }
            return origin + pos;
        }
        finally { ArrayPool<byte>.Shared.Return(buffer, clearArray: true); }
    }
}

// A large rollout should yield its newest readings at once. Search one older
// block per poll for the current turn's baseline, then replay from that record.
internal sealed class JournalTail(string path)
{
    sealed class Cursor(long offset)
    {
        public long Position { get; private set; } = offset;
        public UsageMeter Meter { get; } = new();

        public void Advance(FileStream file, long size) =>
            Position = JournalLines.Scan(file, Position, JournalLines.Block, size, (row, _) =>
            {
                if (UsageEvent.Parse(row) is { } entry) Meter.Ingest(entry);
            });
    }

    public string Path => path;
    Cursor live = new(0);
    Cursor? replay;
    long searchEnd, lastSize = -1;
    bool foundStart;
    DateTime modified;
    byte[] fence = [];

    static byte[] Fence(FileStream file, long size)
    {
        Span<byte> bytes = stackalloc byte[(int)Math.Min(128, size)];
        file.Position = size - bytes.Length;
        file.ReadExactly(bytes);
        return SHA256.HashData(bytes);
    }

    public Reading? Poll(string id, string title, DateTimeOffset now)
    {
        var next = new FileInfo(path);
        if ((next.Attributes & FileAttributes.ReparsePoint) != 0) throw new IOException();
        using var file = JournalLines.Open(path);
        long size = file.Length;
        bool reset = lastSize < 0 || size < lastSize || (lastSize == size && modified != next.LastWriteTimeUtc) ||
            (lastSize > 0 && !Fence(file, lastSize).AsSpan().SequenceEqual(fence));
        // A wake can leave several blocks unread even when the writer has stopped.
        if (!reset && lastSize == size && live.Position == size && replay == null && searchEnd == 0)
            return live.Meter.Snapshot(now, title);
        if (reset)
        {
            // A replaced journal may belong to another session or an agent.
            if (SessionReader.MainSessionId(file) != id) return null;
            searchEnd = Math.Max(0, size - JournalLines.Block);
            live = new(searchEnd);
            replay = null;
            foundStart = false;
        }
        modified = next.LastWriteTimeUtc;
        lastSize = size;
        fence = Fence(file, size);
        live.Advance(file, size);
        if (live.Meter.HasBaseline) searchEnd = 0;
        if (searchEnd > 0) Search(file, size);
        if (replay != null)
        {
            replay.Advance(file, size);
            if (replay.Position == live.Position)
            {
                live = replay;
                replay = null;
            }
        }
        return live.Meter.Snapshot(now, title);
    }

    void Search(FileStream file, long size)
    {
        long begin = Math.Max(0, searchEnd - JournalLines.Block);
        long? previous = null, baseline = null;
        bool needCount = foundStart || live.Meter.HasStart;
        JournalLines.Scan(file, begin, searchEnd - begin, size, (row, offset) =>
        {
            if (UsageEvent.Parse(row) is not { } item) return;
            if (item.Usage.HasValue) previous = offset;
            if (item.StartsTurn)
            {
                foundStart = true;
                baseline = previous;
            }
        });
        if (needCount) baseline = previous;
        searchEnd = begin;
        if (baseline != null || begin == 0)
        {
            replay = new(baseline ?? 0);
            searchEnd = 0;
        }
    }
}
