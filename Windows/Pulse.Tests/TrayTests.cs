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
        foreach (var state in states)
            Check(TrayLabels.MayRetry(state) == (state is LinkState.WaitingForDesktop or LinkState.Reconnecting
                or LinkState.WaitingForConnection or LinkState.NoPage or LinkState.NoToolbar
                or LinkState.UnrecognizedToolbar), $"retry for {state}");
        var sample = new Reading("32", "12M", "99%", "good", "live", "private", "caution", "good");
        Check(TrayLabels.Speed(sample) == ("较快","good"), "speed color");
        Check(TrayLabels.Speed(sample with { State = "last" }) == ("上次","neutral"), "last neutral");
        Check(TrayLabels.Turn(sample) == "较高" && TrayLabels.Cache(sample) == "优秀", "secondary grades");
        Check(!TrayLabels.Hint(sample,LinkState.Connected).Contains(sample.Session), "private tooltip");
        Check(TrayLabels.Hint(sample with { Speed = new string('1',90) },LinkState.WaitingForDesktop).Length <= 63,
              "bounded tooltip");
    }
}
