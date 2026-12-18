using Pulse.Core;

namespace Pulse.Windows;

internal static class TrayLabels
{
    public static string Link(LinkState state) => state switch
    {
        LinkState.Disabled => "输入栏显示已关闭",
        LinkState.WaitingForDesktop => "等待识别 Codex 桌面端",
        LinkState.WaitingForConnection => "已找到 Codex，等待可用连接",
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

    public static bool MayRetry(LinkState state) => state is
        LinkState.WaitingForDesktop or LinkState.WaitingForConnection or LinkState.Reconnecting
            or LinkState.NoPage or LinkState.NoToolbar or LinkState.UnrecognizedToolbar;

    public static (string Status, string Grade) Speed(Reading reading) => reading.State switch
    {
        "estimated" => ("区间估算", reading.Grade),
        "average" => ("本轮均速", "neutral"),
        "live" => (reading.Grade switch
        {
            "caution" => "偏慢", "normal" => "正常", "good" => "较快", _ => "实时"
        }, reading.Grade),
        _ => ("", "neutral")
    };

    public static string Turn(Reading reading) => reading.TurnGrade switch
    {
        "caution" => "较高", "normal" => "常规", "good" => "轻量", _ => ""
    };

    public static string Cache(Reading reading) => reading.CacheGrade switch
    {
        "caution" => "偏低", "normal" => "正常", "good" => "优秀",
        _ => reading.Cache == "—" ? "" : "预热中"
    };

    public static (string Value, string Unit) Rate(Reading reading) => reading.State switch
    {
        "estimated" => ("≈" + reading.Speed, " tok/s"),
        "live" or "average" => (reading.Speed, " tok/s"),
        _ => (reading.Speed, "")
    };

    // Keep the session name out of the shell tooltip, even while Pulse is open.
    public static string Hint(Reading reading, LinkState state)
    {
        var (value, unit) = Rate(reading);
        var prefix = reading.State == "average" ? "本轮均速 " : "";
        var hint = $"Codex Pulse · {prefix}{value}{unit}\n{Link(state)}";
        return hint.Length <= 63 ? hint : "Codex Pulse · " + Link(state);
    }
}
