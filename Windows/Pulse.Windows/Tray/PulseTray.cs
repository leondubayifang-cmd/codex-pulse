using System;
using System.Drawing;
using System.IO;
using System.Windows.Forms;
using Pulse.Core;
using LinkState = Pulse.Core.LinkState;

namespace Pulse.Windows;

/// The tray icon is the only always-present Windows UI. Nothing follows the Codex window.
public sealed class PulseTray : IDisposable
{
    private readonly Icon icon;
    private readonly NotifyIcon tray;
    private readonly TrayPanel panel;
    private bool disposed;

    public PulseTray(bool enabled, bool autoStart, string theme, Action<bool> enable,
        Action<bool> startup, Action<string> saveTheme, Action retry, Action quit)
    {
        panel = new TrayPanel(enabled, autoStart, theme, enable, startup, saveTheme, retry, quit);
        icon = ApplicationIcon();
        tray = new NotifyIcon { Icon = icon, Text = "Codex Pulse", Visible = true };
        tray.MouseClick += OnClick;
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
        var hint = TrayLabels.Hint(reading, state);
        if (tray.Text != hint) tray.Text = hint;
        panel.Update(reading, state);
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        tray.MouseClick -= OnClick;
        tray.Visible = false;
        tray.Dispose();
        icon.Dispose();
        panel.Dismiss();
    }
}
