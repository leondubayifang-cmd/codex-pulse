namespace Pulse.Core;

public sealed record Endpoint(int Pid, long Started, int Port);

public interface IDesktop
{
    bool IsRunning => false;
    Endpoint? Find();
    bool Owns(Endpoint endpoint);
}

public enum LinkState
{
    Disabled, WaitingForDesktop, WaitingForConnection, Connecting, NoPage, NoToolbar, NoSpace, Editing, Connected,
    Reconnecting, UnrecognizedToolbar
}

public sealed record Display(Reading Reading, LinkState State);
