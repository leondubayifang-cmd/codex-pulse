using Pulse.Tests;
using Pulse.Core;

if (args is ["--stats-fixture"])
{
    StatsProcessTests.Fixture();
    return;
}

if (args is ["--composer-fixture"])
{
    // Emit the actual assembly's narrow display operations for a synthetic browser fixture.
    Console.WriteLine(System.Text.Json.JsonSerializer.Serialize(new {
        probe = ComposerDisplay.Probe, remove = ComposerDisplay.Remove,
        paint = ComposerDisplay.Paint(new("23.4", "31.9K", "93%", "normal", "live")),
        thinking = ComposerDisplay.Paint(new("等待输出", "31.9K", "93%", "neutral", "thinking", TurnKey: 1700000000000)),
        average = ComposerDisplay.Paint(new("20", "31.9K", "93%", "neutral", "average"))
    }));
    return;
}

using (var plist = typeof(HostTests).Assembly.GetManifestResourceStream("Mac.plist")!)
{
    var mac = System.Xml.Linq.XDocument.Load(plist).Descendants("key")
        .Single(x => x.Value == "CFBundleShortVersionString").ElementsAfterSelf().First().Value;
    var win = typeof(PulseLink).Assembly.GetName().Version?.ToString(3);
    if (mac != win) throw new Exception("Windows and macOS versions no longer match");
    Console.WriteLine($"PASS · Windows and Mac version {win}");
}
DashboardTests.Run();
Console.WriteLine("PASS · summary pricing, trusted dashboard commands and confirmed updates");
await StatsProcessTests.Run();
Console.WriteLine("PASS · helper startup, UTF-8 pipes, ordering, EOF and missing executable");
HostTests.Run();
Console.WriteLine("PASS · Store identity, manual setup, port discovery and loopback ownership");
UsageTests.Run();
Console.WriteLine("PASS · local journal readings and session selection");
await LinkTests.Run();
Console.WriteLine("PASS · verified page selection, window handoff, recovery and cleanup");
await MonitorTests.Run();
Console.WriteLine("PASS · background updates, suspend/resume, toggling and exit");
TrayTests.Run();
Console.WriteLine("PASS · tray status, retry controls and privacy");
