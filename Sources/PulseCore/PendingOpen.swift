import Foundation

/// This short-lived request is never persisted. Only the user can arm it.
public struct PendingOpen {
    private var requestedAt: Date?
    public init() {}
    public var isArmed: Bool { requestedAt != nil }

    public mutating func arm(now: Date) { requestedAt = now }
    public mutating func cancel() { requestedAt = nil }

    public mutating func consumeIfReady(running: Bool, now: Date) -> Bool {
        guard let requestedAt else { return false }
        guard (0..<120).contains(now.timeIntervalSince(requestedAt)) else {
            cancel()
            return false
        }
        guard !running else { return false }
        cancel()
        return true
    }
}
