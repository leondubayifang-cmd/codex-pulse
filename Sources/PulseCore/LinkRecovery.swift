import Foundation

/// A retry can only rediscover a running session. Launch policy stays in PendingOpen.
/// Callers use monotonic uptime, not calendar time.
public struct LinkRecovery {
    private var lastProbe: (pid: Int32, at: TimeInterval)?
    private var nextAttempt = 0.0
    public private(set) var failures = 0

    public init() {}

    public mutating func reset() { self = Self() }

    public mutating func shouldProbe(pid: Int32?, enabled: Bool, at now: TimeInterval) -> Bool {
        guard enabled, let pid, pid > 1 else { lastProbe = nil; return false }
        if let lastProbe, lastProbe.pid == pid, now - lastProbe.at < 10 { return false }
        lastProbe = (pid, now)
        return true
    }

    public func ready(at now: TimeInterval) -> Bool { now >= nextAttempt }

    public mutating func record(_ issue: ComposerIssue?, at now: TimeInterval) {
        guard issue == .unavailable else {
            failures = 0
            nextAttempt = 0
            return
        }
        failures = min(3, failures + 1)
        nextAttempt = now + TimeInterval(1 << (failures - 1))
    }
}
