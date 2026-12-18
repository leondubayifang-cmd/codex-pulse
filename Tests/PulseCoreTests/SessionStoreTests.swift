import Foundation
import Testing
@testable import PulseCore

private struct JournalFixture {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let now = Date(timeIntervalSince1970: 1_798_900_000)
    func cleanup() { try? FileManager.default.removeItem(at: home) }

    func record(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object) + Data([10])
    }

    func usage(_ total: Int) throws -> Data {
        try record(["timestamp": "2026-11-20T01:00:10Z", "type": "event_msg", "payload": [
            "type": "token_count", "info": ["total_token_usage": [
                "total_tokens": total, "input_tokens": total - 2, "cached_input_tokens": 3,
                "output_tokens": 2, "reasoning_output_tokens": 0
            ]]
        ]])
    }

    func journal(_ id: UUID, total: Int, age: Double, day: String = "2026/11/20", child: Bool = false,
                 suffix: String = "", agentPath: String? = nil) throws -> URL {
        let folder = home.appendingPathComponent("sessions/\(day)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("rollout-2026-11-20T11-00-00-\(id.uuidString.lowercased())\(suffix).jsonl")
        let source: Any = child ? ["subagent": ["thread_spawn": ["depth":1]]] as [String: Any] : "vscode"
        var payload: [String: Any] = [
            "id": id.uuidString.lowercased(), "source": source, "cwd": "/tmp/Workspace",
            "thread_source": child ? "subagent" : "user"
        ]
        if let agentPath { payload["agent_path"] = agentPath }
        let metadata = try record(["type": "session_meta", "payload": payload])
        try (metadata + usage(total)).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: file.path)
        return file
    }

    func title(_ id: UUID, _ title: String) throws {
        let file = home.appendingPathComponent("session_index.jsonl")
        let row = try record(["id": id.uuidString.lowercased(), "thread_name": title])
        if !FileManager.default.fileExists(atPath: file.path) { try row.write(to: file); return }
        try append(row, to: file)
    }

    func append(_ data: Data, to url: URL) throws {
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: data)
    }
}

@Test func autoFindsRecentlyResumedOldMainAndExcludesChild() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let old = UUID(), quiet = UUID(), child = UUID()
    _ = try f.journal(old, total: 103, age: 2, day: "2025/04/08", suffix: "_" + UUID().uuidString)
    _ = try f.journal(quiet, total: 28, age: 22)
    _ = try f.journal(child, total: 400, age: 0, child: true)
    try f.title(old, "Active chat")
    let r = await SessionStore(home: f.home).poll(lockedID: nil, now: f.now)
    #expect(r.sessions.count == 2)
    #expect(r.selected?.id == old.uuidString.lowercased())
    #expect(r.selected?.title == "Active chat")
    #expect(r.snapshot.total == 103)
}

@Test func frontWindowTitleAndExplicitLockSelectDistinctThreads() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let a = UUID(), b = UUID()
    _ = try f.journal(a, total: 17, age: 11)
    _ = try f.journal(b, total: 28, age: 1)
    try f.title(a, "Front"); try f.title(b, "Other")
    let store = SessionStore(home: f.home)
    #expect(await store.poll(lockedID: nil, now: f.now, windowTitle: "Front").snapshot.total == 17)
    #expect(await store.poll(lockedID: b.uuidString.lowercased(), now: f.now, windowTitle: "Front").snapshot.total == 28)
    let missing = await store.poll(lockedID: UUID().uuidString.lowercased(), now: f.now)
    #expect(missing.selected == nil)
    #expect(missing.snapshot.total == nil)
    try f.title(b, "Front")
    #expect(await store.poll(lockedID: nil, now: f.now.addingTimeInterval(9), windowTitle: "Front").snapshot.total == 28)
}

@Test func tailHandlesIncompleteLineAndReplacement() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let id = UUID()
    let url = try f.journal(id, total: 16, age: 4)
    let store = SessionStore(home: f.home)
    #expect(await store.poll(lockedID: nil, now: f.now).snapshot.total == 16)
    let row = try f.usage(219)
    try f.append(row.dropLast(4), to: url)
    #expect(await store.poll(lockedID: nil, now: f.now).snapshot.total == 16)
    try f.append(row.suffix(4), to: url)
    #expect(await store.poll(lockedID: nil, now: f.now).snapshot.total == 219)
    _ = try f.journal(id, total: 12, age: 0)
    #expect(await store.poll(lockedID: nil, now: f.now).snapshot.total == 12)
}

@Test func readsUsageOnEitherSideOfLargeUnrelatedRecord() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let id = UUID(); let url = try f.journal(id, total: 67, age: 0)
    let huge = try f.record(["type": "response_item", "payload": String(repeating: "x", count: 5_000_000)])
    try f.append(huge, to: url)
    let store = SessionStore(home: f.home)
    var r = await store.poll(lockedID: nil, now: f.now)
    for _ in 0..<10 where r.snapshot.total == nil {
        r = await store.poll(lockedID: nil, now: f.now)
    }
    #expect(r.snapshot.total == 67)
    try f.append(try f.usage(95), to: url)
    #expect(await store.poll(lockedID: nil, now: f.now).snapshot.total == 95)
}

@Test func recognizedWindowWithoutLocalJournalNeverShowsAnotherChat() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let local = UUID(), remote = UUID()
    _ = try f.journal(local, total: 52, age: 0, agentPath: "/root")
    _ = try f.journal(UUID(), total: 12, age: 1)
    try f.title(local, "Local"); try f.title(remote, "Other host")
    let store = SessionStore(home: f.home)
    let missing = await store.poll(lockedID: nil, now: f.now, windowTitle: "Other host")
    #expect(missing.selected == nil)
    #expect(missing.snapshot.total == nil)
    let root = await store.poll(lockedID: nil, now: f.now, windowTitle: "Local")
    #expect(root.snapshot.total == 52)
}

@Test func coldOpenAndReopenRecoverBaselineBeforeLongCurrentTurn() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let id = UUID(), other = UUID()
    let url = try f.journal(id, total: 800_000, age: 0)
    _ = try f.journal(other, total: 50, age: 3)
    let turn = UUID().uuidString
    let start = try f.record(["timestamp": "2026-11-20T01:00:10Z", "type": "event_msg",
                              "payload": ["type": "task_started", "turn_id": turn]])
    try f.append(start, to: url)
    try f.append(try f.usage(800_100), to: url)
    let huge = try f.record(["type": "response_item", "payload": String(repeating: "x", count: 5_000_000)])
    try f.append(huge, to: url)
    try f.append(try f.usage(800_325), to: url)
    let meter = SessionStore(home: f.home)
    for _ in 0..<2 {
        var r = await meter.poll(lockedID: id.uuidString, now: f.now)
        for _ in 0..<12 where r.snapshot.turnTotal != 325 {
            r = await meter.poll(lockedID: id.uuidString, now: f.now)
        }
        #expect(r.snapshot.total == 800_325)
        #expect(r.snapshot.turnTotal == 325)
        _ = await meter.poll(lockedID: other.uuidString, now: f.now)
    }
}

@Test func longCompletionRetainsAuthoritativeLatencyAndIgnoresQuotedMetadata() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let id = UUID(), turn = UUID().uuidString
    let url = try f.journal(id, total: 100, age: 1)
    try f.append(try f.record(["timestamp": "2026-11-20T01:00:10Z", "type": "event_msg",
                               "payload": ["type": "task_started", "turn_id": turn]]), to: url)
    try f.append(try f.usage(348), to: url)
    let meter = SessionStore(home: f.home)
    _ = await meter.poll(lockedID: id.uuidString, now: f.now)
    let message = String(repeating: "这是一段带有 \"time_to_first_token_ms\":999999 和反斜线 \\ 的回答。", count: 45_000)
    let completion = try f.record(["timestamp": "2026-11-20T01:00:15Z", "type": "event_msg",
                                  "payload": ["type": "task_complete", "turn_id": turn,
                                              "last_agent_message": message, "time_to_first_token_ms": 1250]])
    try f.append(completion.dropLast(1), to: url)
    var r = await meter.poll(lockedID: id.uuidString, now: f.now)
    #expect(r.snapshot.firstTokenSeconds == nil)
    try f.append(Data([10]), to: url)
    for _ in 0..<12 where r.snapshot.firstTokenSeconds == nil {
        r = await meter.poll(lockedID: id.uuidString, now: f.now)
    }
    #expect(r.snapshot.turnTotal == 248)
    #expect(r.snapshot.firstTokenSeconds == 1.25)

    let reopened = SessionStore(home: f.home)
    var recovered = await reopened.poll(lockedID: id.uuidString, now: f.now)
    for _ in 0..<12 where recovered.snapshot.firstTokenSeconds == nil {
        recovered = await reopened.poll(lockedID: id.uuidString, now: f.now)
    }
    #expect(recovered.snapshot.turnTotal == 248)
    #expect(recovered.snapshot.firstTokenSeconds == 1.25)
}

@Test func selectionSourceDescribesProvenMatchInsteadOfComparingDisplayNames() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let first = UUID(), second = UUID(), missing = UUID()
    _ = try f.journal(first, total: 55, age: 12)
    _ = try f.journal(second, total: 25, age: 1)
    try f.title(first, "Identical")
    try f.title(second, "Unique")
    try f.title(missing, "Remote")
    let store = SessionStore(home: f.home)
    #expect(await store.poll(lockedID: nil, now: f.now, windowTitle: "Unique").selectionSource == .window)
    #expect(await store.poll(lockedID: first.uuidString, now: f.now, windowTitle: "Unique").selectionSource == .locked)
    #expect(await store.poll(lockedID: missing.uuidString, now: f.now).selectionSource == .none)
    #expect(await store.poll(lockedID: nil, now: f.now, windowTitle: "Remote").selectionSource == .none)
    try f.title(second, "Identical")
    let fallback = await store.poll(lockedID: nil, now: f.now, windowTitle: "Identical")
    #expect(fallback.selected?.title == "Identical")
    #expect(fallback.selectionSource == .recent)
}

private extension JournalFixture {
    func quota(_ stamp: Date, minutes: Int, used: Double, identifier: String = "codex", extra: [String: Any]? = nil) throws -> Data {
        try record(["type": "event_msg", "timestamp": stamp.formatted(.iso8601), "payload": [
            "type": "token_count", "info": NSNull(),
            "rate_limits": ["limit_id": identifier,
                            "primary": ["window_minutes": minutes, "used_percent": used, "resets_at": 9000],
                            "secondary": extra as Any? ?? NSNull()]
        ]])
    }
}

@Test func latestAccountReportIncludesOtherThreadsIgnoresOtherLimitsAndDoesNotInventFiveHours() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let first = UUID(), child = UUID()
    let main = try f.journal(first, total: 125, age: 0)
    let background = try f.journal(child, total: 30, age: 1, child: true)
    try f.append(try f.quota(f.now.addingTimeInterval(-60), minutes: 300, used: 11), to: main)
    try f.append(try f.quota(f.now, minutes: 10080, used: 60.5), to: background)
    try f.append(try f.quota(f.now.addingTimeInterval(5), minutes: 300, used: 12, identifier: "review"), to: main)
    let store = SessionStore(home: f.home)
    let locked = await store.poll(lockedID: first.uuidString, now: f.now)
    #expect(locked.snapshot.total == 125)
    #expect(locked.quotas.map(\.windowMinutes) == [10080])
    #expect(locked.quotas.first?.usedPercent == 60.5)
    #expect(locked.quotas.first?.isExpired(at: f.now) == true)
    try f.append(try f.quota(f.now.addingTimeInterval(-90), minutes: 300, used: 99), to: main)
    #expect(await store.poll(lockedID: UUID().uuidString, now: f.now).quotas == locked.quotas)
    let latest = try f.quota(f.now.addingTimeInterval(6), minutes: 300, used: 4, extra: ["window_minutes":10080, "used_percent":32])
    try f.append(latest.dropLast(1), to: background)
    #expect(await store.poll(lockedID: nil, now: f.now).quotas == locked.quotas)
    try f.append(Data([10]), to: background)
    let both = await store.poll(lockedID: nil, now: f.now).quotas
    #expect(both.map(\.windowMinutes) == [300,10080])
    #expect(both.map(\.usedPercent) == [4,32])
    #expect(both.last?.resetsAt == nil)
}

@Test func accountHistorySearchFindsReportBehindLargeUnrelatedPayload() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let uid = UUID()
    let file = try f.journal(uid, total: 54, age: 0)
    let report = try f.quota(f.now, minutes: 10080, used: 55,
                             extra: ["window_minutes":10080, "used_percent":55])
    try f.append(report, to: file)
    try f.append(try f.record(["type":"response_item","payload":String(repeating:"x", count:750_000)]), to: file)
    let store = SessionStore(home: f.home)
    var read = await store.poll(lockedID: nil, now: f.now)
    for _ in 0..<12 where read.quotas.isEmpty { read = await store.poll(lockedID: nil, now: f.now) }
    #expect(read.quotas.map(\.windowMinutes) == [10080])
    #expect(read.quotas.first?.reportedAt == f.now)
}

@Test func malformedWindowDoesNotHideValidWindowFromSameReport() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let url = try f.journal(UUID(), total: 38, age: 0)
    try f.append(try f.quota(f.now, minutes: 10080, used: 44,
                             extra: ["window_minutes": "invalid", "used_percent": 1234]), to: url)
    let report = await SessionStore(home: f.home).poll(lockedID: nil, now: f.now)
    #expect(report.quotas.map(\.windowMinutes) == [10080])
    #expect(report.quotas.first?.usedPercent == 44)
}

@Test func duplicateTitlesNeverAdoptAnUnrelatedFasterMovingSession() async throws {
    let f = JournalFixture(); defer { f.cleanup() }
    let front = UUID(), other = UUID(), older = UUID()
    _ = try f.journal(front, total: 133, age: 5)
    _ = try f.journal(other, total: 933, age: 1)
    try f.title(front, "Weekly report")
    try f.title(older, "Weekly report") // Compressed older copy has a title but no active journal.
    try f.title(other, "Other task")
    let store = SessionStore(home: f.home)
    let current = await store.poll(lockedID: nil, now: f.now, windowTitle: "Weekly report")
    #expect(current.selected?.id == front.uuidString.lowercased())
    #expect(current.snapshot.total == 133)
    let locked = await store.poll(lockedID: other.uuidString, now: f.now, windowTitle: "Weekly report")
    #expect(locked.snapshot.total == 933)
}
