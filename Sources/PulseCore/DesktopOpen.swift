/// The private launch option requires a direct confirmation and a closed
/// desktop at that instant. Never defer it or store a request across exits.
public enum DesktopOpen {
    public static func permitted(explicitRequest: Bool, running: Bool) -> Bool {
        explicitRequest && !running
    }
}
