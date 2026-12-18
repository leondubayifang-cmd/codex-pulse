import Foundation
import Testing
@testable import PulseCore

struct PerformanceReportTests {
    @Test func resumedChatMatchesItsOwnModelAndFindsPeerSessions() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appending(path: "sessions/2025/04/08")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func fixture(_ session: String, effort: String) throws {
            let rows = [
                #"{"type":"session_meta","payload":{"id":"\#(session)","thread_source":"user"}}"#,
                #"{"timestamp":"2026-12-15T03:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"\#(session)-t"}}"#,
                #"{"timestamp":"2026-12-15T03:00:01Z","type":"turn_context","payload":{"model":"model-A","effort":"\#(effort)"}}"#,
                #"{"timestamp":"2026-12-15T03:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":200,"output_tokens":40},"last_token_usage":{"total_tokens":200,"output_tokens":40}}}}"#,
                #"{"timestamp":"2026-12-15T03:00:04Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":400,"output_tokens":80}}}}"#,
                #"{"timestamp":"2026-12-15T03:00:06Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":600,"output_tokens":120}}}}"#,
                #"{"timestamp":"2026-12-15T03:00:07Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"\#(session)-t","time_to_first_token_ms":1200}}"#
            ]
            let f = dir.appending(path: "rollout-test-\(session).jsonl")
            try (rows.joined(separator: "\n")+"\n").write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_800_000_000)], ofItemAtPath: f.path)
        }
        try fixture("one", effort: "high")
        try fixture("two", effort: "high")
        try fixture("other", effort: "low")
        let now = try Date.ISO8601FormatStyle().parse("2026-12-15T03:05:01Z")
        let store = SessionStore(home: home)
        let reading = await store.poll(lockedID: "one", now: now)
        #expect(reading.selected?.id == "one")
        let report = await store.performanceReport(for: "one", now: now)
        #expect(report.ready && report.turnNumber == 1)
        #expect(report.model == "model-A" && report.effort == "high")
        #expect(report.daily.sessions == 2 && report.daily.turns == 2)
        #expect(report.daily.todayMedian == 20)
        #expect(report.daily.firstTokenMedian == 1.2)
        #expect(report.daily.firstTokenSessions == 2)
        #expect(report.daily.firstTokenHistoryMedian == nil)
        #expect(report.daily.grade == .neutral)
        let other = await store.performanceReport(for: "other", now: now)
        #expect(other.effort == "low" && other.daily.sessions == 1)
        let tomorrow = await store.performanceReport(for: "one", now: now.addingTimeInterval(86400))
        #expect(tomorrow.daily.historyTurns == 2 && tomorrow.daily.turns == 0)
        #expect(tomorrow.daily.firstTokenHistoryMedian == 1.2)
        #expect(tomorrow.daily.firstTokenHistoryTurns == 2)
        #expect(tomorrow.daily.firstTokenTurns == 0)
        #expect(tomorrow.daily.firstTokenGrade == .neutral)
    }
}
