import Foundation

struct CompletedTurn: Sendable {
    let id: String
    let start: Date
    let model: String
    let effort: String
    let speed: Double?
    let firstToken: Double?
}

struct PerformanceJournal {
    private(set) var sessionID: String?
    private(set) var model: String?
    private(set) var effort: String?
    private(set) var turnNumber = 0
    private(set) var completed: [CompletedTurn] = []

    private var stamp: Stamp?
    private var offset: UInt64 = 0
    private var fence: Int?
    private var turn: Turn?
    private var lastID: String?
    private var contextID: String?
    private var meter = UsageMeter()

    private struct Turn {
        let id: String
        let start: Date
        var rates: [Double] = []
        var lastRateAt: Date?
        var toolDepth = 0
        var toolStart: Date?
        var crossedWait = false

        mutating func tool(_ type: String, at time: Date) {
            if type.hasSuffix("_output") {
                guard toolDepth > 0, let toolStart else { crossedWait = true; return }
                toolDepth -= 1
                // Calls returning within the meter's shortest interval are effectively
                // instantaneous. Exclude slower spans, including concurrent calls.
                if time.timeIntervalSince(toolStart) >= 0.5 { crossedWait = true }
            } else {
                if toolDepth == 0 { toolStart = time }
                toolDepth += 1
            }
        }

        mutating func sample(_ snapshot: MeterSnapshot, at time: Date) {
            guard snapshot.rateKind == .recent, snapshot.lastRateAt == time, lastRateAt != time,
                  let rate = snapshot.outputRate, rate > 0, rate.isFinite,
                  let latest = snapshot.history.last, latest.outputRate > 0 else { return }
            lastRateAt = time
            rates.append(rate)
        }
    }

    init() {}

    mutating func refresh(_ url: URL) throws {
        let next = try Stamp(url)
        guard next != stamp else { return }
        if url.pathExtension == "zst" {
            self = Self()
            var position: UInt64 = 0
            var row = Row()
            let decoder = JSONDecoder()
            do {
                try ArchiveReader.read(url, stamp: next) { block in
                    if offset == 0 || sessionID != nil {
                        scan(block, at: position, row: &row, decoder: decoder)
                    }
                    position += UInt64(block.count)
                }
            } catch is CancellationError {
                self = Self()
                throw CancellationError()
            } catch {
                // Discard even fully decoded turns on a late checksum failure.
                self = Self()
            }
            stamp = next // Cache failed archives too, until the file changes.
            return
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        if let stamp {
            let grew = stamp.inode == next.inode && next.size > stamp.size
            if try !grew || Self.fingerprint(file, at: stamp.size) != fence {
                self = Self()
            }
        }

        // Start at the last newline. Incomplete text never needs to survive a refresh.
        try file.seek(toOffset: offset)
        var position = offset
        var row = Row()
        let decoder = JSONDecoder()
        while position < next.size, offset == 0 || sessionID != nil {
            try Task.checkCancellation()
            let limit = min(next.size - position, position == 0 ? 32_768 : 1_048_576)
            // Release Foundation's temporary objects at each block boundary, even
            // during a cold scan of a very large file on a long-lived worker.
            let count = try autoreleasepool {
                guard let data = try file.read(upToCount: Int(limit)), !data.isEmpty else { return 0 }
                scan(data, at: position, row: &row, decoder: decoder)
                return data.count
            }
            guard count > 0 else { break }
            position += UInt64(count)
        }
        fence = try Self.fingerprint(file, at: next.size)
        stamp = next
    }

    private mutating func scan(_ data: Data, at position: UInt64, row: inout Row, decoder: JSONDecoder) {
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            var cursor = 0
            while let newline = memchr(base + cursor, 10, buffer.count - cursor) {
                let end = base.distance(to: UnsafeRawPointer(newline))
                if let line = row.finish(with: data[cursor..<end]) {
                    consume(line, decoder: decoder)
                }
                cursor = end + 1
                offset = position + UInt64(cursor)
                guard sessionID != nil else { return }
            }
            if cursor < data.count { row.append(data[cursor...]) }
        }
    }

    // Detect a truncate-and-rewrite even when the inode survives and the file grows.
    private static func fingerprint(_ file: FileHandle, at size: UInt64) throws -> Int? {
        let count = min(size, 128)
        guard count > 0 else { return nil }
        try file.seek(toOffset: size - count)
        return try file.read(upToCount: Int(count))?.hashValue
    }

    private mutating func consume(_ line: Data, decoder: JSONDecoder) {
        if sessionID == nil {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "session_meta",
                  let meta = object["payload"] as? [String: Any],
                  let id = meta["id"] as? String, !id.isEmpty,
                  (meta["source"] as? [String: Any])?["subagent"] == nil,
                  meta["source"] as? String != "subagent",
                  meta["thread_source"] as? String != "subagent",
                  (meta["agent_path"] as? String)?.hasPrefix("/root/") != true else { return }
            sessionID = id.lowercased()
            return
        }
        let head = line.prefix(384)
        if head.range(of: Row.response) != nil {
            guard turn != nil, head.range(of: Row.call) != nil,
                  let marker = Row.tools.first(where: { head.range(of: $0) != nil }),
                  let match = head.range(of: marker) else { return }
            // The rollout puts payload.type before arguments, encrypted data and tool
            // output. Close just these objects, avoiding a decode of the entire body.
            let header = head[..<match.upperBound] + Data("}}".utf8)
            guard let record = (try? decoder.decode(UsageRecord.self, from: header)) ??
                    (try? decoder.decode(UsageRecord.self, from: line)),
                  record.type == "response_item", let time = UsageMeter.timestamp(record.timestamp),
                  Row.toolNames.contains(record.payload.type) else { return }
            turn?.tool(record.payload.type, at: time)
            return
        }
        if head.range(of: Row.context) != nil {
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == "turn_context",
                  let fields = object["payload"] as? [String: Any] else { return }
            let id = fields["turn_id"] as? String
            if let id, let turn, turn.id != id { return }
            contextID = id
            model = fields["model"] as? String
            effort = fields["effort"] as? String
            return
        }
        guard head.range(of: Row.event) != nil,
              Row.trackedEvents.contains(where: { head.range(of: $0) != nil }),
              let record = try? decoder.decode(UsageRecord.self, from: line),
              record.type == "event_msg",
              let date = UsageMeter.timestamp(record.timestamp) else { return }
        let id = record.payload.turn_id
        switch record.payload.type {
        case "task_started", "turn_started":
            guard let id, !id.isEmpty, lastID != id else { return }
            turn = Turn(id: id, start: date)
            lastID = id
            turnNumber += 1
            if contextID != id { model = nil; effort = nil }
        case "task_complete", "turn_completed", "turn_aborted":
            guard let current = turn, id == nil || id == current.id, date >= current.start else { return }
            turn = nil
            if record.payload.type != "turn_aborted" {
                let seconds = record.payload.time_to_first_token_ms.flatMap { $0 >= 0 && $0.isFinite ? $0 / 1000 : nil }
                completed.append(CompletedTurn(id: current.id, start: current.start,
                                               model: model ?? "", effort: effort ?? "",
                                               speed: median(current.rates), firstToken: seconds))
            }
        case "token_count":
            guard record.payload.info?.total_token_usage?.valid == true else { return }
            if turn?.crossedWait == true || (turn?.toolDepth ?? 0) > 0 {
                // Re-anchor on this count so the rolling window cannot leak a wait
                // into either of the next two otherwise clean measurements.
                meter = UsageMeter()
                turn?.crossedWait = false
            }
            meter.ingest(record, at: date)
            turn?.sample(meter.snapshot(at: date), at: date)
            return
        default:
            return
        }
        meter.ingest(record, at: date)
    }

    /// Keep the common case as a slice of the read buffer. Only rows spanning
    /// blocks need a copy. Skip oversized unrelated data and compact long messages.
    private struct Row {
        static let context = Data("\"turn_context\"".utf8)
        static let event = Data("\"event_msg\"".utf8)
        static let response = Data("\"response_item\"".utf8)
        static let call = Data("_call".utf8)
        static let trackedEvents = ["token_count", "task_started", "task_complete", "turn_started",
                                    "turn_aborted", "turn_completed"].map { Data("\"\($0)\"".utf8) }
        static let toolNames = ["function_call", "function_call_output", "custom_tool_call", "custom_tool_call_output",
                                "local_shell_call", "local_shell_call_output", "tool_search_call", "tool_search_call_output"]
        static let tools = toolNames.map { Data("\"\($0)\"".utf8) }
        private static let retained = [context, Data("\"session_meta\"".utf8), Data("\"task_complete\"".utf8),
                                       Data("\"turn_completed\"".utf8)]
        private var prefix = Data()
        private var compact: CompactRecord?
        private var isSkipping = false

        mutating func append(_ part: Data) {
            guard !isSkipping else { return }
            if compact == nil && prefix.count + part.count <= 256 * 1024 {
                prefix.append(part)
            } else {
                if compact == nil {
                    let head = prefix.prefix(384) + part.prefix(max(0, 384 - prefix.count))
                    guard Self.retained.contains(where: { head.range(of: $0) != nil }) else {
                        prefix = head
                        isSkipping = true
                        return
                    }
                    compact = CompactRecord()
                    compact?.append(prefix)
                    prefix = Data()
                }
                compact?.append(part)
            }
        }

        mutating func finish(with part: Data) -> Data? {
            if prefix.isEmpty, compact == nil, !isSkipping, part.count <= 256 * 1024 { return part }
            defer { self = Row() }
            append(part)
            if isSkipping { return prefix.range(of: Self.response) != nil ? prefix : nil }
            if let compact { return compact.result }
            return prefix
        }
    }
}
