import Foundation
import PulseCore
import Testing

struct QuotaWindowTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [
        (-61.0, QuotaWindow.Freshness.clockSkew),
        (-60, .current), (0, .current), (899, .current), (900, .stale), (7200, .stale)
    ])
    func quotaFreshnessUsesReportAgeEvenWithoutReset(age: Double, expected: QuotaWindow.Freshness) {
        let quota = QuotaWindow(windowMinutes: 300, usedPercent: 30, resetsAt: nil,
                                reportedAt: now.addingTimeInterval(-age))
        #expect(quota.freshness(at: now) == expected)
        #expect(!quota.isExpired(at: now))
    }

    @Test(arguments: [-61.0, 0, 900])
    func expiredWindowOverridesAgeAndClockSkew(age: Double) {
        let quota = QuotaWindow(windowMinutes: 300, usedPercent: 30, resetsAt: now,
                                reportedAt: now.addingTimeInterval(-age))
        #expect(quota.freshness(at: now) == .expired)
        #expect(quota.isExpired(at: now))
    }
}
