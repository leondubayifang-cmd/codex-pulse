using System.Globalization;
using Pulse.Core;

namespace Pulse.Windows;

internal static class TrayLabels
{
    public static (string Tokens, string Estimate) History(Totals totals, bool net)
    {
        var cost = totals.Cost(net);
        var estimate = cost is > 0 and < 0.01 ? "<$0.01" : "$" + cost.ToString("N2", CultureInfo.InvariantCulture);
        if (totals.Total == 0) estimate = "—";
        if (totals.Unpriced > 0) estimate = cost == 0 ? "—" : estimate + "+";
        return (totals.Tokens(net), estimate);
    }

    public static bool Chinese => CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "zh";

    public static string Period(Summary? summary, bool missing, bool zh)
    {
        if (missing) return zh ? "统计不可用" : "Stats unavailable";
        if (summary == null) return zh ? "正在统计…" : "Indexing…";
        var mode = summary.Net ? zh ? "不含缓存" : "Net" : zh ? "全部" : "All";
        return mode + (zh ? " · 估算 USD" : " · Est. USD") + (!summary.Partial ? "" : zh ? " · 部分" : " · Partial");
    }

    public static string Update(UpdateState? state, bool zh) => state?.Status switch
    {
        "checking" => zh ? "正在检查更新…" : "Checking…",
        "current" => zh ? "已是最新版本" : "Up to date",
        "available" => (zh ? "发现新版本 " : "Available · ") + state.Version,
        "downloading" => (zh ? "正在下载 " : "Downloading ") + state.Progress + "%",
        "installing" => zh ? "正在安装…" : "Installing…",
        "error" => zh ? "更新失败，请重试" : "Update failed. Try again.",
        "manual" => zh ? "需手动更新" : "Manual update needed",
        _ => zh ? "软件更新" : "Software update"
    };

    public static string Link(LinkState state) => Link(state, true);
    public static string Link(LinkState state, bool zh) => !zh ? state switch
    {
        LinkState.Disabled => "Composer display off",
        LinkState.WaitingForDesktop => "Waiting for Codex",
        LinkState.WaitingForConnection => "No verified connection",
        LinkState.MissingStoreIdentity => "Missing Store identity",
        LinkState.MissingPortFile => "Cannot verify local port",
        LinkState.Connecting => "Connecting to composer",
        LinkState.NoPage => "Waiting for a desktop window",
        LinkState.NoToolbar => "Waiting for the composer",
        LinkState.UnrecognizedToolbar => "Looking for a supported layout",
        LinkState.NoSpace => "Hidden to fit the composer",
        LinkState.Editing => "Hidden while editing",
        LinkState.Connected => "Composer connected",
        LinkState.Reconnecting => "Reconnecting…",
        _ => "Waiting for a connection"
    } : state switch
    {
        LinkState.Disabled => "输入栏显示已关闭",
        LinkState.WaitingForDesktop => "等待识别 Codex 桌面端",
        LinkState.WaitingForConnection => "已找到 Codex，等待可用连接",
        LinkState.MissingStoreIdentity => "桌面端缺少商店应用身份",
        LinkState.MissingPortFile => "无法确认桌面端的动态端口",
        LinkState.Connecting => "正在连接输入栏",
        LinkState.NoPage => "等待桌面端主窗口",
        LinkState.NoToolbar => "等待可用的输入栏",
        LinkState.UnrecognizedToolbar => "未识别输入栏，继续检测",
        LinkState.NoSpace => "输入栏空间不足，已暂时隐藏",
        LinkState.Editing => "已暂时隐藏，避免遮挡草稿",
        LinkState.Connected => "输入栏已连接",
        LinkState.Reconnecting => "连接中断，正在自动重连",
        _ => "等待连接"
    };

    public static bool ShowSetup(LinkState state) => state is LinkState.WaitingForDesktop
        or LinkState.WaitingForConnection or LinkState.MissingStoreIdentity or LinkState.MissingPortFile;

    public static bool MayRetry(LinkState state) => ShowSetup(state) || state is LinkState.Reconnecting
        or LinkState.NoPage or LinkState.NoToolbar or LinkState.UnrecognizedToolbar;

    public static (string Status, string Grade) Speed(Reading reading, bool zh = true) => reading.State switch
    {
        "estimated" => (zh ? "区间估算" : "Estimate", reading.Grade),
        "average" => (zh ? "本轮均速" : "Turn avg.", "neutral"),
        "live" => (reading.Grade switch
        {
            "caution" => zh ? "偏慢" : "Slow", "normal" => zh ? "正常" : "Good", "good" => zh ? "较快" : "Fast", _ => zh ? "实时" : "Live"
        }, reading.Grade),
        _ => ("", "neutral")
    };

    public static string Turn(Reading reading, bool zh = true) => reading.TurnGrade switch
    {
        "caution" => zh ? "较高" : "High", "normal" => zh ? "常规" : "Typical", "good" => zh ? "轻量" : "Light", _ => ""
    };

    public static string Cache(Reading reading, bool zh = true) => reading.CacheGrade switch
    {
        "caution" => zh ? "偏低" : "Low", "normal" => zh ? "正常" : "Good", "good" => zh ? "优秀" : "High",
        _ => reading.Cache == "—" ? "" : zh ? "预热中" : "Warmup"
    };

    public static (string Value, string Unit) Rate(Reading reading, bool zh = true) => reading.State switch
    {
        "estimated" => ("≈" + reading.Speed, " tok/s"),
        "live" or "average" => (reading.Speed, " tok/s"),
        _ => (zh ? reading.Speed : reading.Speed switch
        {
            "等待输出" => "Waiting for output", "等待会话" => "Waiting for a session", "采样中" => "Sampling…",
            _ => reading.Speed
        }, "")
    };

    // Keep the session name out of the shell tooltip, even while Pulse is open.
    public static string Hint(Reading reading, LinkState state, bool zh = true)
    {
        var (value, unit) = Rate(reading, zh);
        var prefix = reading.State == "average" ? zh ? "本轮均速 " : "Turn avg. " : "";
        var hint = $"Codex Pulse · {prefix}{value}{unit}\n{Link(state, zh)}";
        return hint.Length <= 63 ? hint : "Codex Pulse · " + Link(state, zh);
    }
}
