/// Native menus and the composer share the same log-based baseline.
/// Renderer-local growth estimates never enter the usage meter or history.
public struct MenuSpeed: Sendable {
    public let rate: Double?
    public let kind: RateKind
    public let grade: PulseGrade

    public init(_ snapshot: MeterSnapshot, totalMode: Bool, speedGrade: PulseGrade?,
                thresholds: SpeedThresholds = SpeedThresholds()) {
        let value = totalMode ? snapshot.totalRate : snapshot.outputRate
        guard snapshot.rateKind != .waiting, let value, value.isFinite, value >= 0 else {
            rate = nil
            kind = .waiting
            grade = .neutral
            return
        }
        rate = value
        kind = snapshot.rateKind
        if totalMode {
            grade = .neutral
        } else if kind == .recent {
            grade = speedGrade ?? thresholds.grade(value)
        } else {
            grade = kind == .estimated ? thresholds.grade(value) : .neutral
        }
    }
}
