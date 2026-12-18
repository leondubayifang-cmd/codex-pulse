import Foundation

/// All recovery actions are passive. Even an expired private session goes back
/// to discovery. It cannot arm a launch or ask the desktop to quit.
public struct LinkRecovery {
    public enum Action: Equatable, Sendable {
        case keep, reopenPage, rediscover
    }

    private var lastProbe: (pid: Int32, next: TimeInterval, interval: TimeInterval)?
    private var nextAttempt = 0.0
    private var toolbarMisses = 0
    public private(set) var failures = 0
    public var toolbarMissing: Bool { toolbarMisses >= 8 }

    public init() {}

    public mutating func reset() { self = Self() }

    public mutating func expedite() {
        nextAttempt = 0
        lastProbe = nil
    }

    // Do not clear the failure count until a real page exchange succeeds.
    public mutating func didAttach() {
        expedite()
        toolbarMisses = 0
    }

    public mutating func shouldProbe(pid: Int32?, enabled: Bool, at now: TimeInterval) -> Bool {
        guard enabled, let pid, pid > 1 else { reset(); return false }
        if let last = lastProbe, last.pid != pid { reset() }
        guard ready(at: now), now >= (lastProbe?.next ?? 0) else { return false }
        let delay = min(4, (lastProbe?.interval ?? 0.5) * 2)
        lastProbe = (pid, now + delay, delay)
        return true
    }

    public func ready(at now: TimeInterval) -> Bool { now >= nextAttempt }

    @discardableResult
    public mutating func record(_ issue: ComposerIssue?, at now: TimeInterval, local: Bool = false) -> Action {
        toolbarMisses = issue == .noToolbar ? min(8, toolbarMisses + 1) : 0
        guard issue == .unavailable || issue == .sessionEnded else {
            failures = 0
            nextAttempt = 0
            return .keep
        }
        failures = min(3, failures + 1)
        nextAttempt = now + TimeInterval(1 << (failures - 1))
        lastProbe = nil
        // A private pipe belongs to the process that opened it. Keep that
        // handle on transient errors. A loopback endpoint can change entirely.
        return local || issue == .sessionEnded ? .rediscover : .reopenPage
    }
}
