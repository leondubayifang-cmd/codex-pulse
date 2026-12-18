import Foundation
import Testing
import PulseCore

struct RecoveryTests {
    @Test func retriesSoonWhileTheDesktopListenerIsStartingThenSlowsDown() {
        var retry = LinkRecovery()
        let probes = (0...18).filter { retry.shouldProbe(pid: 42, enabled: true, at: Double($0)) }
        #expect(probes == [0, 1, 3, 7, 11, 15])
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
        let sameHost = retry.shouldProbe(pid: 20, enabled: true, at: 3.5)
        #expect(!sameHost)
        let newHost = retry.shouldProbe(pid: 21, enabled: true, at: 4)
        #expect(newHost)
        let duplicate = retry.shouldProbe(pid: 21, enabled: true, at: 4.5)
        #expect(!duplicate)
        retry.reset()
        let afterWake = retry.shouldProbe(pid: 21, enabled: true, at: 5)
        #expect(afterWake)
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

    @Test func expiredPrivateSessionRediscoveryNeverNeedsARelaunch() {
        var retry = LinkRecovery()
        let action = retry.record(.sessionEnded, at: 1)
        #expect(action == .rediscover)
        let immediate = retry.shouldProbe(pid: 23, enabled: true, at: 1.1)
        let delayed = retry.shouldProbe(pid: 23, enabled: true, at: 2)
        #expect(!immediate && delayed)
        retry.didAttach()
        let network = retry.record(.unavailable, at: 2, local: true)
        #expect(network == .rediscover)
        #expect(!retry.ready(at: 3))
        #expect(retry.ready(at: 4))
        retry.didAttach()
        retry.record(nil, at: 4)
        #expect(retry.failures == 0)
        let privatePipe = retry.record(.unavailable, at: 5, local: false)
        #expect(privatePipe == .reopenPage)
    }

    @Test func toolbarWarningIsTemporaryAndNeverStopsDiscovery() {
        var retry = LinkRecovery()
        for second in 0..<7 { retry.record(.noToolbar, at: Double(second)) }
        #expect(!retry.toolbarMissing)
        retry.record(.noToolbar, at: 7)
        #expect(retry.toolbarMissing && retry.ready(at: 7))
        retry.record(.editing, at: 8)
        #expect(!retry.toolbarMissing)
        #expect(retry.failures == 0)
    }

    @Test func activationAndWakeAllowImmediateChecksWithoutCyclingAHealthyConnection() {
        var retry = LinkRecovery()
        _ = retry.shouldProbe(pid: 2, enabled: true, at: 0)
        let slow = retry.shouldProbe(pid: 2, enabled: true, at: 0.1)
        #expect(!slow)
        retry.expedite()
        let fast = retry.shouldProbe(pid: 2, enabled: true, at: 0.2)
        #expect(fast)
        let disabled = retry.shouldProbe(pid: 2, enabled: false, at: 2)
        #expect(!disabled)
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
