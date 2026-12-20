using System;
using System.Drawing;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Win32;
using Pulse.Core;
using LinkState = Pulse.Core.LinkState;

namespace Pulse.Windows;

/// The tray icon is the only always-present Windows UI. Nothing follows the Codex window.
public sealed class PulseTray : IDisposable
{
    private readonly Icon icon;
    private readonly NotifyIcon tray;
    private readonly TrayPanel panel;
    private readonly StatsProcess stats;
    private readonly Action quit;
    private UpdateState? update;
    private DashboardWindow? dashboard;
    private Icon? badged;
    private bool missing, disposed;

    public PulseTray(bool enabled, bool autoStart, string theme, Action<bool> enable,
        Action<bool> startup, Action<string> saveTheme, Action retry, Action quit)
    {
        this.quit = quit;
        panel = new TrayPanel(enabled, autoStart, theme, enable, startup, saveTheme, retry, quit);
        icon = ApplicationIcon();
        tray = new NotifyIcon { Icon = icon, Text = "Codex Pulse", Visible = true };
        tray.MouseClick += OnClick;
        SystemEvents.UserPreferenceChanged += PreferencesChanged;
        panel.DashboardRequested += OpenDashboard;
        panel.ThemeChanged += dark => dashboard?.ApplyTheme(dark);
        stats = new StatsProcess(message => panel.Dispatcher.InvokeAsync(() => Receive(message)).Task);
        _ = stats.Completion.ContinueWith(_ => panel.Dispatcher.InvokeAsync(Unavailable), TaskScheduler.Default);
    }

    private void PreferencesChanged(object sender, UserPreferenceChangedEventArgs args)
    {
        panel.Dispatcher.InvokeAsync(() => { if (!disposed) panel.ApplyTheme(); });
    }

    private void OpenDashboard(bool settings)
    {
        if (disposed) return;
        if (dashboard != null) { dashboard.Navigate(settings); return; }
        var window = new DashboardWindow(command => stats.Send(command), update, missing, panel.Dark, settings);
        window.Closed += (_, _) => { if (dashboard == window) dashboard = null; };
        dashboard = window;
        window.Show();
    }

    private void Receive(StatsMessage message)
    {
        if (disposed) return;
        switch (message)
        {
            case Summary summary: panel.SetSummary(summary, false); break;
            case Snapshot data: dashboard?.Post(data.Json); break;
            case StatsError error:
                if (error.Message == "index") panel.SetSummary(null, true);
                dashboard?.Post(error.ToJson());
                break;
            case UpdateState state:
                update = state;
                panel.SetUpdate(state, false);
                dashboard?.SetUpdate(state, false);
                tray.Icon = state.Available ? badged ??= WithBadge(icon) : icon;
                break;
            case QuitForUpdate:
                stats.Stop();
                quit();
                break;
        }
    }

    private void Unavailable()
    {
        if (disposed) return;
        missing = true;
        update = null;
        tray.Icon = icon;
        panel.SetSummary(null, true);
        panel.SetUpdate(null, true);
        dashboard?.SetUpdate(null, true);
    }

    private static Icon WithBadge(Icon source)
    {
        using var bitmap = new Bitmap(32, 32);
        using (var graphics = Graphics.FromImage(bitmap))
        {
            graphics.DrawIcon(source, new Rectangle(0, 0, 32, 32));
            graphics.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
            graphics.FillEllipse(Brushes.White, 17, 0, 15, 15);
            using var red = new SolidBrush(Color.FromArgb(255, 69, 58));
            graphics.FillEllipse(red, 19, 2, 11, 11);
        }
        var handle = bitmap.GetHicon();
        try { return (Icon)Icon.FromHandle(handle).Clone(); }
        finally { DestroyIcon(handle); }
    }

    [DllImport("user32.dll")]
    private static extern bool DestroyIcon(nint icon);

    internal Task StopStatistics()
    {
        stats.Stop();
        return stats.Completion;
    }

    private static Icon ApplicationIcon()
    {
        // Shell icon extraction may reject network paths or an executable moved after startup.
        try
        {
            if (Environment.ProcessPath is string path && Icon.ExtractAssociatedIcon(path) is { } icon)
                return icon;
        }
        catch (Exception error) when (error is IOException or ArgumentException or UnauthorizedAccessException) { }
        return (Icon)SystemIcons.Application.Clone();
    }

    private void OnClick(object? sender, MouseEventArgs args)
    {
        if (!disposed && args.Button is MouseButtons.Left or MouseButtons.Right)
            panel.Open(args.Button == MouseButtons.Right);
    }

    public void Update(Reading reading, LinkState state)
    {
        if (disposed) return;
        var hint = TrayLabels.Hint(reading, state, TrayLabels.Chinese);
        if (tray.Text != hint) tray.Text = hint;
        panel.Update(reading, state);
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        dashboard?.Close();
        stats.Stop();
        SystemEvents.UserPreferenceChanged -= PreferencesChanged;
        tray.MouseClick -= OnClick;
        tray.Visible = false;
        tray.Dispose();
        badged?.Dispose();
        icon.Dispose();
        panel.Dismiss();
    }
}
