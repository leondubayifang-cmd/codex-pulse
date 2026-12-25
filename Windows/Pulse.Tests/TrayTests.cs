using Pulse.Core;
using Pulse.Windows;

namespace Pulse.Tests;

static class TrayTests
{
    static void Check(bool ok, string reason)
    {
        if (!ok) throw new Exception(reason);
    }

    public static void Run()
    {
        var states = Enum.GetValues<LinkState>();
        Check(states.Any(s => TrayLabels.Link(s).Contains("未识别") && TrayLabels.MayRetry(s)),
              "persistent layout misses remain retryable");
        Check(states.Select(TrayLabels.Link).Distinct().Count() == states.Length, "distinct statuses");
        Check(states.Select(s => TrayLabels.Link(s, false)).Distinct().Count() == states.Length, "distinct English statuses");
        foreach (var state in states)
        {
            Check(TrayLabels.MayRetry(state) == (state is LinkState.WaitingForDesktop or LinkState.Reconnecting
                or LinkState.WaitingForConnection or LinkState.NoPage or LinkState.NoToolbar
                or LinkState.UnrecognizedToolbar or LinkState.MissingStoreIdentity or LinkState.MissingPortFile), $"retry for {state}");
            Check(TrayLabels.ShowSetup(state) == (state is LinkState.WaitingForDesktop or LinkState.WaitingForConnection
                or LinkState.MissingStoreIdentity or LinkState.MissingPortFile), $"setup for {state}");
        }
        var sample = new Reading("32", "12M", "99%", "good", "live", "private", "caution", "good");
        Check(TrayLabels.Speed(sample) == ("较快","good"), "speed color");
        var estimate = sample with { State = "estimated" };
        var average = sample with { State = "average" };
        var waiting = sample with { State = "thinking", Speed = "等待输出" };
        Check(TrayLabels.Speed(estimate) == ("区间估算", "good") &&
            TrayLabels.Hint(estimate, LinkState.Connected).Contains("≈32 tok/s"), "clearly identify log-based estimates");
        Check(TrayLabels.Speed(average) == ("本轮均速", "neutral") &&
            TrayLabels.Hint(average, LinkState.Connected).Contains("本轮均速 32 tok/s"), "neutral full-turn average");
        Check(TrayLabels.Speed(waiting).Grade == "neutral" && !TrayLabels.Hint(waiting, LinkState.Connected).Contains("tok/s"),
            "waiting without a dummy rate or unit");
        Check(TrayLabels.Turn(sample) == "较高" && TrayLabels.Cache(sample) == "优秀", "secondary grades");
        Check(!TrayLabels.Hint(sample,LinkState.Connected).Contains(sample.Session), "private tooltip");
        Check(TrayLabels.Hint(sample with { Speed = new string('1',90) },LinkState.WaitingForDesktop).Length <= 63,
              "bounded tooltip");
    }
}
