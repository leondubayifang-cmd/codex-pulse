import Foundation
import Testing
import PulseCore

struct RecoveryTests {
    @Test func retriesSoonWhileTheDesktopListenerIsStartingThenSlowsDown() {
        var retry = LinkRecovery()
        let probes = (0...18).filter { retry.shouldProbe(pid: 42, enabled: true, at: Double($0)) }
        #expect(probes == [0, 2, 6, 16])
        let newLaunch = retry.shouldProbe(pid: 43, enabled: true, at: 17)
        #expect(newLaunch)
    }

    @Test func neverCreatesALaunchOrRetriesAnUnmanagedDesktopEveryTick() {
        var retry = LinkRecovery()
        let absent = retry.shouldProbe(pid: nil, enabled: true, at: 1)
        #expect(!absent)
        let disabled = retry.shouldProbe(pid: 20, enabled: false, at: 2)
        #expect(!disabled)
        let first = retry.shouldProbe(pid: 20, enabled: true, at: 3)
        #expect(first)
        let sameHost = retry.shouldProbe(pid: 20, enabled: true, at: 4)
        #expect(!sameHost)
        let newHost = retry.shouldProbe(pid: 21, enabled: true, at: 4)
        #expect(newHost)
        let duplicate = retry.shouldProbe(pid: 21, enabled: true, at: 5)
        #expect(!duplicate)
        retry.reset()
        let afterWake = retry.shouldProbe(pid: 21, enabled: true, at: 5)
        #expect(afterWake)
        let manual = PendingOpen()
        #expect(!manual.isArmed)
    }

    @Test func temporaryFailuresBackOffAndWakeImmediatelyRetries() {
        var retry = LinkRecovery()
        retry.record(.unavailable, at: 1)
        #expect(retry.failures == 1)
        #expect(retry.ready(at: 2))
        retry.record(.unavailable, at: 2)
        #expect(!retry.ready(at: 3))
        #expect(retry.ready(at: 4))
        retry.record(.unavailable, at: 4)
        #expect(!retry.ready(at: 7))
        #expect(retry.ready(at: 8))
        retry.record(.unavailable, at: 8)
        #expect(retry.ready(at: 12))
        retry.reset()
        #expect(retry.ready(at: 9))
        #expect(retry.failures == 0)
    }

    @Test func waitingForComposerOrHidingADraftIsNotATransportFailure() {
        for issue: ComposerIssue? in [nil, .editing, .noSpace, .noPage, .noToolbar, .disabled] {
            var retry = LinkRecovery()
            retry.record(.unavailable, at: 0)
            retry.record(issue, at: 1)
            #expect(retry.failures == 0)
            #expect(retry.ready(at: 1))
        }
    }
}
