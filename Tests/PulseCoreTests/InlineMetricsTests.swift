import Foundation
import PulseCore
import Testing

struct InlineMetricsTests {
    @Test func sparseReportsDoNotLeaveAnOldRateOnScreen() {
        var meter = UsageMeter()
        let start = Date(timeIntervalSince1970: 1_735_689_600)
        func event(_ time: Int, _ payload: String) {
            let timestamp = start.addingTimeInterval(Double(time)).formatted(.iso8601)
            meter.ingest(Data(#"{"timestamp":"\#(timestamp)","type":"event_msg","payload":\#(payload)}"#.utf8))
        }
        func display(_ time: Int) -> InlineMetrics {
            InlineMetrics(snapshot: meter.snapshot(at: start.addingTimeInterval(Double(time))),
                          totalMode: false, hasSession: true, failed: false, locked: false)
        }
        event(0, #"{"type":"task_started"}"#)
        #expect(display(1).state == "thinking")
        #expect(display(1).speed == "等待输出")
        event(10, #"{"type":"token_count","info":{"total_token_usage":{"output_tokens":239,"total_tokens":500},"last_token_usage":{"output_tokens":239,"total_tokens":500}}}"#)
        #expect(display(10).state == "estimated")
        #expect(display(10).speed == "23.9")
        #expect(display(10).grade == .normal)
        #expect(display(23).state == "thinking")
        #expect(display(23).turn == "500")
        event(24, #"{"type":"task_complete"}"#)
        #expect(display(25).state == "average")
        #expect(display(25).grade == .neutral)
        event(30, #"{"type":"task_started"}"#)
        event(31, #"{"type":"turn_aborted"}"#)
        #expect(display(31).speed == "—")
    }

    @Test func streamNeedsOneMatchingActiveWindowAndOutputMode() throws {
        let start = Date(timeIntervalSince1970: 1_735_689_600.125)
        let thresholds = SpeedThresholds(samples: Array(repeating: 50, count: 15))
        func payload(_ source: SessionSelectionSource, locked: Bool = false, total: Bool = false,
                     failed: Bool = false, active: Bool = true) throws -> [String: Any] {
            let snapshot = MeterSnapshot(activeTurnStart: active ? start : nil)
            let metrics = InlineMetrics(snapshot: snapshot, totalMode: total, hasSession: true,
                                        failed: failed, locked: locked, language: .english,
                                        source: source, thresholds: thresholds)
            return try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(metrics)) as? [String: Any])
        }
        let active = try payload(.window)
        #expect(active["turnKey"] as? Int64 == 1_735_689_600_125)
        #expect(active["low"] as? Double == 21)
        #expect(active["high"] as? Double == 36)
        #expect(active["speed"] as? String == "Waiting for output")
        for other in try [payload(.recent), payload(.none), payload(.locked), payload(.window, locked: true),
                          payload(.window, total: true), payload(.window, failed: true), payload(.window, active: false)] {
            #expect(other["turnKey"] == nil)
            #expect(other["low"] == nil)
            #expect(other["high"] == nil)
        }
    }

    @Test func singleIntervalUsesCurrentPaletteWithoutChangingMeasuredGrade() {
        let sample = MeterSnapshot(outputRate: 19.99, rateKind: .estimated)
        let metrics = InlineMetrics(snapshot: sample, totalMode: false, hasSession: true, failed: false,
                                    locked: false, speedGrade: .normal,
                                    thresholds: SpeedThresholds(samples: Array(repeating: 50, count: 15)))
        #expect(metrics.state == "estimated")
        #expect(metrics.grade == .caution)
        #expect(metrics.speed == "19.9")
    }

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
        #expect(try grade(.turnAverage, totalMode: false) == "neutral")
        #expect(try grade(.waiting, totalMode: false) == "neutral")
    }

    @Test(arguments: [
        (0.0, "0"), (10.7, "11"), (999.95, "1K"), (101_625, "102K"), (999_950, "1M")
    ])
    func turnAverageUsesTotalRateAndCompactPrecision(rate: Double, expected: String) {
        let snapshot = MeterSnapshot(outputRate: 3.2, totalRate: rate, rateKind: .turnAverage)
        let metrics = InlineMetrics(snapshot: snapshot, totalMode: true, hasSession: true,
                                    failed: false, locked: false)
        #expect(metrics.speed == expected)
        #expect(metrics.state == "average")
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
