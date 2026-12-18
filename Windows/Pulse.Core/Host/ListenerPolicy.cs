using System.Buffers.Binary;

namespace Pulse.Core;

/// GetExtendedTcpTable(TCP_TABLE_OWNER_PID_LISTENER) yields a DWORD count followed
/// by MIB_TCPROW_OWNER_PID or MIB_TCP6ROW_OWNER_PID entries. Ports use network order.
public static class ListenerPolicy
{
    public static bool Owns(ReadOnlySpan<byte> v4, ReadOnlySpan<byte> v6, int pid, int port) =>
        pid > 1 && port is >= 1024 and <= 65535 &&
        Matches(v4, false, pid, port) && Matches(v6, true, pid, port);

    // Skip querying the command line of renderers and desktops with no listener.
    public static bool HasLoopback(ReadOnlySpan<byte> v4, int pid) => Matches(v4, false, pid, null);

    private static bool Matches(ReadOnlySpan<byte> table, bool v6, int pid, int? port)
    {
        int size = v6 ? 56 : 24;
        if (table.Length < 4) return false;
        uint count = BinaryPrimitives.ReadUInt32LittleEndian(table);
        if (count > (table.Length - 4) / size) return false;
        bool found = false;
        for (int i = 0; i < count; i++)
        {
            var row = table.Slice(4 + i * size, size);
            if (port.HasValue && BinaryPrimitives.ReadUInt16BigEndian(row[(v6 ? 20 : 8)..]) != port)
                continue;
            if (BinaryPrimitives.ReadUInt32LittleEndian(row[(v6 ? 48 : 0)..]) != 2) return false; // LISTEN
            bool owned = BinaryPrimitives.ReadInt32LittleEndian(row[^4..]) == pid;
            bool loopback = v6 ? row[..15].IndexOfAnyExcept((byte)0) == -1 && row[15] == 1
                               : BinaryPrimitives.ReadUInt32BigEndian(row[4..]) == 0x7f000001u;
            if (!port.HasValue)
            {
                if (owned && loopback) return true;
                continue;
            }
            if (!owned || !loopback) return false;
            found = true;
        }
        // HTTP uses IPv4 only. Reject wildcard or external IPv6 binds on this port too.
        return v6 || found;
    }
}
