import Foundation

public struct PerformanceReport: Sendable, Equatable {
    public let model: String?
    public let effort: String?
    public let turnNumber: Int
    public let daily: DailySummary
    public let ready: Bool

    public static let pending = PerformanceReport(model: nil, effort: nil, turnNumber: 0,
        daily: DailySummary(today: [], sessions: 0, history: [], firstTokens: []), ready: false)
}

/// Historical reads run separately so a cold scan never holds up the live meter.
actor PerformanceIndex {
    private var files: [URL: PerformanceJournal] = [:]

    func report(for selected: URL, candidates: [URL: Date], now: Date) -> PerformanceReport {
        let calendar = Calendar.autoupdatingCurrent
        let midnight = calendar.startOfDay(for: now)
        let cutoff = calendar.date(byAdding: .day, value: -7, to: midnight) ?? midnight
        let current = candidates.filter { $0.value >= cutoff }
        for key in files.keys where key != selected && current[key] == nil {
            files.removeValue(forKey: key)
        }
        for url in Set(current.keys).union([selected]) {
            if Task.isCancelled { return .pending }
            do {
                // Release Foundation's temporary read buffers between files during a cold scan.
                try autoreleasepool {
                    try files[url, default: PerformanceJournal()].refresh(url)
                }
            } catch {
                files.removeValue(forKey: url)
            }
        }
        guard let active = files[selected], active.sessionID != nil else { return .pending }
        let model = active.model.flatMap { $0.isEmpty ? nil : $0 }
        let effort = active.effort.flatMap { $0.isEmpty ? nil : $0 }
        var samples = ComparableTurns(model: model ?? "", effort: effort ?? "", now: now, calendar: calendar)
        // Prefer the original record over later forks that replay older turns.
        for url in files.keys.sorted(by: { $0.path < $1.path }) {
            guard let file = files[url], let id = file.sessionID else { continue }
            // Compressed journals contribute to the baseline only.
            let turns = url.pathExtension == "zst"
                ? file.completed.filter { $0.start >= cutoff && $0.start < midnight }
                : file.completed
            samples.include(sessionID: id, turns: turns)
        }
        let day = DailySummary(today: samples.today, sessions: samples.sessions,
                               history: samples.history, firstTokens: samples.firstTokens,
                               firstTokenSessions: samples.firstTokenSessions,
                               firstTokenHistory: samples.firstTokenHistory)
        return PerformanceReport(model: model, effort: effort, turnNumber: active.turnNumber,
                                 daily: day, ready: true)
    }
}
