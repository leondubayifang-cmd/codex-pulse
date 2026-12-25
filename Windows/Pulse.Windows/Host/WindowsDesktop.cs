using Microsoft.CSharp.RuntimeBinder;
using Microsoft.Win32.SafeHandles;
using Pulse.Core;
using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Security.Principal;
using System.Text;

namespace Pulse.Windows;

/// A hint for the waiting worker only. No hooks, window titles or input.
/// A matching foreground PID never authorizes a connection.
internal sealed class DesktopActivation
{
    private nint previous;

    internal bool Changed()
    {
        var window = Native.GetForegroundWindow();
        if (window == previous) return false;
        previous = window;
        if (window == 0 || Native.GetWindowThreadProcessId(window, out var pid) == 0) return false;
        return WindowsDesktop.MatchesProcess(pid);
    }
}

/// Passive discovery only. No host launches, process changes or network probes.
/// Called on the connection worker, never from the UI thread.
public sealed class WindowsDesktop : IDesktop
{
    private static readonly string[] Names = ["ChatGPT", "Codex"];
    private volatile Endpoint? verified;
    public LinkState WaitingState { get; private set; } = LinkState.WaitingForDesktop;

    internal static bool MatchesProcess(int pid)
    {
        try
        {
            foreach (string name in Names)
            {
                var processes = Process.GetProcessesByName(name);
                try { if (Array.Exists(processes, p => p.Id == pid)) return true; }
                finally { foreach (var process in processes) process.Dispose(); }
            }
        }
        catch (Exception ex) when (Unavailable(ex)) { }
        return false;
    }

    public Endpoint? Find()
    {
        WaitingState = LinkState.WaitingForDesktop;
        try
        {
            byte[] listeners = Native.Listeners(ipv6: false);
            Endpoint? candidate = null;
            foreach (string name in Names)
            {
                foreach (var process in Process.GetProcessesByName(name))
                {
                    using (process)
                    {
                        bool listening = ListenerPolicy.HasLoopback(listeners, process.Id);
                        if (!listening && WaitingState is LinkState.WaitingForConnection or LinkState.MissingPortFile) continue;
                        var next = Inspect(process.Id, listening);
                        if (next == null) continue;
                        if (candidate != null) return verified = null; // ambiguous main processes
                        candidate = next;
                    }
                }
            }
            return verified = candidate;
        }
        catch (Exception ex) when (Unavailable(ex)) { return verified = null; }
    }

    private Endpoint? Inspect(int pid, bool listening)
    {
        try
        {
            using var process = Native.OpenForQuery(pid);
            if (process.IsInvalid || !Native.GetProcessTimes(process, out long started, out _, out _, out _) ||
                started <= 0 || !SameUserSession(process, pid) || !Native.Alive(process) ||
                !StoreDesktop(process) || !Native.Alive(process))
                return null;

            if (WaitingState != LinkState.MissingPortFile) WaitingState = LinkState.WaitingForConnection;
            if (!listening) return null;
            var launch = DesktopPolicy.ParseArgs(Native.LaunchArgs(pid));
            if (launch == null || !Native.Alive(process)) return null;
            int? port = launch.Port == 0 ? ActivePortFile.Find(launch.Profile, started) : launch.Port;
            if (!port.HasValue)
            {
                WaitingState = LinkState.MissingPortFile;
                return null;
            }
            if (!OwnsListener(pid, port.Value) || !Native.Alive(process)) return null;
            return new Endpoint(pid, started, port.Value);
        }
        catch (Exception ex) when (Unavailable(ex)) { return null; }
    }

    // Fast path before each HTTP/WS operation. A reused PID or a transferred
    // listener invalidates the cached Store/argv verification immediately.
    public bool Owns(Endpoint endpoint)
    {
        if (verified != endpoint) return false;
        try
        {
            using var process = Native.OpenForQuery(endpoint.Pid);
            return !process.IsInvalid && Native.GetProcessTimes(process, out long started, out _, out _, out _) &&
                   endpoint.Started == started && OwnsListener(endpoint.Pid, endpoint.Port) &&
                   Native.Alive(process) && verified == endpoint;
        }
        catch (Exception ex) when (Unavailable(ex)) { return false; }
    }

    private static bool OwnsListener(int pid, int port) =>
        ListenerPolicy.Owns(Native.Listeners(ipv6: false), Native.Listeners(ipv6: true), pid, port);

    private static bool SameUserSession(SafeProcessHandle process, int pid)
    {
        if (!Native.ProcessIdToSessionId(pid, out int session) ||
            !Native.ProcessIdToSessionId(Environment.ProcessId, out int ownSession) || session != ownSession ||
            !Native.OpenProcessToken(process, 8 /* TOKEN_QUERY */, out var token)) return false;
        using (token)
        using (var user = WindowsIdentity.GetCurrent(TokenAccessLevels.Query))
        using (var owner = new WindowsIdentity(token.DangerousGetHandle()))
            return owner.User != null && owner.User == user.User;
    }

    private bool StoreDesktop(SafeProcessHandle process)
    {
        int familySize = 256, fullSize = 256, pathSize = 32768, imageSize = 32768;
        var family = new StringBuilder(familySize);
        var full = new StringBuilder(fullSize);
        var path = new StringBuilder(pathSize);
        var image = new StringBuilder(imageSize);
        const int NoPackage = 15700;
        int result = Native.GetPackageFamilyName(process, ref familySize, family);
        if (result != 0)
        {
            if (result == NoPackage && WaitingState == LinkState.WaitingForDesktop &&
                Native.QueryFullProcessImageNameW(process, 0, image, ref imageSize) &&
                DesktopPolicy.LooksLikeDesktop(image.ToString()))
                WaitingState = LinkState.MissingStoreIdentity;
            return false;
        }
        if (Native.GetPackageFullName(process, ref fullSize, full) != 0 ||
            Native.GetStagedPackageOrigin(full.ToString(), out int origin) != 0 ||
            Native.GetPackagePathByFullName(full.ToString(), ref pathSize, path) != 0 ||
            !Native.QueryFullProcessImageNameW(process, 0, image, ref imageSize)) return false;
        return DesktopPolicy.IsStoreDesktop(family.ToString(), origin, path.ToString(), image.ToString());
    }

    // Desktop shutdown, WMI being unavailable, or a restricted process are normal.
    // Never log process command lines, profile paths, or exception contents.
    private static bool Unavailable(Exception ex) => ex is Win32Exception or InvalidOperationException or
        ExternalException or UnauthorizedAccessException or ArgumentException or IOException or
        RuntimeBinderException or NotSupportedException or SecurityException or EntryPointNotFoundException;
}
