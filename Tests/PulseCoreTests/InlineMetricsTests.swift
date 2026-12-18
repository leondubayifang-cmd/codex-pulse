import Foundation
import PulseCore
import Testing

struct InlineMetricsTests {
    @Test func encodesOnlyInlineReadingsAndControls() throws {
        let snapshot = MeterSnapshot(total: 9_876_543, cachePercent: 93.7, outputRate: 7.36,
                                     totalRate: 84.5, rateKind: .recent, turnTotal: 12_340,
                                     turnOutput: 245, contextPercent: 21)
        let metrics = InlineMetrics(snapshot: snapshot, totalMode: false, hasSession: true,
                                    failed: false, locked: true)
        let data = try JSONEncoder().encode(metrics)
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(payload.keys) == ["speed", "turn", "cache", "state", "totalMode", "locked", "grade", "language"])
        #expect(payload["grade"] as? String == "caution")
        #expect(payload["speed"] as? String == "7.4")
        #expect(payload["turn"] as? String == "12.3K")
        #expect(payload["cache"] as? String == "94%")
        #expect(payload["state"] as? String == "live")
        #expect(payload["totalMode"] as? Bool == false)
        #expect(payload["locked"] as? Bool == true)
    }

    @Test(arguments: [(17.99, "17.9"), (18.0, "18"), (29.99, "29.9"), (30, "30")])
    func liveNumberCannotRoundIntoAnotherBand(rate: Double, text: String) {
        let metrics = InlineMetrics(snapshot: MeterSnapshot(outputRate: rate, rateKind: .recent),
                                    totalMode: false, hasSession: true, failed: false, locked: false)
        #expect(metrics.speed == text)
    }

    @Test func stabilisedGradeOnlySentForLiveOutput() throws {
        func grade(_ kind: RateKind, totalMode: Bool) throws -> String? {
            let s = MeterSnapshot(outputRate: 31.2, totalRate: 498, rateKind: kind)
            let m = InlineMetrics(snapshot: s, totalMode: totalMode, hasSession: true,
                                  failed: false, locked: false, speedGrade: .normal)
            return (try JSONSerialization.jsonObject(with: JSONEncoder().encode(m)) as? [String: Any])?["grade"] as? String
        }
        #expect(try grade(.recent, totalMode: false) == "normal")
        #expect(try grade(.recent, totalMode: true) == "neutral")
        #expect(try grade(.lastAverage, totalMode: false) == "neutral")
        #expect(try grade(.waiting, totalMode: false) == "neutral")
    }

    @Test(arguments: [
        (0.0, "0"), (10.7, "11"), (999.95, "1K"), (101_625, "102K"), (999_950, "1M")
    ])
    func lastAverageUsesTotalRateAndCompactPrecision(rate: Double, expected: String) {
        let snapshot = MeterSnapshot(outputRate: 3.2, totalRate: rate, rateKind: .lastAverage)
        let metrics = InlineMetrics(snapshot: snapshot, totalMode: true, hasSession: true,
                                    failed: false, locked: false)
        #expect(metrics.speed == expected)
        #expect(metrics.state == "last")
        #expect(metrics.totalMode)
        #expect(!metrics.locked)
    }

    @Test(arguments: [
        (false, false, "等待会话", "waiting"),
        (false, true, "读取受限", "error"),
        (true, true, "读取受限", "error")
    ])
    func unavailableSessionHidesStaleMetrics(hasSession: Bool, failed: Bool, speed: String, state: String) {
        let snapshot = MeterSnapshot(cachePercent: 91, outputRate: 8, rateKind: .recent, turnTotal: 250)
        let metrics = InlineMetrics(snapshot: snapshot, totalMode: false, hasSession: hasSession,
                                    failed: failed, locked: false)
        #expect(metrics.speed == speed)
        #expect(metrics.state == state)
        #expect(metrics.turn == "—")
        #expect(metrics.cache == "—")
    }

    @Test func waitingForRatePreservesAvailableCounters() {
        let snapshot = MeterSnapshot(cachePercent: 0, totalRate: 120, rateKind: .waiting, turnTotal: 0)
        let metrics = InlineMetrics(snapshot: snapshot, totalMode: true, hasSession: true,
                                    failed: false, locked: false)
        #expect(metrics.speed == "采样中")
        #expect(metrics.state == "waiting")
        #expect(metrics.turn == "0")
        #expect(metrics.cache == "0%")
    }

    @Test(arguments: [nil, Double.nan, .infinity, -1])
    func missingOrInvalidRateDoesNotShowAsLive(rate: Double?) {
        let snapshot = MeterSnapshot(cachePercent: .nan, outputRate: rate, totalRate: 250, rateKind: .recent)
        let metrics = InlineMetrics(snapshot: snapshot, totalMode: false, hasSession: true,
                                    failed: false, locked: false)
        #expect(metrics.speed == "采样中")
        #expect(metrics.state == "waiting")
        #expect(metrics.turn == "—")
        #expect(metrics.cache == "—")
    }
}
