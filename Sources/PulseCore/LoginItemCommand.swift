import ServiceManagement

/// One-shot, opt-in setup for an installed menu bar app. Normal launches never
/// register a login item. Leave approval and disabled items to System Settings.
public enum LoginItemCommand: String {
    case status = "--login-status"
    case enable = "--enable-login-item"

    public static func label(_ state: SMAppService.Status) -> String {
        switch state {
        case .enabled: "enabled"
        case .requiresApproval: "approval-required"
        case .notRegistered: "not-registered"
        case .notFound: "not-found"
        @unknown default: "unknown"
        }
    }

    public func run(status: () -> SMAppService.Status, register: () throws -> Void) rethrows -> String {
        let current = status()
        guard self == .enable, current == .notRegistered || current == .notFound else {
            return Self.label(current)
        }
        try register()
        return Self.label(status())
    }
}
