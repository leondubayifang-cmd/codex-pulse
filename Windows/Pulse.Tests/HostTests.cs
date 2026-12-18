using System.Buffers.Binary;
using System.Net;
using Pulse.Core;

namespace Pulse.Tests;

public static class HostTests
{
    public static void Run()
    {
        const string family = "OpenAI.Codex_2p2nqsd0c76g0";
        const string root = @"C:\Program Files\WindowsApps\OpenAI.Codex_1.2.3.4_x64__2p2nqsd0c76g0";
        const string executable = root + @"\app\ChatGPT.exe";
        Check(DesktopPolicy.IsStoreDesktop(family, 3, root, executable), "Store ChatGPT");
        Check(DesktopPolicy.IsStoreDesktop(family, 3, root, root + @"\app\Codex.exe"), "Store Codex");
        Check(!DesktopPolicy.IsStoreDesktop(family, 5, root, executable), "developer package");
        Check(!DesktopPolicy.IsStoreDesktop("OpenAI.Codex_other", 3, root, executable), "publisher");
        Check(!DesktopPolicy.IsStoreDesktop(family, 3, root, root + @"\tools\ChatGPT.exe"), "unrelated process");
        Check(!DesktopPolicy.IsStoreDesktop(family, 3, root, @"C:\Downloads\app\ChatGPT.exe"), "copied executable");

        const string port = "--remote-debugging-port=9876";
        const string local = @"C:\Users\Example\AppData\Local";
        const string roaming = @"C:\Users\Example\AppData\Roaming";
        const string mirror = local + @"\Packages\" + family + @"\LocalCache\";
        Check(DesktopPolicy.Mirror(roaming + @"\Codex", roaming, local) == mirror + @"Roaming\Codex", "MSIX roaming");
        Check(DesktopPolicy.Mirror(local + @"\ChatGPT\User Data", roaming, local) ==
              mirror + @"Local\ChatGPT\User Data", "MSIX local");
        foreach (string path in new[] { local + @"Other\Codex", local + @"\..\Codex", @"\\server\profile", mirror + "Local" })
            Check(DesktopPolicy.Mirror(path, roaming, local) == null, "no ambiguous or recursive mirrors");
        const string address = "--remote-debugging-address=127.0.0.1";
        Check(DesktopPolicy.ParseArgs([executable, port, address, "--", port])?.Port == 9876, "declared port");
        Check(DesktopPolicy.ParseArgs([executable, "--remote-debugging-port=0", @"--user-data-dir=C:\Data"]) ==
              new DesktopLaunch(0, @"C:\Data"), "ephemeral declaration");
        foreach (string[] invalid in new string[][]
        {
            [executable], [executable, "--", port], [executable, port, port],
            [executable, port, "-remote-debugging-port=9000"], [executable, port, "/TYPE=renderer"],
            [executable, port, "--type=utility"], [executable, port, "--remote-debugging-pipe"],
            [executable, port, "--remote-debugging-port 1234"], [executable, port, "--remote-debugging-address "],
            [executable, port, "--remote-debugging-address=0.0.0.0"], [executable, port, address, address],
            [executable, "--remote-debugging-port=09876"], [executable, "--remote-debugging-port=65536"],
            [executable, "--remote-debugging-port=80"], [executable, "--remote-debugging-port=９８７６"],
            [executable, "--remote-debugging-port=9876\n"], [executable, "--remote-debugging-port", "9876"],
            [executable, "--remote-debugging-port=0", "--user-data-dir=a", "--user-data-dir=b"]
        }) Check(DesktopPolicy.ParseArgs(invalid) == null, "ambiguous launch arguments");

        Check(DesktopPolicy.ActivePort("9876\n/"u8) == 9876, "dynamic port");
        Check(DesktopPolicy.ActivePort("65535\r\n"u8) == 65535, "Windows port line");
        Check(DesktopPolicy.ActivePort("12345"u8) == null, "truncated port line");
        Check(DesktopPolicy.ActivePort("0\n"u8) == null, "zero active port");
        Check(DesktopPolicy.ActivePort("123456\n"u8) == null, "overlong active port");
        Check(DesktopPolicy.ActivePort(" +3234\n"u8) == null, "malformed active port");

        var v4 = Table(false, ("127.0.0.1", 9876, 123));
        var v6 = Table(true, ("::1", 9876, 123));
        var none = Table(true);
        Check(ListenerPolicy.HasLoopback(v4, 123), "eligible process");
        Check(!ListenerPolicy.HasLoopback(v4, 456), "unrelated process");
        var connected = (byte[])v4.Clone();
        connected[4] = 5;
        Check(!ListenerPolicy.HasLoopback(connected, 123), "non-listening socket");
        Check(!ListenerPolicy.Owns(connected, none, 123, 9876), "non-listening port");
        Check(ListenerPolicy.Owns(v4, v6, 123, 9876), "loopback listeners");
        Check(ListenerPolicy.Owns(v4, none, 123, 9876), "IPv4 loopback alone");
        Check(!ListenerPolicy.Owns(none, v6, 123, 9876), "IPv6 only");
        Check(!ListenerPolicy.Owns(v4, v6, 124, 9876), "other listener owner");
        Check(!ListenerPolicy.Owns(v4, v6, 123, 9877), "no port guessing");
        Check(!ListenerPolicy.Owns(v4[..^1], none, 123, 9876), "truncated IPv4 table");
        Check(!ListenerPolicy.Owns(v4, v6[..^1], 123, 9876), "truncated IPv6 table");
        Check(!ListenerPolicy.Owns(v4, Table(true, ("::", 9876, 123)), 123, 9876), "wildcard IPv6");
        Check(!ListenerPolicy.Owns(Table(false, ("0.0.0.0", 9876, 123)), none, 123, 9876), "wildcard IPv4");
        var mixed = Table(false, ("127.0.0.1", 9876, 123), ("10.0.0.1", 9876, 123));
        Check(!ListenerPolicy.Owns(mixed, none, 123, 9876), "also reachable over LAN");
        var shared = Table(false, ("127.0.0.1", 9876, 123), ("127.0.0.1", 9876, 456));
        Check(!ListenerPolicy.Owns(shared, none, 123, 9876), "ambiguous owner");
        Check(!ListenerPolicy.Owns(v4, [255, 255, 255, 255], 123, 9876), "invalid count");
    }

    private static byte[] Table(bool v6, params (string Host, int Port, int Pid)[] listeners)
    {
        var size = v6 ? 56 : 24;
        var bytes = new byte[4 + size * listeners.Length];
        BinaryPrimitives.WriteInt32LittleEndian(bytes, listeners.Length);
        for (var i = 0; i < listeners.Length; i++)
        {
            var entry = bytes.AsSpan(4 + i * size, size);
            BinaryPrimitives.WriteInt32LittleEndian(entry[(v6 ? 48 : 0)..], 2);
            var (host, port, pid) = listeners[i];
            IPAddress.Parse(host).GetAddressBytes().CopyTo(entry[(v6 ? 0 : 4)..]);
            BinaryPrimitives.WriteUInt16BigEndian(entry[(v6 ? 20 : 8)..], (ushort)port);
            BinaryPrimitives.WriteInt32LittleEndian(entry[^4..], pid);
        }
        return bytes;
    }

    private static void Check(bool condition, string name)
    {
        if (!condition) throw new InvalidOperationException("Desktop endpoint policy failed: " + name);
    }
}
