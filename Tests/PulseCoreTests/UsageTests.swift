import Foundation
import Testing
@testable import PulseCore

private let epoch = Date(timeIntervalSince1970: 1_735_689_600)
private func at(_ seconds: Int) -> Date { epoch.addingTimeInterval(Double(seconds)) }

private func event(_ seconds: Int, _ type: String, fields: [String: Any] = [:]) -> Data {
    let payload = fields.merging(["type": type]) { first, _ in first }
    return try! JSONSerialization.data(withJSONObject: [
        "type": "event_msg",
        "timestamp": at(seconds).formatted(.iso8601),
        "payload": payload
    ])
}

private func usage(_ seconds: Int, _ output: Int, _ total: Int, _ cached: Int = 0, first: Bool = false) -> Data {
    let counters = ["output_tokens": output, "total_tokens": total,
                    "cached_input_tokens": cached, "input_tokens": total - output]
    var info = ["total_token_usage": counters]
    if first { info["last_token_usage"] = counters }
    return event(seconds, "token_count", fields: ["info": info])
}

@Test func freshMeterHasNoFabricatedZeros() {
    let meter = UsageMeter()
    let snapshot = meter.snapshot(at: at(1))
    #expect(snapshot.rateKind == .waiting)
    #expect(snapshot.total == nil && snapshot.outputRate == nil && snapshot.cachePercent == nil)
}

@Test func duplicateCountsNeitherInflateUsageNorShortenInterval() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(5, 100, 500, 200, first: true))
    meter.ingest(usage(8, 100, 500, 200, first: true))
    meter.ingest(usage(10, 150, 1000, 425))
    let result = meter.snapshot(at: at(10))
    #expect(result.total == 1000)
    #expect(result.cachePercent == 50)
    #expect(result.rateKind == .recent)
    // Two adjacent five-second samples, reported as a time-weighted average.
    #expect(result.outputRate == 15)
    #expect(result.totalRate == 100)
    #expect(meter.snapshot(at: at(18)).rateKind == .recent)
    #expect(meter.snapshot(at: at(19)).rateKind == .estimated)
    #expect(meter.snapshot(at: at(19)).outputRate == 10)
    #expect(meter.snapshot(at: at(22)).outputRate == 10)
    #expect(meter.snapshot(at: at(23)).rateKind == .waiting)
    #expect(meter.snapshot(at: at(23)).outputRate == nil)
}

@Test func sparseCallsExpireInsteadOfPresentingAnOldInterval() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(30, 120, 600, 20, first: true))
    #expect(meter.snapshot(at: at(29)).outputRate == nil)
    #expect(meter.snapshot(at: at(30)).rateKind == .estimated)
    #expect(meter.snapshot(at: at(30)).outputRate == 4)
    #expect(meter.snapshot(at: at(42)).totalRate == 20)
    #expect(meter.snapshot(at: at(43)).totalRate == nil)
    meter.ingest(usage(61, 182, 910))
    #expect(meter.snapshot(at: at(61)).rateKind == .waiting)
    #expect(meter.snapshot(at: at(61)).outputRate == nil)
    meter.ingest(usage(65, 202, 950))
    #expect(meter.snapshot(at: at(65)).rateKind == .estimated)
    #expect(meter.snapshot(at: at(65)).outputRate == 5)
}

@Test func streamEligibilityFollowsOnlyTheCurrentOpenTurn() {
    var meter = UsageMeter()
    meter.ingest(usage(0, 50, 100))
    meter.ingest(usage(1, 75, 150))
    #expect(meter.snapshot(at: at(1)).activeTurnStart == nil)
    #expect(meter.snapshot(at: at(1)).rateKind == .waiting)
    meter.ingest(event(2, "turn_started", fields: ["turn_id": "b"]))
    meter.ingest(event(3, "task_complete", fields: ["turn_id": "a"]))
    meter.ingest(event(4, "token_count", fields: [
        "turn_id": "a",
        "info": ["total_token_usage": ["output_tokens": 120, "total_tokens": 250]]
    ]))
    #expect(meter.snapshot(at: at(4)).turnTotal == nil)
    let active = meter.snapshot(at: at(40))
    #expect(active.activeTurnStart == at(2))
    #expect(!active.turnEnded)
    meter.ingest(event(41, "turn_aborted", fields: ["turn_id": "b"]))
    let ended = meter.snapshot(at: at(41))
    #expect(ended.turnEnded)
    #expect(ended.activeTurnStart == nil)
    #expect(ended.rateKind == .waiting)
    meter.ingest(event(42, "task_started", fields: ["turn_id": "c"]))
    let restarted = meter.snapshot(at: at(42))
    #expect(!restarted.turnEnded)
    #expect(restarted.activeTurnStart == at(42))
}

@Test func sameTimestampReplayCannotGenerateAnAverage() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(0, 10_000, 1_000_000, first: true))
    meter.ingest(event(0, "task_complete"))
    #expect(meter.snapshot(at: at(1)).rateKind == .waiting)
}

@Test func inputOnlyReportDoesNotReviveThePreviousOutputSpeed() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(3, 120, 600, first: true))
    meter.ingest(usage(5, 120, 900))
    let snapshot = meter.snapshot(at: at(5))
    #expect(snapshot.rateKind == .waiting)
    #expect(snapshot.outputRate == nil)
    #expect(snapshot.turnTotal == 900)
    #expect(snapshot.history.last?.totalRate == 150)
}

@Test func turnAverageUsesCompleteTimingAndSurvivesDuplicateAndLateEvents() {
    var meter = UsageMeter()
    meter.ingest(usage(0, 300, 800))
    meter.ingest(event(1, "task_started"))
    meter.ingest(usage(3, 390, 1000))
    meter.ingest(usage(6, 400, 1100))
    meter.ingest(event(11, "turn_completed"))
    #expect(meter.snapshot(at: at(11)).outputRate == 10)
    meter.ingest(event(13, "task_complete"))
    meter.ingest(usage(15, 450, 1250))
    meter.ingest(usage(17, 5, 30))
    let snapshot = meter.snapshot(at: at(90))
    #expect(snapshot.rateKind == .turnAverage)
    #expect(snapshot.outputRate == 10)
    #expect(snapshot.totalRate == 30)
    #expect(snapshot.turnTotal == 300)
    #expect(snapshot.total == 30)
    #expect(snapshot.lastRateAt == at(6))
    meter.ingest(event(91, "turn_started"))
    meter.ingest(usage(93, 25, 60))
    #expect(meter.snapshot(at: at(93)).turnTotal == 30)
}

@Test func missingOrResetBaselineCannotProduceATurnAverage() {
    for provenFirst in [false, true] {
        var meter = UsageMeter()
        meter.ingest(event(0, "task_started"))
        meter.ingest(usage(5, 1000, 40_000, first: provenFirst))
        if provenFirst { meter.ingest(usage(6, 5, 50)) }
        meter.ingest(usage(10, 1020, 41_000))
        #expect(meter.snapshot(at: at(10)).outputRate != nil)
        meter.ingest(event(12, "task_complete"))
        let snapshot = meter.snapshot(at: at(12))
        #expect(snapshot.rateKind == .waiting)
        #expect(snapshot.outputRate == nil)
        #expect(snapshot.totalRate == nil)
    }
}

@Test func newTurnExcludesTimeBetweenPromptsAndKeepsTotals() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(5, 50, 300, 0, first: true))
    meter.ingest(event(6, "task_complete"))
    #expect(meter.snapshot(at: at(6)).rateKind == .turnAverage)
    meter.ingest(event(1000, "task_started"))
    #expect(meter.snapshot(at: at(1000)).total == 300)
    #expect(meter.snapshot(at: at(1000)).outputRate == nil)
    meter.ingest(usage(1001, 50, 300, 0))
    meter.ingest(usage(1005, 200, 600, 0))
    #expect(meter.snapshot(at: at(1005)).outputRate == 30)
    meter.ingest(event(1006, "turn_aborted"))
    #expect(meter.snapshot(at: at(1006)).rateKind == .turnAverage)
    #expect(meter.snapshot(at: at(1006)).outputRate == 25)
}

@Test func inheritedOrTruncatedHistoryUsesFirstSampleAsBaseline() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(5, 1_000, 100_000, 10_000))
    #expect(meter.snapshot(at: at(5)).outputRate == nil)
    meter.ingest(usage(10, 1_050, 110_000, 10_000))
    #expect(meter.snapshot(at: at(10)).outputRate == 10)
    meter.ingest(usage(12, 20, 100))
    #expect(meter.snapshot(at: at(12)).total == 100)
    #expect(meter.snapshot(at: at(12)).outputRate == nil)
}

@Test func malformedEventPreservesLastTrustworthyMeasurement() {
    var meter = UsageMeter()
    meter.ingest(usage(4, 0, 0))
    #expect(meter.snapshot(at: at(4)).cachePercent == nil)
    meter.ingest(Data("{".utf8))
    meter.ingest(event(8, "token_count", fields: ["info": NSNull()]))
    #expect(meter.snapshot(at: at(8)).total == 0)
}

@Test func turnMetricsSubtractThePreviousTurnAndIgnoreRepeatedReports() {
    var meter = UsageMeter()
    meter.ingest(usage(1, 100, 1000, 550))
    meter.ingest(event(2, "task_started", fields: ["turn_id": "this-turn"]))
    #expect(meter.snapshot(at: at(2)).turnTotal == nil)
    meter.ingest(usage(3, 100, 1000, 550))
    meter.ingest(usage(4, 120, 1100, 600))
    meter.ingest(usage(5, 120, 1100, 600))
    meter.ingest(event(5, "task_started", fields: ["turn_id": "this-turn"]))
    meter.ingest(usage(6, 150, 1300, 650))
    let measured = meter.snapshot(at: at(6))
    #expect(measured.turnTotal == 300)
    #expect(measured.turnInput == 250)
    #expect(measured.turnOutput == 50)
    #expect(measured.turnUncachedInput == 150)
    meter.ingest(event(7, "task_complete"))
    #expect(meter.snapshot(at: at(7)).turnTotal == 300)
    meter.ingest(event(8, "task_started", fields: ["turn_id": "next-turn"]))
    #expect(meter.snapshot(at: at(8)).turnTotal == nil)
    #expect(meter.snapshot(at: at(8)).total == 1300)
}

@Test func missingBoundariesInheritedHistoryAndResetsLeaveTurnUsageUnknown() {
    var meter = UsageMeter()
    meter.ingest(usage(1, 200, 1000, 400, first: true))
    #expect(meter.snapshot(at: at(1)).turnTotal == nil)
    meter.ingest(event(2, "task_started"))
    meter.ingest(usage(4, 250, 1100, 410))
    #expect(meter.snapshot(at: at(4)).turnTotal == 100)
    meter.ingest(usage(5, 4, 12, 2, first: true))
    meter.ingest(usage(6, 250, 1200, 430))
    #expect(meter.snapshot(at: at(6)).turnTotal == nil)
    #expect(meter.snapshot(at: at(6)).turnUncachedInput == nil)

    var inherited = UsageMeter()
    inherited.ingest(event(0, "task_started"))
    inherited.ingest(usage(3, 500, 40_000, 1800))
    inherited.ingest(usage(7, 600, 41_000, 1900))
    #expect(inherited.snapshot(at: at(7)).turnTotal == nil)
}

@Test func freshTurnUsesProvenZeroBaselineAndKeepsMissingCacheUnknown() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    let counters = ["total_tokens": 200, "output_tokens": 40, "input_tokens": 160]
    meter.ingest(event(4, "token_count", fields: ["info": ["total_token_usage": counters,
                                                           "last_token_usage": counters]]))
    let measured = meter.snapshot(at: at(4))
    #expect(measured.turnTotal == 200)
    #expect(measured.turnInput == 160)
    #expect(measured.turnOutput == 40)
    #expect(measured.turnUncachedInput == nil)
}

@Test func firstTokenUsesRecordedLatencyOfMatchingCompletionOnly() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started", fields: ["turn_id": "one"]))
    meter.ingest(event(3, "turn_completed", fields: ["turn_id": "one", "time_to_first_token_ms": 1000]))
    #expect(meter.snapshot(at: at(3)).firstTokenSeconds == nil)
    meter.ingest(event(4, "task_complete", fields: ["turn_id": "one", "time_to_first_token_ms": 1350]))
    #expect(meter.snapshot(at: at(4)).firstTokenSeconds == 1.35)
    meter.ingest(event(5, "task_started", fields: ["turn_id": "two"]))
    meter.ingest(event(6, "task_complete", fields: ["turn_id": "one", "time_to_first_token_ms": 2000]))
    meter.ingest(usage(8, 40, 600))
    #expect(meter.snapshot(at: at(8)).firstTokenSeconds == nil)
    meter.ingest(event(9, "task_complete", fields: ["turn_id": "two", "duration_ms": 8000]))
    #expect(meter.snapshot(at: at(9)).firstTokenSeconds == nil)
}

@Test func contextMatchesDesktopAndDoesNotUseCumulativeTotals() {
    var meter = UsageMeter()
    let cumulative = ["total_tokens": 95_000, "output_tokens": 4000, "input_tokens": 91_000]
    func context(_ t: Int, last: Int?, window: Int?) -> Data {
        var info: [String: Any] = ["total_token_usage": cumulative]
        if let last { info["last_token_usage"] = ["total_tokens": last] }
        if let window { info["model_context_window"] = window }
        return event(t, "token_count", fields: ["info": info])
    }
    meter.ingest(context(1, last: 200, window: 1000))
    #expect(meter.snapshot(at: at(1)).contextPercent == 20)
    meter.ingest(context(2, last: 1500, window: 1000))
    #expect(meter.snapshot(at: at(2)).contextPercent == 100)
    meter.ingest(context(3, last: nil, window: 1000))
    #expect(meter.snapshot(at: at(3)).contextPercent == nil)
    meter.ingest(context(4, last: 200, window: nil))
    #expect(meter.snapshot(at: at(4)).contextPercent == nil)
    meter.ingest(context(5, last: 200, window: 0))
    #expect(meter.snapshot(at: at(5)).contextPercent == nil)
}

@Test func cacheCounterResetKeepsOtherReliableTurnMetrics() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(5, 50, 200, 100, first: true))
    meter.ingest(usage(10, 75, 300, 0))
    meter.ingest(usage(15, 90, 400, 160))
    let metrics = meter.snapshot(at: at(15))
    #expect(metrics.turnTotal == 400)
    #expect(metrics.turnInput == 310)
    #expect(metrics.turnUncachedInput == nil)
    #expect(metrics.outputRate != nil)
}

@Test func historyHasOnlyMeasuredIntervalsAndSkipsLongGaps() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(5, 20, 500, 0, first: true))
    meter.ingest(usage(8, 20, 500))
    meter.ingest(usage(10, 60, 1500))
    meter.ingest(usage(60, 110, 2000))
    let gap = meter.snapshot(at: at(60))
    #expect(gap.history == [
        RateSample(start: at(0), end: at(5), outputRate: 4, totalRate: 100),
        RateSample(start: at(5), end: at(10), outputRate: 8, totalRate: 200)
    ])
    #expect(gap.lastRateAt == at(60) && gap.outputRate == nil)
    meter.ingest(usage(65, 135, 2100))
    #expect(meter.snapshot(at: at(65)).history.last == RateSample(start: at(60), end: at(65), outputRate: 5, totalRate: 20))
    #expect(meter.snapshot(at: at(200)).history.isEmpty)
    #expect(meter.snapshot(at: at(200)).lastRateAt == at(65))
}

@Test func historyPreservesSeparateTurnsAndDoesNotJoinResets() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    meter.ingest(usage(10, 100, 500, 0, first: true))
    meter.ingest(event(11, "task_complete"))
    meter.ingest(event(25, "task_started"))
    #expect(meter.snapshot(at: at(25)).lastRateAt == nil)
    meter.ingest(usage(30, 110, 700))
    meter.ingest(usage(35, 1, 10))
    meter.ingest(usage(40, 11, 110))
    let intervals = meter.snapshot(at: at(40)).history
    #expect(intervals.map(\.start) == [at(0), at(25), at(35)])
    #expect(intervals.map(\.end) == [at(10), at(30), at(40)])
}

@Test func recentHistoryHasBoundedSizeAndRollsOverByTimestamp() {
    var meter = UsageMeter()
    meter.ingest(event(0, "task_started"))
    for t in 1...400 { meter.ingest(usage(t, t, 2*t, 0, first: t == 1)) }
    let history = meter.snapshot(at: at(400)).history
    #expect(history.count == 120)
    #expect(history.first?.start == at(280))
    #expect(history.last?.end == at(400))
}

@Test func turnStateTellsWaitingMissingAndFinishedApart() {
    var meter = UsageMeter()
    #expect(meter.snapshot(at: at(0)).turnState == .waiting)
    meter.ingest(usage(1, 20, 100, 0))
    #expect(meter.snapshot(at: at(1)).turnState == .missingBaseline)
    meter.ingest(event(2, "task_started"))
    meter.ingest(usage(3, 20, 100, 0))
    #expect(meter.snapshot(at: at(3)).turnState == .waiting)
    meter.ingest(event(4, "turn_aborted"))
    #expect(meter.snapshot(at: at(4)).turnState == .finishedWithoutUsage)
    meter.ingest(event(5, "task_started"))
    meter.ingest(usage(6, 40, 200))
    #expect(meter.snapshot(at: at(6)).turnState == .available)
    meter.ingest(usage(7, 5, 50))
    #expect(meter.snapshot(at: at(7)).turnState == .missingBaseline)
    meter.ingest(event(8, "task_complete"))
    #expect(meter.snapshot(at: at(8)).turnState == .missingBaseline)

    var inherited = UsageMeter()
    inherited.ingest(event(0, "task_started"))
    inherited.ingest(usage(2, 1000, 80_000))
    #expect(inherited.snapshot(at: at(2)).turnState == .missingBaseline)

    var tail = UsageMeter()
    tail.ingest(event(3, "task_complete"))
    #expect(tail.snapshot(at: at(3)).turnState == .missingBaseline)
}
