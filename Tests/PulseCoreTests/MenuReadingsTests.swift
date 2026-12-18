import PulseCore
import Testing

struct MenuReadingsTests {
    @Test func selectedSpeedMatchesTheChartAndGradesOnlyLiveOutput() {
        let sample = MeterSnapshot(outputRate: 8.4, totalRate: 6_408, rateKind: .recent)
        let output = MenuSpeed(sample, totalMode: false, speedGrade: .caution)
        #expect(output.rate == 8.4)
        #expect(output.grade == .caution)
        let total = MenuSpeed(sample, totalMode: true, speedGrade: .caution)
        #expect(total.rate == 6_408)
        #expect(total.kind == .recent)
        #expect(total.grade == .neutral)
    }

    @Test func previousAndMissingReadingsDoNotAppearLive() {
        let previous = MeterSnapshot(outputRate: 51, rateKind: .lastAverage)
        let last = MenuSpeed(previous, totalMode: false, speedGrade: .good)
        #expect(last.kind == .lastAverage)
        #expect(last.rate == 51)
        #expect(last.grade == .neutral)
        for sample in [MeterSnapshot(outputRate: 4, rateKind: .waiting),
                       MeterSnapshot(outputRate: .nan, rateKind: .recent),
                       MeterSnapshot(totalRate: 500, rateKind: .recent)] {
            let speed = MenuSpeed(sample, totalMode: false, speedGrade: .good)
            #expect(speed.rate == nil)
            #expect(speed.kind == .waiting)
            #expect(speed.grade == .neutral)
        }
    }

    @Test func todayCardKeepsSampleRulesSeparate() {
        let day = DailySummary(today: [11, 13, 15], sessions: 1, history: Array(repeating: 23, count: 82),
                               firstTokens: [1, 1, 1, 1, 1], firstTokenSessions: 2,
                               firstTokenHistory: Array(repeating: 2, count: 50))
        #expect(day.todayMedian == 13)
        #expect(day.qualifiedChangePercent == nil)
        #expect(day.firstTokenChangePercent == -50)
        let checking = DailySummary(today: [2, 3, 4, 22, 23], sessions: 2,
                                    history: Array(repeating: 20, count: 10), firstTokens: [])
        #expect(checking.grade == .neutral)
        #expect(checking.qualifiedChangePercent == -80)
        #expect(checking.firstTokenChangePercent == nil)
    }
}
