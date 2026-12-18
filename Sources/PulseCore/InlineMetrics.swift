import Foundation

public struct InlineMetrics: Encodable, Equatable, Sendable {
    public let language: PulseLanguage
    public let grade: PulseGrade
    public let speed: String
    public let turn: String
    public let cache: String
    public let state: String
    public let totalMode: Bool
    public let locked: Bool

    public init(snapshot: MeterSnapshot, totalMode: Bool, hasSession: Bool, failed: Bool, locked: Bool,
                speedGrade: PulseGrade? = nil, language: PulseLanguage = .chinese) {
        self.language = language
        self.totalMode = totalMode
        self.locked = locked

        guard hasSession, !failed else {
            grade = .neutral
            speed = failed ? language.text("读取受限", "Unavailable") : language.text("等待会话", "Waiting")
            state = failed ? "error" : "waiting"
            turn = "—"
            cache = "—"
            return
        }

        let rate = totalMode ? snapshot.totalRate : snapshot.outputRate
        if snapshot.rateKind != .waiting, let rate, rate.isFinite, rate >= 0 {
            grade = !totalMode && snapshot.rateKind == .recent
                ? (speedGrade ?? SpeedThresholds().grade(rate)) : .neutral
            // Never round 17.99 or 29.99 up into a faster visible band.
            if snapshot.rateKind == .recent, !totalMode, (10..<100).contains(rate) {
                speed = rate.formatted(.number.precision(.fractionLength(0...1)).rounded(rule: .down)
                    .locale(Locale(identifier: "en_US_POSIX")))
            } else {
                speed = Self.compact(rate)
            }
            state = snapshot.rateKind == .recent ? "live" : "last"
        } else {
            grade = .neutral
            speed = language.text("采样中", "Sampling")
            state = "waiting"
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
