import Foundation

public struct InlineMetrics: Codable, Equatable, Sendable {
    public let language: PulseLanguage
    public let grade: PulseGrade
    public let speed: String
    public let turn: String
    public let cache: String
    public let state: String
    public let totalMode: Bool
    public let locked: Bool

    // Numeric lifecycle data only. No titles, session IDs or reply contents.
    public let turnKey: Int64?
    public let low: Double?
    public let high: Double?

    public init(snapshot: MeterSnapshot, totalMode: Bool, hasSession: Bool, failed: Bool, locked: Bool,
                speedGrade: PulseGrade? = nil, language: PulseLanguage = .chinese,
                source: SessionSelectionSource = .none, thresholds: SpeedThresholds = SpeedThresholds()) {
        self.language = language
        self.totalMode = totalMode
        self.locked = locked
        if hasSession, !failed, !locked, !totalMode, source == .window,
           let start = snapshot.activeTurnStart, !snapshot.turnEnded,
           let key = Int64(exactly: (start.timeIntervalSince1970 * 1_000).rounded()), key > 0 {
            turnKey = key
            low = thresholds.low
            high = thresholds.high
        } else {
            turnKey = nil
            low = nil
            high = nil
        }

        guard hasSession, !failed else {
            grade = .neutral
            speed = failed ? language.text("读取受限", "Unavailable") : language.text("等待会话", "Waiting")
            state = failed ? "error" : "waiting"
            turn = "—"
            cache = "—"
            return
        }

        let reading = MenuSpeed(snapshot, totalMode: totalMode, speedGrade: speedGrade, thresholds: thresholds)
        grade = reading.grade
        if let rate = reading.rate {
            let average = reading.kind == .turnAverage
            // Never round a colored estimate into the next visible band.
            if !average, !totalMode, (10..<100).contains(rate) {
                speed = rate.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down)
                    .locale(Locale(identifier: "en_US_POSIX")))
            } else {
                speed = Self.compact(rate)
            }
            state = average ? "average" : (reading.kind == .estimated ? "estimated" : "live")
        } else if snapshot.activeTurnStart != nil {
            state = "thinking"
            speed = language.text("等待输出", "Waiting for output")
        } else {
            state = "waiting"
            speed = snapshot.turnEnded ? "—" : language.text("采样中", "Sampling")
        }

        turn = snapshot.turnTotal.map { Self.compact(Double($0)) } ?? "—"
        if let percent = snapshot.cachePercent, percent.isFinite {
            cache = percent.formatted(.number.precision(.fractionLength(0))) + "%"
        } else {
            cache = "—"
        }
    }

    private static func compact(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "—" }
        let suffixes = ["", "K", "M", "B", "T", "P", "E"]
        var scaled = value
        var index = 0
        while scaled >= 999.95 && index < suffixes.count - 1 {
            scaled /= 1_000
            index += 1
        }
        let digits = scaled >= (index == 0 ? 10 : 100) ? 0 : 1
        return scaled.formatted(.number.grouping(.never).precision(.fractionLength(0...digits))
            .locale(Locale(identifier: "en_US_POSIX"))) + suffixes[index]
    }
}
