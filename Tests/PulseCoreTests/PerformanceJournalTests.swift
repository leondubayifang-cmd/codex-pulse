import Foundation
import Testing
@testable import PulseCore

struct PerformanceJournalTests {
    private let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let meta = #"{"type":"session_meta","payload":{"id":"main","thread_source":"user","agent_path":"/root"}}"#

    private func event(_ seconds: Int, _ type: String, _ id: String = "one", fields: String = "") -> String {
        let stamp = String(format: "2026-12-15T00:00:%02dZ", seconds)
        return #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"\#(type)","turn_id":"\#(id)"\#(fields)}}"#
    }

    private func write(_ lines: [String]) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    private func usage(_ second: Int, _ output: Int) -> String {
        let counts = #"{"total_tokens":\#(output * 3),"output_tokens":\#(output)}"#
        return event(second, "token_count", fields: #","info":{"total_token_usage":\#(counts),"last_token_usage":\#(counts)}"#)
    }

    private func tool(_ second: Int, _ type: String, body: String = "") -> String {
        let stamp = String(format: "2026-12-15T00:00:%02dZ", second)
        return #"{"timestamp":"\#(stamp)","type":"response_item","payload":{"type":"\#(type)","output":"\#(body)"}}"#
    }

    @Test func takesMedianOfDistinctRecentReadingsWithinEachTurn() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try write([meta, event(1, "task_started"), usage(3, 20), usage(5, 60), usage(6, 60),
                   usage(7, 180), usage(21, 200), event(24, "task_complete"), usage(25, 201),
                   event(26, "task_started", "two"), usage(28, 221), event(29, "task_complete", "two")])
        var journal = PerformanceJournal()
        try journal.refresh(file)
        // The two distinct rolling estimates are 60/4 and 180/6. The long gap is stale.
        #expect(journal.completed.map(\.speed) == [22.5, nil])
    }

    @Test(arguments: ["function_call", "custom_tool_call"])
    func excludesSlowToolsYetRecoversAfterTwoCleanIntervals(kind: String) throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let output = String(repeating: "x", count: 1_500_000)
        try write([meta, event(1, "task_started"), usage(3, 40), tool(4, kind),
                   tool(10, kind + "_output", body: output), usage(10, 41),
                   usage(12, 81), usage(14, 121), event(15, "task_complete")])
        var journal = PerformanceJournal()
        try journal.refresh(file)
        #expect(journal.completed.first?.speed == 20)
    }

    @Test func subsecondToolsPreserveRecentRatesButUnfinishedToolsDoNotContribute() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try write([meta, event(1, "task_started"), usage(3, 40), tool(5, "function_call"),
                   tool(5, "function_call_output"), usage(5, 80), tool(6, "custom_tool_call"),
                   usage(8, 81), usage(10, 82), event(12, "task_complete")])
        var journal = PerformanceJournal()
        try journal.refresh(file)
        #expect(journal.completed.first?.speed == 20)
    }

    private func append(_ text: String) throws {
        let stream = try FileHandle(forWritingTo: file)
        defer { try? stream.close() }
        try stream.seekToEnd()
        try stream.write(contentsOf: Data(text.utf8))
    }

    @Test(arguments: [#""source":{"subagent":{"thread_spawn":{}}}"#, #""thread_source":"subagent""#,
                      #""source":"subagent""#, #""agent_path":"/root/test""#])
    func excludesSubagentHeaders(source: String) throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try write([#"{"type":"session_meta","payload":{"id":"child",\#(source)}}"#,
                   event(1, "task_started"), event(8, "task_complete")])
        var journal = PerformanceJournal()
        try journal.refresh(file)
        #expect(journal.sessionID == nil)
        #expect(journal.turnNumber == 0 && journal.completed.isEmpty)
    }

    @Test func incrementallyReadsCompletedRowsAndResetsOnReplacement() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        try write([meta, event(1, "task_started"), event(2, "task_started"),
                   event(3, "task_complete", "stale"), event(4, "turn_aborted"),
                   event(5, "task_complete"), event(6, "task_started", "two"),
                   #"{"type":"turn_context","payload":{"turn_id":"two","model":"model-b","effort":"low"}}"#])
        let huge = String(repeating: #"text \"time_to_first_token_ms\":42\\"#, count: 40_000)
        let fields = #","last_agent_message":"\#(huge)","time_to_first_token_ms":900"#
        try append(event(7, "task_complete", "two", fields: fields))
        var journal = PerformanceJournal()
        try journal.refresh(file)
        #expect(journal.completed.isEmpty)
        #expect(journal.model == "model-b" && journal.effort == "low")
        #expect(journal.turnNumber == 2)
        try append("\n")
        try journal.refresh(file)
        try journal.refresh(file)
        #expect(journal.completed.map(\.id) == ["two"])
        #expect(journal.completed.first?.firstToken == 0.9)
        try write([meta.replacingOccurrences(of: "main", with: "other"), event(9, "task_started", "three")])
        try journal.refresh(file)
        #expect(journal.sessionID == "other" && journal.completed.isEmpty)
        #expect(journal.turnNumber == 1 && journal.model == nil && journal.effort == nil)
    }

    @Test func tracksOnlyCompletedTasksAndTheirOwnContext() throws {
        defer { try? FileManager.default.removeItem(at: file) }
        let lines = [
            meta,
            #"{"timestamp":"2026-12-15T00:00:01Z","type":"event_msg","payload":{"type":"task_started","turn_id":"one"}}"#,
            #"{"type":"turn_context","payload":{"turn_id":"one","model":"model-a","effort":"high"}}"#,
            #"{"timestamp":"2026-12-15T00:00:10Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"one","time_to_first_token_ms":1240}}"#
        ]
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        var journal = PerformanceJournal()
        try journal.refresh(file)
        #expect(journal.sessionID == "main")
        #expect(journal.turnNumber == 1)
        let turn = try #require(journal.completed.first)
        #expect(turn.id == "one")
        #expect(turn.firstToken == 1.24)
        #expect(turn.speed == nil)
        #expect(turn.model == "model-a" && turn.effort == "high")
    }
}
