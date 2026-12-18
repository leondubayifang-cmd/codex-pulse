/// The number above a chart must represent the same metric as its samples.
public struct MenuSpeed: Sendable {
    public let rate: Double?
    public let kind: RateKind
    public let grade: PulseGrade

    public init(_ snapshot: MeterSnapshot, totalMode: Bool, speedGrade: PulseGrade) {
        let value = totalMode ? snapshot.totalRate : snapshot.outputRate
        guard snapshot.rateKind != .waiting, let value, value.isFinite, value >= 0 else {
            rate = nil
            kind = .waiting
            grade = .neutral
            return
        }
        rate = value
        kind = snapshot.rateKind
        grade = !totalMode && kind == .recent ? speedGrade : .neutral
    }
}
