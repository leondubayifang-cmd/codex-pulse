import Foundation

/// Count each completed turn once even when multiple local journals replay its events.
struct ComparableTurns {
    let model: String
    let effort: String
    let now: Date
    let midnight: Date
    let start: Date
    private var seen = Set<String>()
    private var sessionIDs = Set<String>()
    private var current: [(Date, Double)] = []
    private(set) var history: [Double] = []
    private var waitSessionIDs = Set<String>()
    private(set) var firstTokenHistory: [Double] = []
    var firstTokenSessions: Int { waitSessionIDs.count }
    private var waits: [(Date, Double)] = []
    var firstTokens: [Double] { waits.sorted { $0.0 < $1.0 }.map(\.1) }
    var today: [Double] { current.sorted { $0.0 < $1.0 }.map(\.1) }
    var sessions: Int { sessionIDs.count }

    init(model: String, effort: String, now: Date, calendar: Calendar) {
        self.model = model
        self.effort = effort
        self.now = now
        midnight = calendar.startOfDay(for: now)
        start = calendar.date(byAdding: .day, value: -7, to: midnight) ?? midnight
    }

    mutating func include(sessionID: String, turns: [CompletedTurn]) {
        guard !model.isEmpty, !effort.isEmpty else { return }
        for turn in turns {
            guard turn.start >= start, turn.start <= now, turn.model == model, turn.effort == effort,
                  seen.insert(turn.id).inserted else { continue }
            // A completion can report first-token latency without usable output rates.
            if let wait = turn.firstToken, wait.isFinite, wait >= 0 {
                if turn.start < midnight {
                    firstTokenHistory.append(wait)
                } else {
                    waits.append((turn.start, wait))
                    waitSessionIDs.insert(sessionID)
                }
            }
            guard let speed = turn.speed, speed.isFinite, speed > 0 else { continue }
            if turn.start < midnight {
                history.append(speed)
            } else {
                current.append((turn.start, speed))
                sessionIDs.insert(sessionID)
            }
        }
    }
}
