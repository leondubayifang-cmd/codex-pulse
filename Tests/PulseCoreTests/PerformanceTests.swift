import Foundation
import PulseCore
import Testing

struct PerformanceTests {
    @Test func defaultSpeedGradesRespectBoundariesAndMissingValues() {
        let limits = SpeedThresholds()
        #expect(limits.low == 18)
        #expect(limits.high == 30)
        #expect(limits.grade(nil) == .neutral)
        #expect(limits.grade(.nan) == .neutral)
        #expect(limits.grade(.infinity) == .neutral)
        #expect(limits.grade(-1) == .neutral)
        #expect(limits.grade(0) == .caution)
        #expect(limits.grade(17.99) == .caution)
        #expect(limits.grade(18) == .normal)
        #expect(limits.grade(29.99) == .normal)
        #expect(limits.grade(30) == .good)
    }

    @Test func calibrationNeedsTenValidTurnsAndUsesTheMedian() {
        let partial = [23.3, 2.5, 6, 5, 12, 90, 31, 100, 1000]
        #expect(SpeedThresholds(samples: partial + [.nan, .infinity, -1, 0]) == SpeedThresholds())
        let limits = SpeedThresholds(samples: partial + [28])
        // The two middle values are 23.3 and 28, despite the very high outlier.
        #expect(limits.low == 20)
        #expect(limits.high == 33)
        #expect(limits.grade(19) == .caution)
        #expect(limits.grade(32) == .normal)
    }

    @Test func calibrationCannotFollowAnExtremeWeekBeyondTwentyPercent() {
        let slow = SpeedThresholds(samples: Array(repeating: 1, count: 20))
        let fast = SpeedThresholds(samples: Array(repeating: 100, count: 20))
        #expect(slow.low >= 18 * 0.8 && slow.low < 18)
        #expect(slow.high >= 30 * 0.8 && slow.high < 30)
        #expect(fast.low <= 18 * 1.2 && fast.low > 18)
        #expect(fast.high <= 30 * 1.2 && fast.high > 30)
    }

    @Test func usageGradesReflectOnlyThisTurnsTokenCount() {
        #expect(Grades.turn(nil) == .neutral)
        #expect(Grades.turn(-1) == .neutral)
        #expect(Grades.turn(0) == .good)
        #expect(Grades.turn(999_999) == .good)
        #expect(Grades.turn(1_000_000) == .normal)
        #expect(Grades.turn(7_999_999) == .normal)
        #expect(Grades.turn(8_000_000) == .caution)
    }

    @Test func cacheSuppressesOnlyLowValuesDuringWarmup() {
        #expect(Grades.cache(nil, turnNumber: 3) == .neutral)
        #expect(Grades.cache(.nan, turnNumber: 3) == .neutral)
        #expect(Grades.cache(101, turnNumber: 3) == .neutral)
        #expect(Grades.cache(-2, turnNumber: 3) == .neutral)
        #expect(Grades.cache(0, turnNumber: 1) == .neutral)
        #expect(Grades.cache(89.99, turnNumber: 2) == .neutral)
        #expect(Grades.cache(89.99, turnNumber: 3) == .caution)
        #expect(Grades.cache(90, turnNumber: 1) == .normal)
        #expect(Grades.cache(97.99, turnNumber: 3) == .normal)
        #expect(Grades.cache(98, turnNumber: 2) == .good)
        #expect(Grades.cache(100, turnNumber: 3) == .good)
    }

    @Test func dailySummaryUsesValidTurnMediansAndSeparateFirstTokenSamples() {
        let history = Array(repeating: 25.0, count: 10) + [.infinity, -1, 0, .nan]
        let today = [40.0, 2, 35, 0, 20, 50, 30, -1, .nan]
        let report = DailySummary(today: today, sessions: 3, history: history,
                                  firstTokens: [0, 3, 2, 6, .infinity, .nan, -1])
        #expect(report.turns == 6)
        #expect(report.sessions == 3)
        #expect(report.historyTurns == 10)
        #expect(report.todayMedian == 32.5)
        #expect(report.historyMedian == 25)
        #expect(report.firstTokenMedian == 2.5)
        #expect(report.changePercent == 30)
        #expect(report.grade == .good)
        #expect(report.thresholds.low == 19)
        #expect(report.thresholds.high == 32)
    }

    @Test func missingHistoryDoesNotInventAComparison() {
        let report = DailySummary(today: [], sessions: 0, history: [0, -1, .nan], firstTokens: [])
        #expect(report.todayMedian == nil)
        #expect(report.historyMedian == nil)
        #expect(report.firstTokenMedian == nil)
        #expect(report.changePercent == nil)
        #expect(report.grade == .neutral)
        #expect(report.thresholds == SpeedThresholds())
    }

    @Test(arguments: [(4, 2, 10), (5, 1, 10), (5, 2, 9)])
    func dailyGradeRequiresEnoughTurnsAndSessions(turns: Int, sessions: Int, history: Int) {
        let report = DailySummary(today: Array(repeating: 40, count: turns), sessions: sessions,
                                  history: Array(repeating: 25, count: history), firstTokens: [])
        #expect(report.grade == .neutral)
    }

    @Test(arguments: [
        ([20.0, 21, 22, 23, 19], PulseGrade.normal),
        ([20, 20, 20, 18, 17], .normal),
        ([29, 31, 30, 31, 30], .good),
        ([16, 19, 19, 18, 20], .neutral),
        ([50, 50, 19, 18, 19], .caution)
    ])
    func dailySlowdownNeedsBothLowMedianAndThreeRecentSlowTurns(turns: [Double], expected: PulseGrade) {
        let report = DailySummary(today: turns, sessions: 2,
                                  history: Array(repeating: 25, count: 10), firstTokens: [])
        #expect(report.grade == expected)
    }

    @Test(arguments: [
        ([4.0, 4, 4, 0, 7], PulseGrade.good),
        ([5, 5, 5, 5, 5], .normal),
        ([6, 6, 6, 6, 6], .normal),
        ([7, 7, 7, 6, 7], .neutral),
        ([3, 3, 7, 7, 8], .caution)
    ])
    func waitGradesUseLowerIsBetterAndRequireThreeRecentDelays(waits: [Double], expected: PulseGrade) {
        let report = DailySummary(today: [], sessions: 0, history: [], firstTokens: waits,
                                  firstTokenSessions: 2, firstTokenHistory: Array(repeating: 5, count: 10))
        #expect(report.firstTokenGrade == expected)
        #expect(report.grade == .neutral)
    }

    @Test(arguments: [(0.19, 0.228, PulseGrade.normal), (0.29, 0.232, .good)])
    func exactMillisecondBoundariesAreInclusive(prior: Double, wait: Double, expected: PulseGrade) {
        let report = DailySummary(today: [], sessions: 0, history: [],
                                  firstTokens: Array(repeating: wait, count: 5), firstTokenSessions: 2,
                                  firstTokenHistory: Array(repeating: prior, count: 10))
        #expect(report.firstTokenGrade == expected)
    }

    @Test func waitChangeUsesMediansAndSkipsInvalidSamples() {
        let report = DailySummary(today: [], sessions: 0, history: [], firstTokens: [0, 1, 3, 4, 90, .nan],
                                  firstTokenSessions: 2,
                                  firstTokenHistory: [0, 1, 1, 1, 3, 5, 6, 7, 8, 77, -1, .infinity])
        #expect(report.firstTokenTurns == 5)
        #expect(report.firstTokenHistoryTurns == 10)
        #expect(report.firstTokenHistoryMedian == 4)
        #expect(report.firstTokenChangePercent == -25)
        #expect(report.firstTokenGrade == .good)
    }

    @Test(arguments: [(4, 2, 10), (5, 1, 10), (5, 2, 9)])
    func insufficientWaitSamplesCannotBorrowOutputCounts(turns: Int, sessions: Int, history: Int) {
        let report = DailySummary(today: [25, 25, 25, 25, 25], sessions: 3,
                                  history: Array(repeating: 25, count: 10),
                                  firstTokens: Array(repeating: 4, count: turns) + [.nan],
                                  firstTokenSessions: sessions,
                                  firstTokenHistory: Array(repeating: 2, count: history) + [-1])
        #expect(report.firstTokenGrade == .neutral)
        #expect(report.firstTokenChangePercent == nil)
        #expect(report.grade == .normal)
    }

    @Test func zeroBaselineCannotCreateWaitPercentageOrGrade() {
        let report = DailySummary(today: [], sessions: 0, history: [], firstTokens: [1, 1, 1, 1, 1],
                                  firstTokenSessions: 2, firstTokenHistory: Array(repeating: 0, count: 10))
        #expect(report.firstTokenHistoryMedian == 0)
        #expect(report.firstTokenChangePercent == nil)
        #expect(report.firstTokenGrade == .neutral)
    }

    private func poll(_ meter: inout SpeedStabilizer, _ speed: Double?, at second: Int?,
                      session: String? = "a", kind: RateKind = .recent) -> PulseGrade {
        let date = second.map { Date(timeIntervalSince1970: Double($0)) }
        let snapshot = MeterSnapshot(outputRate: speed, totalRate: 250, rateKind: kind, lastRateAt: date)
        return meter.update(snapshot: snapshot, sessionID: session, thresholds: SpeedThresholds())
    }

    @Test func speedSwitchNeedsThreeDistinctNewReadingsInTheSameBand() {
        var meter = SpeedStabilizer()
        #expect(poll(&meter, 22, at: 1) == .normal)
        #expect(poll(&meter, 8, at: 2) == .normal)
        #expect(poll(&meter, 8, at: 2) == .normal)
        #expect(poll(&meter, 8, at: 1) == .normal)
        #expect(poll(&meter, 12, at: 3) == .normal)
        #expect(poll(&meter, 35, at: 4) == .normal)
        #expect(poll(&meter, 42, at: 5) == .normal)
        #expect(poll(&meter, 30, at: 6) == .good)
        #expect(poll(&meter, 12, at: 7) == .good)
        #expect(poll(&meter, 32, at: 8) == .good)
        #expect(poll(&meter, 13, at: 9) == .good)
        #expect(poll(&meter, 12, at: 10) == .good)
        #expect(poll(&meter, 15, at: 11) == .caution)
    }

    @Test(arguments: [RateKind.waiting, .turnAverage, .estimated])
    func nonLiveReadingClearsAPendingSpeedChange(kind: RateKind) {
        var meter = SpeedStabilizer()
        #expect(poll(&meter, 36, at: 1) == .good)
        #expect(poll(&meter, 10, at: 2) == .good)
        #expect(poll(&meter, 15, at: 3) == .good)
        #expect(poll(&meter, 15, at: 3, kind: kind) == .neutral)
        #expect(poll(&meter, 11, at: 4) == .good)
        #expect(poll(&meter, 12, at: 5) == .good)
        #expect(poll(&meter, 13, at: 6) == .caution)
    }

    @Test func onlyRealSamplesFromTheCurrentSessionCanSetASpeedGrade() {
        var meter = SpeedStabilizer()
        #expect(poll(&meter, 22, at: 1, session: nil) == .neutral)
        #expect(poll(&meter, 22, at: nil) == .neutral)
        #expect(poll(&meter, .nan, at: 1) == .neutral)
        #expect(poll(&meter, 8, at: 2) == .caution)
        #expect(poll(&meter, 20, at: 1, session: "b") == .normal)
        #expect(poll(&meter, 44, at: 1, session: "a") == .good)
    }
}
