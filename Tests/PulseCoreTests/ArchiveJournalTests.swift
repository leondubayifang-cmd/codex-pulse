import Foundation
import Testing
@testable import PulseCore

struct ArchiveJournalTests {
    // A Zstandard frame with a raw block. No encoder or personal logs needed.
    private func frame(_ payload: String) -> Data {
        let bytes = Data(payload.utf8)
        precondition(bytes.count <= 128 * 1024)
        var frame = Data([0x28, 0xb5, 0x2f, 0xfd, 0xa0])
        withUnsafeBytes(of: UInt32(bytes.count).littleEndian) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(bytes.count << 3 | 1).littleEndian) { frame.append(contentsOf: $0.prefix(3)) }
        return frame + bytes
    }

    private func fixture(_ id: String, at date: Date) -> String {
        func stamp(_ offset: Double) -> String { date.addingTimeInterval(offset).ISO8601Format() }
        return """
        {"type":"session_meta","payload":{"id":"\(id)"}}
        {"timestamp":"\(stamp(0))","type":"event_msg","payload":{"type":"task_started","turn_id":"\(id)"}}
        {"type":"turn_context","payload":{"model":"sample","effort":"high"}}
        {"timestamp":"\(stamp(2))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":200,"output_tokens":40},"last_token_usage":{"total_tokens":200,"output_tokens":40}}}}
        {"timestamp":"\(stamp(4))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":400,"output_tokens":80}}}}
        {"timestamp":"\(stamp(6))","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":600,"output_tokens":120}}}}
        {"timestamp":"\(stamp(8))","type":"event_msg","payload":{"type":"task_complete","turn_id":"\(id)","time_to_first_token_ms":800}}

        """
    }

    private var supported: Bool {
        ["/usr/bin/zstd", "/opt/homebrew/bin/zstd", "/usr/local/bin/zstd"]
            .contains(where: FileManager.default.isExecutableFile(atPath:))
    }

    @Test func onlyArchivesInHistoryWithNoPlainTwinCount() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appending(path: "sessions/2025/01/01")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let now = Calendar.current.startOfDay(for: Date()).addingTimeInterval(3600)
        let yesterday = now.addingTimeInterval(-86400)
        try Data(fixture("current", at: now).utf8).write(to: dir.appending(path: "rollout-live.jsonl"))
        try frame(fixture("shadow", at: yesterday)).write(to: dir.appending(path: "rollout-live.jsonl.zst"))
        try frame(fixture("past", at: yesterday)).write(to: dir.appending(path: "rollout-past.jsonl.zst"))
        try frame(fixture("today", at: now)).write(to: dir.appending(path: "rollout-today.jsonl.zst"))
        try frame(fixture("old", at: now.addingTimeInterval(-10 * 86400))).write(to: dir.appending(path: "rollout-old.jsonl.zst"))
        let store = SessionStore(home: home)
        let reading = await store.poll(lockedID: nil, now: now)
        #expect(reading.sessions.map(\.id) == ["current"])
        #expect(reading.selected?.id == "current")
        #expect((await store.poll(lockedID: "past", now: now)).selected == nil)
        let report = await store.performanceReport(for: "current", now: now)
        #expect(report.daily.historyTurns == (supported ? 1 : 0))
        #expect(report.daily.turns == 1)
    }

    @Test func truncatedArchiveYieldsNoPartialRecordsAndCanBeReplaced() throws {
        let archive = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jsonl.zst")
        defer { try? FileManager.default.removeItem(at: archive) }
        let complete = frame(fixture("demo", at: Date()))
        let bad = complete + complete.prefix(20)
        try bad.write(to: archive)
        var journal = PerformanceJournal()
        try journal.refresh(archive)
        #expect(journal.sessionID == nil)
        #expect(journal.completed.isEmpty)
        try complete.write(to: archive, options: .atomic)
        try journal.refresh(archive)
        #expect(journal.completed.count == (supported ? 1 : 0))
    }

    @Test func limitsAndSymlinksCannotBypassStreamingReader() throws {
        guard supported else { return }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "rollout-test.jsonl.zst")
        let payload = String(repeating: "A", count: 100_000)
        try frame(payload).write(to: file)
        let stamp = try Stamp(file)
        var sizes: [Int] = []
        try ArchiveReader.read(file, stamp: stamp) { sizes.append($0.count) }
        #expect(sizes.count >= 2 && sizes.reduce(0, +) == payload.utf8.count)
        #expect(throws: ArchiveReader.Failure.limit) {
            try ArchiveReader.read(file, stamp: stamp, limit: 1000) { _ in }
        }
        let link = dir.appending(path: "rollout-link.jsonl.zst")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: ArchiveReader.Failure.invalid) {
            try ArchiveReader.read(link, stamp: stamp) { _ in }
        }
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: (32 << 20) + 1)
        try handle.close()
        #expect(throws: ArchiveReader.Failure.limit) {
            try ArchiveReader.read(file, stamp: Stamp(file)) { _ in }
        }
    }

    @Test func cancellationStopsBeforeReadingAnyFile() async {
        let result = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try ArchiveReader.read(URL(fileURLWithPath: "/dev/null"), stamp: Stamp(URL(fileURLWithPath: "/dev/null"))) { _ in }
            } catch is CancellationError { return true }
            catch { return false }
            return false
        }.value
        #expect(result)
    }
}
