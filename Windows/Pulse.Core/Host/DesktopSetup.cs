namespace Pulse.Core;

public enum SetupResult { Ready, Running, StoreUnavailable, Failed, Cancelled, Started }

// Invoked only by the tray button. No saved consent or deferred launches.
public static class DesktopSetup
{
    public static SetupResult Run(Func<SetupResult> check, Func<bool> confirm, Func<string, string, bool> activate)
    {
        var state = check();
        if (state != SetupResult.Ready) return state;
        if (!confirm()) return SetupResult.Cancelled;
        state = check(); // The desktop or installed package can change while the prompt is open.
        if (state != SetupResult.Ready) return state;
        return activate(DesktopPolicy.PackageFamily + "!App",
                        "--remote-debugging-address=127.0.0.1 --remote-debugging-port=0")
            ? SetupResult.Started : SetupResult.Failed;
    }
}
