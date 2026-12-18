import Foundation

public enum PulseGrade: String, Codable, Sendable {
    case good, normal, caution, neutral
}

public struct SpeedThresholds: Sendable, Equatable {
    public let low: Double
    public let high: Double

    public init(samples: [Double] = []) {
        let valid = samples.filter(isValidTurnSpeed)
        self.init(median: median(valid), count: valid.count)
    }

    fileprivate init(median: Double?, count: Int) {
        // Scale both boundaries together so an atypical week cannot collapse the middle band.
        let scale = if let median, count >= minimumHistoryTurns { median / 23.3 } else { 1.0 }
        func calibrated(_ baseline: Double) -> Double {
            let minimum = (baseline * 0.8).rounded(.up)
            let maximum = (baseline * 1.2).rounded(.down)
            return min(maximum, max(minimum, (baseline * scale).rounded()))
        }
        low = calibrated(18)
        high = calibrated(30)
    }

    public func grade(_ speed: Double?) -> PulseGrade {
        guard let speed, speed.isFinite, speed >= 0 else { return .neutral }
        if speed < low { return .caution }
        return speed < high ? .normal : .good
    }
}

private let minimumHistoryTurns = 10

private func isValidTurnSpeed(_ value: Double) -> Bool {
    value.isFinite && value > 0
}

func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    if !sorted.count.isMultiple(of: 2) { return sorted[middle] }
    let lower = sorted[middle - 1]
    return lower + (sorted[middle] - lower) / 2
}

public enum Grades {
    public static func turn(_ tokens: Int?) -> PulseGrade {
        guard let tokens, tokens >= 0 else { return .neutral }
        if tokens < 1_000_000 { return .good }
        return tokens < 8_000_000 ? .normal : .caution
    }

    public static func cache(_ percent: Double?, turnNumber: Int) -> PulseGrade {
        guard let percent, (0...100).contains(percent) else { return .neutral }
        if percent < 90 { return turnNumber <= 2 ? .neutral : .caution }
        return percent < 98 ? .normal : .good
    }
}

public struct DailySummary: Sendable, Equatable {
    public let todayMedian: Double?
    public let historyMedian: Double?
    public let firstTokenMedian: Double?
    public let firstTokenHistoryMedian: Double?
    public let firstTokenChangePercent: Double?
    public let firstTokenGrade: PulseGrade
    public let firstTokenTurns: Int
    public let firstTokenSessions: Int
    public let firstTokenHistoryTurns: Int
    public let changePercent: Double?
    public let turns: Int
    public let sessions: Int
    public let historyTurns: Int
    public let grade: PulseGrade
    public let thresholds: SpeedThresholds

    /// Keep the median available while withholding comparisons with too little history.
    public var qualifiedChangePercent: Double? {
        Self.hasEnoughSamples(turns, sessions, historyTurns) ? changePercent : nil
    }

    private static func hasEnoughSamples(_ turns: Int, _ sessions: Int, _ history: Int) -> Bool {
        turns >= 5 && sessions >= 2 && history >= minimumHistoryTurns
    }

    /// Supply today's output rates and first-token waits (seconds) oldest to newest.
    /// Each metric has its own session count and history excluding today.
    public init(today: [Double], sessions: Int, history: [Double], firstTokens: [Double],
                firstTokenSessions: Int = 0, firstTokenHistory: [Double] = []) {
        let current = today.filter(isValidTurnSpeed)
        let baseline = history.filter(isValidTurnSpeed)
        turns = current.count
        self.sessions = sessions
        historyTurns = baseline.count
        todayMedian = median(current)
        historyMedian = median(baseline)
        let waits = firstTokens.filter { $0.isFinite && $0 >= 0 }
        let previousWaits = firstTokenHistory.filter { $0.isFinite && $0 >= 0 }
        firstTokenMedian = median(waits)
        firstTokenHistoryMedian = median(previousWaits)
        firstTokenTurns = waits.count
        self.firstTokenSessions = firstTokenSessions
        firstTokenHistoryTurns = previousWaits.count
        if let wait = firstTokenMedian, let prior = firstTokenHistoryMedian, prior > 0,
           Self.hasEnoughSamples(firstTokenTurns, firstTokenSessions, firstTokenHistoryTurns) {
            firstTokenChangePercent = (wait - prior) / prior * 100
            // Keep exact millisecond cutoffs inclusive after binary floating-point scaling.
            let slow = (prior * 1.2).nextUp
            if wait > slow {
                firstTokenGrade = waits.suffix(3).allSatisfy { $0 > slow } ? .caution : .neutral
            } else {
                firstTokenGrade = wait <= (prior * 0.8).nextUp ? .good : .normal
            }
        } else {
            firstTokenChangePercent = nil
            firstTokenGrade = .neutral
        }
        thresholds = SpeedThresholds(median: historyMedian, count: historyTurns)

        guard let todayMedian, let historyMedian else {
            changePercent = nil
            grade = .neutral
            return
        }
        changePercent = (todayMedian - historyMedian) / historyMedian * 100
        guard Self.hasEnoughSamples(turns, sessions, historyTurns) else {
            grade = .neutral
            return
        }
        let slow = historyMedian * 0.8
        if todayMedian < slow {
            grade = current.suffix(3).allSatisfy { $0 < slow } ? .caution : .neutral
        } else {
            grade = todayMedian >= historyMedian * 1.2 ? .good : .normal
        }
    }
}

public struct SpeedStabilizer: Sendable {
    private var sessionID: String?
    private var lastSample: Date?
    private var confirmed: PulseGrade = .neutral
    private var pending: (grade: PulseGrade, count: Int)?

    public init() {}

    public mutating func update(snapshot: MeterSnapshot, sessionID: String?,
                                thresholds: SpeedThresholds) -> PulseGrade {
        if self.sessionID != sessionID {
            self = SpeedStabilizer()
            self.sessionID = sessionID
        }

        let grade = thresholds.grade(snapshot.outputRate)
        guard sessionID != nil, snapshot.rateKind == .recent, let time = snapshot.lastRateAt,
              grade != .neutral else {
            pending = nil
            return .neutral
        }
        if let lastSample, time <= lastSample { return confirmed }
        lastSample = time

        let count = if let pending, pending.grade == grade { pending.count + 1 } else { 1 }
        if confirmed != .neutral, confirmed != grade, count < 3 {
            pending = (grade, count)
            return confirmed
        }
        confirmed = grade
        pending = nil
        return confirmed
    }
}
