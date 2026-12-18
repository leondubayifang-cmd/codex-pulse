using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shapes;
using Microsoft.Win32;
using Pulse.Core;
using Forms = System.Windows.Forms;

namespace Pulse.Windows;

internal partial class TrayPanel : Window
{
    private readonly Action<string> saveTheme;
    private readonly string version = "Codex Pulse " + typeof(TrayPanel).Assembly.GetName().Version?.ToString(3);
    private string theme;
    private bool dark;
    private bool closing;
    private bool settings;
    private Reading? current;
    private LinkState link;

    internal TrayPanel(bool enabled, bool autoStart, string theme, Action<bool> enable,
        Action<bool> startup, Action<string> saveTheme, Action retry, Action quit)
    {
        InitializeComponent();
        this.theme = theme;
        this.saveTheme = saveTheme;
        link = enabled ? LinkState.WaitingForDesktop : LinkState.Disabled;
        Inline.IsChecked = enabled;
        Startup.IsChecked = autoStart;
        Inline.Click += (_, _) =>
        {
            if (Save(Inline, enable))
                link = Inline.IsChecked == true ? LinkState.WaitingForDesktop : LinkState.Disabled;
        };
        Startup.Click += (_, _) => Save(Startup, startup);
        Settings.Click += (_, _) => ShowSettings(true);
        Back.Click += (_, _) => ShowSettings(false);
        Retry.Click += (_, _) => retry();
        Quit.Click += (_, _) => quit();
        Theme.Click += (_, _) => ChangeTheme(dark ? "light" : "dark");
        foreach (var choice in new[] { SystemTheme, LightTheme, DarkTheme })
            choice.Click += (_, _) => ChangeTheme((string)choice.Tag);
        Deactivated += (_, _) => { if (!closing && IsVisible) Hide(); };
        PreviewKeyDown += (_, args) =>
        {
            if (args.Key != Key.Escape) return;
            args.Handled = true;
            Hide();
        };
        Closing += (_, args) =>
        {
            if (closing) return;
            args.Cancel = true;
            Hide();
        };
    }

    private bool Save(CheckBox option, Action<bool> save)
    {
        var value = option.IsChecked == true;
        if (TrySave(() => save(value))) return true;
        option.IsChecked = !value;
        return false;
    }

    private bool TrySave(Action save)
    {
        try
        {
            save();
            VersionLabel.Text = version;
            return true;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or
            InvalidOperationException or SecurityException or Win32Exception)
        {
            VersionLabel.Text = "设置保存失败，请检查权限";
            ShowSettings(true);
            return false;
        }
    }

    private void ChangeTheme(string value)
    {
        if (theme != value && TrySave(() => saveTheme(value))) theme = value;
        ApplyTheme();
    }

    private static bool IsSystemDark()
    {
        try
        {
            return Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "AppsUseLightTheme", null) is 0;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException)
        {
            return false;
        }
    }

    private void ApplyTheme()
    {
        dark = theme == "dark" || (theme == "system" && IsSystemDark());
        var highContrast = SystemParameters.HighContrast;
        Brush Color(string light, string night, Brush accessible) => highContrast ? accessible :
            (Brush)new BrushConverter().ConvertFromString(dark ? night : light)!;
        var text = SystemColors.WindowTextBrush;
        Resources["Surface"] = Color("#F0F0F5", "#18181B", SystemColors.WindowBrush);
        Resources["CardFill"] = Color("#FFFFFF", "#2A2A2E", SystemColors.WindowBrush);
        Resources["Stroke"] = Color("#D8D8DD", "#414146", text);
        Resources["Hover"] = Color("#12000000", "#15FFFFFF", SystemColors.WindowBrush);
        Resources["Ink"] = Color("#1A1A1E", "#F5F5F7", text);
        Resources["Muted"] = Color("#5F6069", "#B3B3BC", text);
        // Match the shared composer's three grades. Every value also has a text label.
        Resources["caution"] = Color("#A04B00", "#FFB65C", text);
        Resources["normal"] = Color("#08704D", "#65D9AD", text);
        Resources["good"] = Color("#075CBB", "#81BBFF", text);
        Theme.Content = dark ? "\uE706" : "\uE708";
        Theme.ToolTip = dark ? "切换到浅色" : "切换到深色";
        AutomationProperties.SetName(Theme, (string)Theme.ToolTip);
        (theme switch { "light" => LightTheme, "dark" => DarkTheme, _ => SystemTheme }).IsChecked = true;
    }

    private void ShowSettings(bool show)
    {
        settings = show;
        var main = show ? Visibility.Collapsed : Visibility.Visible;
        var options = show ? Visibility.Visible : Visibility.Collapsed;
        Theme.Visibility = Settings.Visibility = SpeedCard.Visibility = Usage.Visibility = StatusRow.Visibility = main;
        Back.Visibility = Options.Visibility = Appearance.Visibility = About.Visibility = options;
        RenderReadings();
        if (IsVisible) (show ? Back : Settings).Focus();
    }

    internal void Update(Reading reading, LinkState state)
    {
        if (current == reading && state == link) return;
        current = reading;
        link = state;
        if (IsVisible && !settings) RenderReadings();
    }

    private void RenderReadings()
    {
        var title = current?.Session;
        Heading.Text = settings ? "显示设置" : string.IsNullOrWhiteSpace(title) ? "Codex Pulse"
            : title.ReplaceLineEndings(" ");
        if (settings) return;
        Link.Text = TrayLabels.Link(link);
        Dot.SetResourceReference(Shape.FillProperty, link switch
        {
            LinkState.Connected => "normal", LinkState.Reconnecting => "caution", _ => "Muted"
        });
        Retry.Visibility = TrayLabels.MayRetry(link) ? Visibility.Visible : Visibility.Collapsed;
        if (current is not { } reading)
        {
            SpeedValue.Text = "等待会话";
            TurnValue.Text = Cache.Text = "—";
            return;
        }

        var (speedStatus, grade) = TrayLabels.Speed(reading);
        SpeedStatus.Text = speedStatus;
        SpeedValue.Text = reading.Speed;
        SpeedUnit.Text = reading.State is "live" or "last" ? " tok/s" : "";
        TurnValue.Text = reading.Turn;
        TurnUnit.Text = reading.Turn == "—" ? "" : " tok";
        TurnStatus.Text = TrayLabels.Turn(reading);
        Cache.Text = reading.Cache;
        CacheStatus.Text = TrayLabels.Cache(reading);
        Tint(Speed, SpeedStatus, grade);
        Tint(Turn, TurnStatus, reading.TurnGrade);
        Tint(Cache, CacheStatus, reading.CacheGrade);
    }

    private static void Tint(TextBlock value, TextBlock status, string grade)
    {
        var graded = grade is "caution" or "normal" or "good";
        value.SetResourceReference(TextBlock.ForegroundProperty, graded ? grade : "Ink");
        status.SetResourceReference(TextBlock.ForegroundProperty, graded ? grade : "Muted");
    }

    internal void Open(bool showSettings)
    {
        if (IsVisible) { Hide(); return; }
        VersionLabel.Text = version;
        ApplyTheme();
        ShowSettings(showSettings);
        PlaceAtTray();
        Show();
        Activate();
        (showSettings ? Back : Settings).Focus();
    }

    // Work area and cursor are physical coordinates. First put the hidden HWND on
    // the correct display so the size uses its DPI, not the primary monitor's.
    private void PlaceAtTray()
    {
        var cursor = Forms.Cursor.Position;
        var area = Forms.Screen.FromPoint(cursor).WorkingArea;
        var handle = new WindowInteropHelper(this).EnsureHandle();
        const uint noActivateOrReorder = 0x0010 | 0x0004;
        const uint keepSize = 0x0001;
        SetWindowPos(handle, 0, area.Left, area.Top, 0, 0, noActivateOrReorder | keepSize);
        var scale = Math.Max(1, GetDpiForWindow(handle) / 96d);
        var margin = (int)Math.Round(8 * scale);
        Width = Math.Min(360, Math.Max(1, area.Width - 2 * margin) / scale);
        Height = Math.Min(288, Math.Max(1, area.Height - 2 * margin) / scale);
        int w = (int)Math.Ceiling(Width * scale), h = (int)Math.Ceiling(Height * scale);
        var x = Math.Clamp(cursor.X - w / 2, area.Left + margin, Math.Max(area.Left + margin, area.Right - w - margin));
        var y = cursor.Y > area.Top + area.Height / 2 ? cursor.Y - h - margin : cursor.Y + margin;
        y = Math.Clamp(y, area.Top + margin, Math.Max(area.Top + margin, area.Bottom - h - margin));
        SetWindowPos(handle, 0, x, y, w, h, noActivateOrReorder);
    }

    [DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(nint handle);

    [DllImport("user32.dll")]
    private static extern bool SetWindowPos(nint handle, nint after, int x, int y, int w, int h, uint flags);

    internal void Dismiss()
    {
        closing = true;
        Close();
    }
}
