import Foundation
import Testing
@testable import PulseCore

struct ComparableTurnsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }
    private func sample(_ id: String, _ elapsed: Double, _ speed: Double?,
                        model: String = "astra", effort: String = "ultra", wait: Double? = nil) -> CompletedTurn {
        CompletedTurn(id: id, start: calendar.startOfDay(for: now).addingTimeInterval(elapsed),
                      model: model, effort: effort, speed: speed, firstToken: wait)
    }

    @Test func localDayIsSeparateFromPriorSevenDays() {
        var data = ComparableTurns(model: "astra", effort: "ultra", now: now, calendar: calendar)
        data.include(sessionID: "chat", turns: [
            sample("expired", -604801, 72), sample("oldest", -604800, 20), sample("last", -1, 24),
            sample("new", 0, 40, wait: 2), sample("future", 90_000, 4),
            sample("other", 0, 100, model: "sol"), sample("lighter", 0, 150, effort: "low")
        ])
        #expect(data.history.sorted() == [20, 24])
        #expect(data.today == [40])
        #expect(data.firstTokens == [2])
        #expect(data.sessions == 1)
    }

    @Test func replayedTurnsDoNotCreateExtraSessionsAndOrderIsChronological() {
        let atNoon = calendar.startOfDay(for: now).addingTimeInterval(43_200)
        var data = ComparableTurns(model: "astra", effort: "ultra", now: atNoon, calendar: calendar)
        let original = sample("id-1", 30, 12, wait: 3)
        data.include(sessionID: "chat", turns: [original, sample("id-2", 60, 18)])
        data.include(sessionID: "copy", turns: [original, sample("no-speed", 90, nil, wait: 1)])
        data.include(sessionID: "third", turns: [sample("earlier", 2, 30)])
        #expect(data.today == [30, 12, 18])
        #expect(data.sessions == 2)
        #expect(data.firstTokens.sorted() == [1, 3])
    }

    @Test func firstTokenWaitsAreOrderedEvenWithoutRateSamples() {
        let atNoon = calendar.startOfDay(for: now).addingTimeInterval(43_200)
        var data = ComparableTurns(model: "astra", effort: "ultra", now: atNoon, calendar: calendar)
        let replay = sample("latest", 90, nil, wait: 6)
        data.include(sessionID: "chat", turns: [sample("middle", 60, nil, wait: 5), replay])
        data.include(sessionID: "copy", turns: [replay, sample("rate-only", 120, 20)])
        data.include(sessionID: "peer", turns: [sample("earliest", 0, nil, wait: 0)])
        data.include(sessionID: "invalid", turns: [
            sample("negative", 110, nil, wait: -1), sample("bad", 130, nil, wait: .infinity)
        ])
        #expect(data.firstTokens == [0, 5, 6])
        #expect(data.firstTokenSessions == 2)
        #expect(data.sessions == 1)
    }

    @Test func firstTokenHistoryExcludesReplaysOtherSettingsAndToday() {
        var data = ComparableTurns(model: "astra", effort: "ultra", now: now, calendar: calendar)
        let replay = sample("last", -1, nil, wait: 2)
        data.include(sessionID: "chat", turns: [
            sample("expired", -604801, nil, wait: 99), sample("oldest", -604800, nil, wait: 3),
            replay, sample("new", 0, nil, wait: 1), sample("bad", -100, nil, wait: -1),
            sample("other", -1, nil, model: "sol", wait: 16),
            sample("lighter", -1, nil, effort: "low", wait: 12)
        ])
        data.include(sessionID: "copy", turns: [replay])
        #expect(data.firstTokenHistory.sorted() == [2, 3])
        #expect(data.firstTokens == [1])
        #expect(data.firstTokenSessions == 1)
    }

    @Test func unknownModelAndEffortMustNotPoolUnrelatedChats() {
        var data = ComparableTurns(model: "", effort: "", now: now, calendar: calendar)
        data.include(sessionID: "unknown", turns: [sample("unknown", 0, 31, model: "", effort: "")])
        #expect(data.today.isEmpty && data.sessions == 0)
    }
}
