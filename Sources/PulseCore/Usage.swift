import Foundation

public enum RateKind: Sendable, Equatable {
    case waiting, recent, lastAverage
}

public enum TurnReadingState: Sendable, Equatable {
    case waiting, missingBaseline, available, finishedWithoutUsage
}

/// One measured interval; gaps between successive intervals have no data.
public struct RateSample: Sendable, Equatable {
    public let start: Date
    public let end: Date
    public let outputRate: Double
    public let totalRate: Double

    public init(start: Date, end: Date, outputRate: Double, totalRate: Double) {
        self.start = start
        self.end = end
        self.outputRate = outputRate
        self.totalRate = totalRate
    }
}

public struct MeterSnapshot: Sendable, Equatable {
    public let total: Int?
    public let cachePercent: Double?
    public let outputRate: Double?
    public let totalRate: Double?
    public let rateKind: RateKind
    public let turnTotal: Int?
    public let turnInput: Int?
    public let turnOutput: Int?
    public let turnUncachedInput: Int?
    public let firstTokenSeconds: Double?
    public let contextPercent: Double?
    public let history: [RateSample]
    public let lastRateAt: Date?
    public let turnState: TurnReadingState

    public init(total: Int? = nil, cachePercent: Double? = nil, outputRate: Double? = nil,
                totalRate: Double? = nil, rateKind: RateKind = .waiting,
                turnTotal: Int? = nil, turnInput: Int? = nil, turnOutput: Int? = nil,
                turnUncachedInput: Int? = nil, firstTokenSeconds: Double? = nil,
                contextPercent: Double? = nil, history: [RateSample] = [], lastRateAt: Date? = nil,
                turnState: TurnReadingState = .waiting) {
        self.total = total
        self.cachePercent = cachePercent
        self.outputRate = outputRate
        self.totalRate = totalRate
        self.rateKind = rateKind
        self.turnTotal = turnTotal
        self.turnInput = turnInput
        self.turnOutput = turnOutput
        self.turnUncachedInput = turnUncachedInput
        self.firstTokenSeconds = firstTokenSeconds
        self.contextPercent = contextPercent
        self.history = history
        self.lastRateAt = lastRateAt
        self.turnState = turnState
    }
}

struct Counters: Decodable, Sendable {
    let total_tokens: Int
    let output_tokens: Int
    var input_tokens: Int?
    var cached_input_tokens: Int?

    static let zero = Self(total_tokens: 0, output_tokens: 0, input_tokens: 0, cached_input_tokens: 0)

    var valid: Bool { output_tokens >= 0 && total_tokens >= output_tokens }

    var cachePercent: Double? {
        guard let input_tokens, input_tokens > 0, let cached_input_tokens,
              (0...input_tokens).contains(cached_input_tokens) else { return nil }
        return 100 * Double(cached_input_tokens) / Double(input_tokens)
    }
}

struct UsageRecord: Decodable {
    struct Payload: Decodable {
        struct Info: Decodable {
            struct Last: Decodable {
                let total_tokens: Int?
                let output_tokens: Int?
            }
            let total_token_usage: Counters?
            let last_token_usage: Last?
            let model_context_window: Int?

            // The desktop composer divides the last request's reported total by its
            // capacity. Session totals can exceed that capacity many times over.
            var contextPercent: Double? {
                guard let capacity = model_context_window, capacity > 0,
                      let used = last_token_usage?.total_tokens, used >= 0 else { return nil }
                return 100 * Double(min(used, capacity)) / Double(capacity)
            }
        }
        let type: String
        let info: Info?
        let turn_id: String?
        let time_to_first_token_ms: Double?
    }
    let type: String
    let timestamp: String
    let payload: Payload
}

private struct Sample: Sendable {
    let time: Date
    let total: Int
    let output: Int
}

private struct Interval: Sendable {
    let start: Date
    let end: Date
    let total: Int
    let output: Int
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// Consumes chronological events from one rollout. Rates include elapsed time spent
/// inside model calls and tools. Server counters are snapshots, not streaming deltas.
public struct UsageMeter: Sendable {
    private var counts: Counters?
    private var turnStart: Date?
    private var turnID: String?
    private var turnBaseline: Counters?
    private var turnLast: Counters?
    private var firstTokenSeconds: Double?
    private var contextPercent: Double?
    private var ended = false
    private var anchor: Sample?
    private var intervals: [Interval] = []
    private var history: [RateSample] = []
    private var turnState: TurnReadingState = .waiting
    private static let historyDuration: TimeInterval = 120
    private var latestEvent: Date?

    public init() {}

    public mutating func ingest(_ jsonLine: Data) {
        guard let record = try? JSONDecoder().decode(UsageRecord.self, from: jsonLine),
              let date = Self.timestamp(record.timestamp) else { return }
        ingest(record, at: date)
    }

    mutating func ingest(_ record: UsageRecord, at date: Date) {
        guard record.type == "event_msg", latestEvent.map({ date >= $0 }) ?? true else { return }

        switch record.payload.type {
        case "task_started", "turn_started":
            if let id = record.payload.turn_id, id == turnID { return }
            turnID = record.payload.turn_id
            turnStart = date
            turnBaseline = counts
            turnLast = nil
            turnState = .waiting
            firstTokenSeconds = nil
            contextPercent = nil
            ended = false
            intervals.removeAll(keepingCapacity: true)
            anchor = counts.map { Sample(time: date, total: $0.total_tokens, output: $0.output_tokens) }
        case "task_complete", "turn_completed", "turn_aborted":
            if let id = record.payload.turn_id, let turnID, id != turnID { return }
            ended = true
            if turnState == .waiting {
                turnState = turnStart == nil ? .missingBaseline : .finishedWithoutUsage
            }
            if turnStart != nil, record.payload.type == "task_complete",
               let milliseconds = record.payload.time_to_first_token_ms, milliseconds >= 0 {
                firstTokenSeconds = milliseconds / 1000
            }
        case "token_count":
            guard let info = record.payload.info else { return }
            contextPercent = info.contextPercent
            if let next = info.total_token_usage, next.valid {
                update(next, last: info.last_token_usage, at: date)
            }
        default:
            return
        }
        latestEvent = date
    }

    static func timestamp(_ value: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
            return date
        }
        return try? Date.ISO8601FormatStyle().parse(value)
    }

    private mutating func update(_ next: Counters, last: UsageRecord.Payload.Info.Last?, at date: Date) {
        let previous = counts
        counts = next
        let observation = Sample(time: date, total: next.total_tokens, output: next.output_tokens)

        // A token_count can repeat verbatim after context/limit updates. Moving the
        // timestamp here would erroneously increase the speed of the next model call.
        if let previous, next.total_tokens < previous.total_tokens || next.output_tokens < previous.output_tokens {
            intervals.removeAll(keepingCapacity: true)
            turnBaseline = nil
            turnLast = nil
            turnState = .missingBaseline
            anchor = observation
            return
        }
        let sameReading = previous?.total_tokens == next.total_tokens && previous?.output_tokens == next.output_tokens
        if turnStart == nil { turnState = .missingBaseline }
        if !ended, turnStart != nil {
            if previous == nil, last?.total_tokens == next.total_tokens, last?.output_tokens == next.output_tokens {
                turnBaseline = .zero
            }
            if let oldInput = previous?.input_tokens, let input = next.input_tokens, input < oldInput {
                turnBaseline?.input_tokens = nil
            }
            if let oldCache = previous?.cached_input_tokens, let cache = next.cached_input_tokens, cache < oldCache {
                turnBaseline?.cached_input_tokens = nil
            }
            if !sameReading || turnLast != nil {
                turnLast = next
                turnState = turnBaseline == nil ? .missingBaseline : .available
            }
        }
        if sameReading { return }

        // Without a previous cumulative snapshot, subtract zero only if the request
        // accounts for the entire session. A resumed or forked chat can inherit millions.
        if anchor == nil, let turnStart, last?.total_tokens == next.total_tokens,
           last?.output_tokens == next.output_tokens {
            anchor = Sample(time: turnStart, total: 0, output: 0)
        }
        guard let start = anchor else {
            anchor = observation
            return
        }
        // Replayed history sometimes shares one append timestamp across many records.
        // Collect sub-second changes until an interval has a meaningful denominator.
        guard date.timeIntervalSince(start.time) >= 0.5 else { return }

        let interval = Interval(start: start.time, end: date,
                                total: next.total_tokens - start.total, output: next.output_tokens - start.output)
        intervals.append(interval)
        if intervals.count > 3 { intervals.removeFirst() }
        if !ended && interval.duration <= 30 {
            history.removeAll { $0.end <= date.addingTimeInterval(-Self.historyDuration) }
            history.append(RateSample(start: interval.start, end: interval.end,
                                      outputRate: Double(interval.output) / interval.duration,
                                      totalRate: Double(interval.total) / interval.duration))
            // Minimum interval is 0.5 s; one sample may straddle the leading edge.
            if history.count > 241 { history.removeFirst(history.count - 241) }
        }
        anchor = observation
    }

    private func rates(at now: Date) -> (output: Double?, total: Double?, kind: RateKind) {
        guard let last = intervals.last else { return (nil, nil, .waiting) }
        // Show a rolling estimate only after multiple adjacent, closely spaced
        // observations. As soon as the data is stale, show the last measured interval.
        let age = now.timeIntervalSince(last.end)
        let recent = Array(intervals.reversed().prefix { $0.duration <= 12 })
        let live = !ended && (0...8).contains(age) && recent.count >= 2
        let used = live ? recent : [last]
        let duration = used.reduce(0) { $0 + $1.duration }
        let output = used.reduce(0.0) { $0 + Double($1.output) }
        let total = used.reduce(0.0) { $0 + Double($1.total) }
        return (output / duration, total / duration, live ? .recent : .lastAverage)
    }

    public func snapshot(at now: Date) -> MeterSnapshot {
        func delta(_ current: Int?, from base: Int?) -> Int? {
            guard let current, let base, base >= 0, current >= base else { return nil }
            return current - base
        }
        let total = delta(turnLast?.total_tokens, from: turnBaseline?.total_tokens)
        let output = delta(turnLast?.output_tokens, from: turnBaseline?.output_tokens)
        let input = delta(turnLast?.input_tokens, from: turnBaseline?.input_tokens)
        let cache = delta(turnLast?.cached_input_tokens, from: turnBaseline?.cached_input_tokens)
        let rates = rates(at: now)
        let cutoff = now.addingTimeInterval(-Self.historyDuration)
        let visibleHistory = history.filter { $0.end > cutoff && $0.end <= now }
        return MeterSnapshot(total: counts?.total_tokens, cachePercent: counts?.cachePercent,
                             outputRate: rates.output, totalRate: rates.total, rateKind: rates.kind,
                             turnTotal: total, turnInput: input, turnOutput: output,
                             turnUncachedInput: delta(input, from: cache),
                             firstTokenSeconds: firstTokenSeconds, contextPercent: contextPercent,
                             history: visibleHistory, lastRateAt: intervals.last?.end, turnState: turnState)
    }
}
