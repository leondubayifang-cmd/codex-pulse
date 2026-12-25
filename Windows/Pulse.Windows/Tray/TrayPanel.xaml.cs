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
    private readonly string version = "Codex Pulse " + DashboardProtocol.Version;
    private readonly bool zh = TrayLabels.Chinese;
    internal event Action<bool>? DashboardRequested;
    internal event Action<bool>? ThemeChanged;
    internal bool Dark => dark;
    private string theme;
    private bool dark;
    private bool closing;
    private bool settings;
    private bool setupOpen;
    private Reading? current;
    private LinkState link;

    internal TrayPanel(bool enabled, bool autoStart, string theme, Action<bool> enable,
        Action<bool> startup, Action<string> saveTheme, Action retry, Action quit)
    {
        InitializeComponent();
        if (!zh) UseEnglish();
        SetSummary(null, false);
        SetUpdate(null, false);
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
        Overview.Click += (_, _) => OpenPage(false);
        OpenUpdates.Click += (_, _) => OpenPage(true);
        Back.Click += (_, _) => ShowSettings(false);
        Retry.Click += (_, _) => retry();
        Setup.Click += (_, _) => OpenSetup(retry);
        Quit.Click += (_, _) => quit();
        Theme.Click += (_, _) => ChangeTheme(dark ? "light" : "dark");
        foreach (var choice in new[] { SystemTheme, LightTheme, DarkTheme })
            choice.Click += (_, _) => ChangeTheme((string)choice.Tag);
        Deactivated += (_, _) => { if (!closing && !setupOpen && IsVisible) Hide(); };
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

    private void OpenPage(bool updates)
    {
        Hide();
        DashboardRequested?.Invoke(updates);
    }

    private void OpenSetup(Action retry)
    {
        if (setupOpen || closing || Inline.IsChecked != true || !TrayLabels.ShowSetup(link)) return;
        setupOpen = true;
        try
        {
            string title = zh ? "Codex Pulse · 连接助手" : "Codex Pulse · Connection setup";
            string question = zh
                ? "要启动一次商店版 ChatGPT / Codex 并连接输入栏吗？\n\n桌面端将为本次运行开放随机本机调试端口（127.0.0.1）。其他本机程序也可能通过它读取对话或控制桌面端。请仅在可信设备上使用。\n\n退出 Pulse 或关闭输入栏显示不会关闭端口。请完全退出 ChatGPT / Codex 来关闭端口。"
                : "Open the Store version of ChatGPT / Codex once to connect the composer?\n\nThe desktop app will open a random debugging port on 127.0.0.1. Other local programs may be able to read chats or control the app. Use only on a trusted device.\n\nQuitting Pulse or hiding the readout leaves the port open. Fully quit ChatGPT / Codex to close it.";
            bool Confirm() => MessageBox.Show(this, question, title, MessageBoxButton.YesNo,
                MessageBoxImage.Warning, MessageBoxResult.No) == MessageBoxResult.Yes &&
                !closing && Inline.IsChecked == true && TrayLabels.ShowSetup(link);
            var result = DesktopSetup.Run(StoreLauncher.Check, Confirm, StoreLauncher.Activate);
            if (result == SetupResult.Cancelled) return;
            if (result == SetupResult.Started)
            {
                Hide();
                retry();
                return;
            }
            string guidance = result switch
            {
                SetupResult.Running => zh
                    ? "桌面端仍在运行。请先保存工作，从系统托盘完全退出 ChatGPT / Codex，再点「连接助手」。\n\nPulse 不会结束任务或自动重开桌面端。只看托盘用量无需退出。"
                    : "The desktop app is running. Save your work, quit ChatGPT / Codex completely from the system tray, then select Set up again.\n\nPulse will not stop tasks or reopen the app automatically. Tray metrics work independently.",
                SetupResult.StoreUnavailable => zh
                    ? "无法确认微软商店版 ChatGPT / Codex。请检查安装来源。托盘统计仍可使用。"
                    : "Could not verify the Microsoft Store installation of ChatGPT / Codex. Check the installation source. Tray metrics still work.",
                _ => zh ? "无法确认桌面端状态或启动商店应用。请检查安装并稍后重试。"
                        : "Could not check or open the Store app. Check the installation and try again."
            };
            MessageBox.Show(this, guidance, title, MessageBoxButton.OK, MessageBoxImage.Information);
        }
        finally { setupOpen = false; }
    }

    private void UseEnglish()
    {
        Back.ToolTip = "Back to usage";
        AutomationProperties.SetName(Back, "Back to usage");
        Settings.ToolTip = "Settings";
        AutomationProperties.SetName(Settings, "Settings");
        SpeedLabel.Text = "Output speed";
        SpeedCard.ToolTip = "The tray uses local logs. The composer may also estimate speed from visible output.";
        TurnLabel.Text = "This turn";
        TurnCard.ToolTip = "Total tokens used by model calls during this turn.";
        CacheLabel.Text = "Cache hits";
        CacheCard.ToolTip = "Share of cached input tokens in this conversation.";
        TodayLabel.Text = "Today";
        MonthLabel.Text = "This month";
        History.ToolTip = "Estimated USD from public model rates. + means partial pricing. — means no estimate.";
        OverviewLabel.Text = "Dashboard";
        Retry.Content = "Retry";
        Setup.Content = "Set up";
        Setup.ToolTip = "See how to connect or confirm a one-time Store app launch.";
        Retry.ToolTip = "Recheck the existing connection without restarting the desktop app.";
        Link.ToolTip = "The composer needs a verified connection. The tray works independently.";
        Inline.Content = "Show usage in the composer";
        Inline.ToolTip = "Only use verified local connections.";
        Startup.Content = "Launch Pulse at sign-in";
        AppearanceLabel.Text = "Appearance";
        SystemTheme.Content = "System";
        LightTheme.Content = "Light";
        DarkTheme.Content = "Dark";
        Quit.Content = "Quit Pulse";
    }

    internal void SetSummary(Summary? summary, bool missing)
    {
        Period.Text = TrayLabels.Period(summary, missing, zh);
        (TodayTokens.Text, TodayCost.Text) = summary == null ? ("—", "—") : TrayLabels.History(summary.Today, summary.Net);
        (MonthTokens.Text, MonthCost.Text) = summary == null ? ("—", "—") : TrayLabels.History(summary.Month, summary.Net);
    }

    internal void SetUpdate(UpdateState? state, bool missing)
    {
        bool available = state?.Available == true;
        SettingsBadge.Visibility = UpdateBadge.Visibility = available ? Visibility.Visible : Visibility.Collapsed;
        Settings.ToolTip = available ? TrayLabels.Update(state, zh) : zh ? "设置" : "Settings";
        AutomationProperties.SetName(Settings, (string)Settings.ToolTip);
        UpdateStatus.Text = missing ? zh ? "更新不可用" : "Updates unavailable" : TrayLabels.Update(state, zh);
        CheckMode.Text = state == null ? "" : state.Auto ? zh ? "每日自动检查" : "Daily checks"
            : zh ? "仅手动检查" : "Manual checks";
        OpenUpdates.Content = available ? zh ? "查看新版本" : "View release" : zh ? "更新设置" : "Update settings";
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
            VersionLabel.Text = zh ? "设置保存失败，请检查权限" : "Could not save settings";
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

    internal void ApplyTheme()
    {
        var previousDark = dark;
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
        Theme.ToolTip = dark ? zh ? "切换到浅色" : "Switch to light" : zh ? "切换到深色" : "Switch to dark";
        if (previousDark != dark) ThemeChanged?.Invoke(dark);
        AutomationProperties.SetName(Theme, (string)Theme.ToolTip);
        (theme switch { "light" => LightTheme, "dark" => DarkTheme, _ => SystemTheme }).IsChecked = true;
    }

    private void ShowSettings(bool show)
    {
        settings = show;
        var main = show ? Visibility.Collapsed : Visibility.Visible;
        var options = show ? Visibility.Visible : Visibility.Collapsed;
        Theme.Visibility = Settings.Visibility = SpeedCard.Visibility = Usage.Visibility = main;
        History.Visibility = Details.Visibility = StatusRow.Visibility = main;
        Back.Visibility = Options.Visibility = Appearance.Visibility = Updates.Visibility = About.Visibility = options;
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
        Heading.Text = settings ? zh ? "设置" : "Settings" : string.IsNullOrWhiteSpace(title) ? "Codex Pulse"
            : title.ReplaceLineEndings(" ");
        if (settings) return;
        Link.Text = TrayLabels.Link(link, zh);
        Dot.SetResourceReference(Shape.FillProperty, link switch
        {
            LinkState.Connected => "normal", LinkState.Reconnecting => "caution", _ => "Muted"
        });
        Retry.Visibility = TrayLabels.MayRetry(link) ? Visibility.Visible : Visibility.Collapsed;
        Setup.Visibility = TrayLabels.ShowSetup(link) ? Visibility.Visible : Visibility.Collapsed;
        if (current is not { } reading)
        {
            SpeedValue.Text = zh ? "等待会话" : "Waiting for a session";
            TurnValue.Text = Cache.Text = "—";
            return;
        }

        var (speedStatus, grade) = TrayLabels.Speed(reading, zh);
        SpeedStatus.Text = speedStatus;
        (SpeedValue.Text, SpeedUnit.Text) = TrayLabels.Rate(reading, zh);
        TurnValue.Text = reading.Turn;
        TurnUnit.Text = reading.Turn == "—" ? "" : " tok";
        TurnStatus.Text = TrayLabels.Turn(reading, zh);
        Cache.Text = reading.Cache;
        CacheStatus.Text = TrayLabels.Cache(reading, zh);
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
        Width = Math.Min(372, Math.Max(1, area.Width - 2 * margin) / scale);
        Height = Math.Min(430, Math.Max(1, area.Height - 2 * margin) / scale);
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
