using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using Microsoft.Win32;
using Pulse.Core;

namespace Pulse.Windows;

internal static class Program
{
    [STAThread]
    static void Main()
    {
        using var instance = new Mutex(false, @"Local\CodexPulse-Desktop", out bool first);
        if (!first) return;
        var app = new Application { ShutdownMode = ShutdownMode.OnExplicitShutdown };
        string? root = Environment.GetEnvironmentVariable("CODEX_HOME");
        if (string.IsNullOrWhiteSpace(root) || !Path.IsPathFullyQualified(root))
            root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".codex");
        var reader = new SessionReader(root);
        bool enabled = Settings.Inline;
        using var stop = new CancellationTokenSource();
        PulseTray? tray = null;
        var observer = new PulseMonitor(() => new WindowsDesktop(),
            title => reader.Read(title, DateTimeOffset.UtcNow),
            display => app.Dispatcher.InvokeAsync(() => tray?.Update(display.Reading, display.State)),
            enabled, new DesktopActivation().Changed);
        using var icon = new PulseTray(enabled, Settings.AutoStart, Settings.Theme,
            value => { Settings.SetInline(value); observer.SetEnabled(value); },
            Settings.SetAutoStart, Settings.SetTheme, observer.Refresh, app.Shutdown);
        tray = icon;
        icon.Update(new("等待会话", "—", "—", "neutral", "waiting"),
            enabled ? LinkState.Connecting : LinkState.Disabled);

        void OnPower(object? sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Resume) observer.Wake();
        }
        void OnSession(object? sender, SessionSwitchEventArgs e)
        {
            if (e.Reason is SessionSwitchReason.SessionUnlock or SessionSwitchReason.ConsoleConnect
                or SessionSwitchReason.RemoteConnect) observer.Wake();
        }
        SystemEvents.PowerModeChanged += OnPower;
        SystemEvents.SessionSwitch += OnSession;
        var worker = Task.Run(() => observer.RunAsync(stop.Token));
        try { app.Run(); }
        finally
        {
            SystemEvents.PowerModeChanged -= OnPower;
            SystemEvents.SessionSwitch -= OnSession;
            stop.Cancel();
            // A slow system provider must not block logout. The page also expires its own label.
            Task.WhenAny(Task.WhenAll(worker, icon.StopStatistics()), Task.Delay(1500)).GetAwaiter().GetResult();
        }
    }
}
