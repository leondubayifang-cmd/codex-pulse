using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;
using Pulse.Core;

namespace Pulse.Windows;

// This window owns a single document. Each opening gets a fresh message channel.
internal sealed class DashboardWindow : Window
{
    private readonly bool zh = TrayLabels.Chinese;
    private readonly DashboardChannel channel;
    private readonly Action<string> send;
    private UpdateState? update;
    private WebView2? view;
    private bool dark, settings, missing, fallback, closed, confirming;

    internal DashboardWindow(Action<string> send, UpdateState? update, bool missing, bool dark, bool settings)
    {
        this.send = send;
        channel = new DashboardChannel(send);
        this.update = update;
        this.settings = settings;
        this.missing = missing;
        Title = zh ? "Codex Pulse · 用量统计" : "Codex Pulse · Dashboard";
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        var area = SystemParameters.WorkArea;
        Width = Math.Min(1140, 0.94 * area.Width);
        Height = Math.Min(800, 0.92 * area.Height);
        MinWidth = Math.Min(480, Width);
        MinHeight = Math.Min(380, Height);
        FontFamily = new FontFamily("Segoe UI Variable Text, Segoe UI, Microsoft YaHei UI");
        FontSize = 14;
        ApplyTheme(dark);
        Content = new TextBlock
        {
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            Text = zh ? "正在加载统计…" : "Loading dashboard…"
        };
        Loaded += (_, _) => _ = InitializeAsync();
        Closed += (_, _) =>
        {
            closed = true;
            ReleaseView();
        };
    }

    internal void Navigate(bool toSettings)
    {
        settings = toSettings;
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
        Post(DashboardProtocol.Host(dark, zh, settings));
    }

    internal void ApplyTheme(bool isDark)
    {
        dark = isDark;
        Background = new SolidColorBrush(dark ? Color.FromRgb(25, 25, 28) : Color.FromRgb(246, 246, 248));
        Foreground = dark ? Brushes.WhiteSmoke : Brushes.Black;
        Post(DashboardProtocol.Host(dark, zh, null));
    }

    internal void SetUpdate(UpdateState? state, bool unavailable)
    {
        update = state;
        missing = unavailable;
        if (missing && channel.Ready)
        {
            Post(new StatsError("index").ToJson());
            Post(new UpdateState("manual", "", "", false, "unsupported", 0).ToJson());
        }
        else if (missing || fallback) ShowFallback();
        else if (state != null) Post(state.ToJson());
    }

    private async Task InitializeAsync()
    {
        if (missing) { ShowFallback(); return; }
        try
        {
            var dir = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            if (!Path.IsPathFullyQualified(dir)) { ShowFallback(); return; }
            var environment = await CoreWebView2Environment.CreateAsync(
                userDataFolder: Path.Combine(dir, "Codex Pulse", "WebView2"));
            if (closed || fallback) return;
            var browser = new WebView2 { AllowExternalDrop = false };
            view = browser;
            Content = browser;
            await browser.EnsureCoreWebView2Async(environment);
            if (closed || fallback) return;
            var core = browser.CoreWebView2;
            var options = core.Settings;
            options.AreDevToolsEnabled = options.AreDefaultContextMenusEnabled = options.AreHostObjectsAllowed = false;
            options.AreDefaultScriptDialogsEnabled = options.AreBrowserAcceleratorKeysEnabled = options.IsStatusBarEnabled = false;
            options.IsGeneralAutofillEnabled = options.IsPasswordAutosaveEnabled = false;
            options.IsWebMessageEnabled = true;

            // Serve only our embedded bytes. No file: access, HTTP server, or requests for subresources.
            bool initial = true;
            core.NavigationStarting += (_, e) =>
            {
                e.Cancel = !initial || e.Uri != DashboardProtocol.Page;
                initial = false;
            };
            core.FrameNavigationStarting += (_, e) => e.Cancel = true;
            core.NewWindowRequested += (_, e) => e.Handled = true;
            core.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
            core.DownloadStarting += (_, e) => e.Cancel = true;
            core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
                CoreWebView2WebResourceRequestSourceKinds.All);
            core.WebResourceRequested += (_, e) =>
            {
                e.Response = e.Request.Uri == DashboardProtocol.Page && e.Request.Method == "GET"
                    && e.ResourceContext == CoreWebView2WebResourceContext.Document
                    ? environment.CreateWebResourceResponse(typeof(DashboardWindow).Assembly.GetManifestResourceStream("Dashboard.html"),
                        200, "OK", "Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store")
                    : environment.CreateWebResourceResponse(null, 403, "Forbidden", "");
            };
            core.ProcessFailed += (_, _) => Dispatcher.InvokeAsync(ShowFallback);
            core.WebMessageReceived += (_, e) =>
            {
                if (closed || fallback || core.Source != DashboardProtocol.Page) return;
                switch (channel.Receive(e.Source, e.WebMessageAsJson))
                {
                    case "ready":
                        Post(DashboardProtocol.Host(dark, zh, settings));
                        if (update != null) Post(update.ToJson());
                        break;
                    // Avoid a nested message loop within WebView2 callbacks.
                    case "manual": Dispatcher.InvokeAsync(() => { if (channel.Ready) Manual(); }); break;
                    case "install": Dispatcher.InvokeAsync(() => { if (channel.Ready) Install(); }); break;
                }
            };
            core.Navigate(DashboardProtocol.Page);
            await Task.Delay(TimeSpan.FromSeconds(15));
            if (!channel.Ready && !fallback) ShowFallback();
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            // Missing runtime, blocked profile, or initialization failure: retain the native update path.
            ShowFallback();
        }
    }

    internal void Post(string json)
    {
        if (closed || !channel.Ready || view == null) return;
        try
        {
            var core = view.CoreWebView2;
            if (core?.Source == DashboardProtocol.Page) core.PostWebMessageAsJson(json);
        }
        catch (Exception e) when (e is InvalidOperationException or COMException or ArgumentException)
        {
            Dispatcher.InvokeAsync(ShowFallback);
        }
    }

    private void ReleaseView()
    {
        channel.Close();
        view?.Dispose();
        view = null;
    }

    private void ShowFallback()
    {
        if (closed) return;
        fallback = true;
        ReleaseView();
        var column = new StackPanel { MaxWidth = 540, Margin = new Thickness(28) };
        void Label(string text, int size = 14) => column.Children.Add(new TextBlock
        {
            Text = text, TextWrapping = TextWrapping.Wrap, FontSize = size, Margin = new Thickness(0, 0, 0, 14)
        });
        void AddButton(string text, Action click)
        {
            var button = new Button { Content = text, Padding = new Thickness(12, 7, 12, 7),
                HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 4, 0, 6) };
            button.Click += (_, _) => click();
            column.Children.Add(button);
        }
        Label("Codex Pulse " + DashboardProtocol.Version, 22);
        Label(missing
            ? zh ? "统计助手不可用。请确认 PulseStats.exe 与 CodexPulse.exe 在同一目录，然后重启 Pulse。"
                : "Statistics are unavailable. Keep PulseStats.exe beside CodexPulse.exe and restart Pulse."
            : zh ? "无法加载统计窗口。请检查 Microsoft Edge WebView2 运行时。托盘用量和软件更新仍可用。"
                : "The dashboard could not load. Check the Microsoft Edge WebView2 Runtime. Tray totals and updates remain available.");
        if (!missing)
        {
            Label(TrayLabels.Update(update, zh), 18);
            if (!string.IsNullOrWhiteSpace(update?.Notes)) Label(update.Notes);
            if (update?.Status is not ("checking" or "downloading" or "installing"))
            {
                if (update is { } state)
                    AddButton(state.Auto ? zh ? "关闭每日检查" : "Disable daily checks" : zh ? "开启每日检查" : "Enable daily checks",
                        () => send(state.Auto ? """{"type":"auto","enabled":false}""" : """{"type":"auto","enabled":true}"""));
                if (update?.Available == true) AddButton(zh ? "下载并安装…" : "Download and install…", Install);
                AddButton(zh ? "检查更新" : "Check for updates", () => send("""{"type":"check"}"""));
            }
        }
        AddButton(zh ? "在 GitHub 查看发布页" : "View release on GitHub", Manual);
        Content = new ScrollViewer { Content = column, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
    }

    private void Install()
    {
        if (closed || missing || confirming || update is not { Available: true } candidate) return;
        confirming = true;
        try
        {
            var text = zh ? $"下载并安装 Codex Pulse {candidate.Version}？\n更新完成后将仅重启 Pulse。"
                : $"Download and install Codex Pulse {candidate.Version}?\nOnly Pulse will restart.";
            var result = MessageBox.Show(this, text, "Codex Pulse", MessageBoxButton.YesNo,
                MessageBoxImage.Question, MessageBoxResult.No);
            if (!closed && !missing && update == candidate && candidate.Install(result == MessageBoxResult.Yes) is { } request)
                send(request);
        }
        finally { confirming = false; }
    }

    private void Manual()
    {
        if (closed) return;
        try { Process.Start(new ProcessStartInfo(DashboardProtocol.Releases) { UseShellExecute = true })?.Dispose(); }
        catch (Exception e) when (e is Win32Exception or InvalidOperationException)
        {
            MessageBox.Show(this, DashboardProtocol.Releases, "Codex Pulse");
        }
    }
}
