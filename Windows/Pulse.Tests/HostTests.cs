using System.Buffers.Binary;
using System.Net;
using Pulse.Core;
using Pulse.Windows;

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
        Check(DesktopPolicy.LooksLikeDesktop(executable), "desktop without identity needs guidance");
        Check(!DesktopPolicy.LooksLikeDesktop(root + @"\app\resources\codex.exe"), "skip bundled CLI");
        Check(!DesktopPolicy.LooksLikeDesktop(@"C:\Tools\codex.exe"), "skip standalone CLI");
        CheckSetup();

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
        if (OperatingSystem.IsWindows()) CheckPortFiles();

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

    private static void CheckSetup()
    {
        int launches = 0, prompts = 0;
        bool Launch(string id, string flags)
        {
            launches++;
            Check(id == "OpenAI.Codex_2p2nqsd0c76g0!App", "fixed Store entry");
            Check(flags == "--remote-debugging-address=127.0.0.1 --remote-debugging-port=0", "ephemeral loopback only");
            Check(DesktopPolicy.ParseArgs(["app", .. flags.Split(' ')]) == new DesktopLaunch(0, null),
                "setup and discovery agree");
            return true;
        }
        bool Confirm() { prompts++; return true; }
        SetupResult Ready() => SetupResult.Ready;
        foreach (var blocked in new[] { SetupResult.Running, SetupResult.StoreUnavailable, SetupResult.Failed })
            Check(DesktopSetup.Run(() => blocked, Confirm, Launch) == blocked, "do not launch if unavailable");
        Check(prompts == 0, "do not prompt when blocked");
        Check(DesktopSetup.Run(Ready, () => false, Launch) == SetupResult.Cancelled, "respect cancellation");
        foreach (var changed in new[] { SetupResult.Running, SetupResult.StoreUnavailable, SetupResult.Failed })
        {
            int checks = 0;
            Check(DesktopSetup.Run(() => ++checks == 1 ? Ready() : changed, Confirm, Launch)
                == changed, "recheck desktop and package after prompt");
        }
        Check(launches == 0, "no background or cancelled launch");
        Check(DesktopSetup.Run(Ready, Confirm, Launch) == SetupResult.Started && launches == 1, "one manual launch");
        Check(DesktopSetup.Run(Ready, Confirm, (_, _) => false) == SetupResult.Failed, "do not fall back to raw EXE");
    }

    private static void CheckPortFiles()
    {
        var temp = Directory.CreateTempSubdirectory("pulse-port-");
        try
        {
            string roaming = Path.Combine(temp.FullName, "Roaming");
            string local = Path.Combine(temp.FullName, "Local");
            string nested = Path.Combine(roaming, "Codex", "web", "Codex");
            string mirror = DesktopPolicy.Mirror(nested, roaming, local)!;
            string Write(string folder, int port)
            {
                Directory.CreateDirectory(folder);
                string path = Path.Combine(folder, "DevToolsActivePort");
                File.WriteAllText(path, $"{port}\n/devtools/browser/synthetic");
                return path;
            }
            long start = DateTime.UtcNow.AddMinutes(-1).ToFileTimeUtc();
            int? Find(string? profile = null) => ActivePortFile.Find(profile, start, roaming, local);
            Write(Path.Combine(roaming, "Codex", "unrelated"), 65000);
            Check(Find() == null, "do not search arbitrary subfolders");
            string file = Write(nested, 4678);
            Check(Find() == 4678, "integrated desktop nested profile");
            Check(Find(Path.Combine(roaming, "Other")) == null, "explicit profile excludes defaults");
            File.SetLastWriteTimeUtc(file, DateTime.UtcNow.AddHours(-1));
            Check(Find() == null, "ignore stale nested port");
            Write(mirror, 5432);
            Check(Find() == 5432, "MSIX nested profile");
            Write(Path.Combine(roaming, "Codex"), 5432);
            Check(Find() == 5432, "matching ports agree");
            Write(nested, 8765);
            Check(Find() == null, "conflicting fresh port files");
        }
        finally { temp.Delete(recursive: true); }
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
