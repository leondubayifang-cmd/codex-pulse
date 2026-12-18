import Foundation

public struct PulseSession: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let modified: Date
}

public enum SessionSelectionSource: Sendable, Equatable {
    case window, recent, locked, none
}

public struct SessionReading: Sendable {
    public let selectionSource: SessionSelectionSource
    public let quotas: [QuotaWindow]
    public let isRecoveringTurn: Bool
    public let sessions: [PulseSession]
    public let selected: PulseSession?
    public let snapshot: MeterSnapshot
    public let errorMessage: String?
}

struct Stamp: Equatable {
    let inode: UInt64
    let size: UInt64
    let modified: Date

    init(_ url: URL) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        modified = attrs[.modificationDate] as? Date ?? .distantPast
    }
}

private struct MainJournal {
    let id: String
    let url: URL
    let fallback: String
    var stamp: Stamp
}

private let chunkSize = 2 * 1024 * 1024

private let lineLimit = 256 * 1024
private let eventMarker = Data("\"event_msg\"".utf8)
private let usageMarker = Data("\"token_count\"".utf8)
private let startMarkers = ["\"task_started\"", "\"turn_started\""].map { Data($0.utf8) }
private func isEvent(_ line: Data) -> Bool { line.range(of: eventMarker) != nil }

/// A completion can contain megabytes of assistant text before the latency field.
/// Shorten long JSON strings to empty strings while structurally respecting escapes.
/// Numbers, field names, and normal-sized IDs/status strings survive unchanged.
struct CompactRecord {
    private(set) var data = Data()
    private var openQuote: Int?
    private var escaped = false
    private var omitting = false
    private var discarded = false
    var result: Data? { !discarded && openQuote == nil ? data : nil }

    mutating func append(_ slice: Data.SubSequence) {
        guard !discarded else { return }
        slice.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for byte in bytes {
                if let opening = openQuote {
                    let closes = byte == 34 && !escaped
                    if !omitting {
                        data.append(byte)
                        if data.count - opening > 1024 {
                            data.removeSubrange((opening + 1)..<data.count)
                            omitting = true
                        }
                    }
                    if closes {
                        if omitting { data.append(34) }
                        openQuote = nil
                        omitting = false
                    }
                    escaped = !escaped && byte == 92
                } else {
                    if byte == 34 {
                        openQuote = data.count
                        escaped = false
                    }
                    data.append(byte)
                }
                if data.count > lineLimit {
                    discarded = true
                    data.removeAll()
                    return
                }
            }
        }
    }
}

/// Delivers only complete newline-terminated records. Typical small rows pass
/// unchanged. Giant transcripts or tool output have bounded retained memory.
private struct Lines {
    var partial = Data()
    var skipping = false
    var compact: CompactRecord?

    mutating func feed(_ data: Data, visit: (Data) -> Void) {
        var pos = data.startIndex
        while pos < data.endIndex {
            let end = data[pos...].firstIndex(of: 10)
            let stop = end ?? data.endIndex
            if !skipping {
                let segment = data[pos..<stop]
                if compact == nil && partial.count + segment.count <= lineLimit {
                    partial.append(contentsOf: segment)
                } else {
                    if compact == nil {
                        compact = CompactRecord()
                        compact?.append(partial)
                        partial.removeAll()
                    }
                    compact?.append(segment)
                }
            }
            guard let end else { break }
            if !skipping {
                if let compact {
                    if let row = compact.result { visit(row) }
                } else if !partial.isEmpty { visit(partial) }
            }
            partial.removeAll(keepingCapacity: true)
            compact = nil
            skipping = false
            pos = end + 1
        }
    }
}

private struct JournalCursor {
    var offset: UInt64
    var fence = Data()
    var lines: Lines
    var meter = UsageMeter()

    init(at offset: UInt64 = 0, skipping: Bool = false) {
        self.offset = offset
        lines = Lines(skipping: skipping)
    }

    mutating func advance(_ file: FileHandle, through size: UInt64) throws {
        guard offset < size else { return }
        try file.seek(toOffset: offset)
        let count = Int(min(UInt64(chunkSize), size - offset))
        let bytes = try file.read(upToCount: count) ?? Data()
        lines.feed(bytes) { line in
            if isEvent(line) { meter.ingest(line) }
        }
        offset += UInt64(bytes.count)
        if !bytes.isEmpty { fence = Data((fence + bytes.suffix(64)).suffix(64)) }
    }
}

func startsInsideLine(_ file: FileHandle, at offset: UInt64) throws -> Bool {
    guard offset > 0 else { return false }
    try file.seek(toOffset: offset - 1)
    return try file.read(upToCount: 1)?.first != 10
}

/// Look for the last turn start and its preceding trustworthy cumulative counter.
/// The first suffix cursor remains live while older blocks are searched/replayed.
private struct TurnSearch {
    var end: UInt64
    var sawStart = false
    var newestUsage: UInt64?

    /// Returns the byte offset to replay, or nil while earlier blocks remain.
    mutating func step(_ file: FileHandle, size: UInt64, now: Date) throws -> UInt64? {
        let length = min(end, UInt64(chunkSize))
        let start = end - length
        let skipPartial = try startsInsideLine(file, at: start)
        try file.seek(toOffset: start)
        // Overlap lets a short start/count straddle a boundary; only assign a row
        // to the one block that contains its initial byte.
        let count = Int(min(size - start, length + UInt64(lineLimit)))
        let block = try file.read(upToCount: count) ?? Data()
        var pos = skipPartial ? block.firstIndex(of: 10).map { $0 + 1 } ?? block.endIndex : block.startIndex
        var anchors: [(offset: UInt64, isStart: Bool)] = []
        while pos < Int(length), let newline = block[pos...].firstIndex(of: 10) {
            defer { pos = newline + 1 }
            guard newline - pos <= lineLimit else { continue }
            let row = block[pos..<newline]
            guard isEvent(row) else { continue }
            if row.range(of: usageMarker) != nil {
                var check = UsageMeter()
                check.ingest(row)
                if check.snapshot(at: now).total != nil {
                    anchors.append((start + UInt64(pos), false))
                }
            } else if startMarkers.contains(where: { row.range(of: $0) != nil }),
                      let event = try? JSONSerialization.jsonObject(with: row) as? [String: Any],
                      event["type"] as? String == "event_msg",
                      let payload = event["payload"] as? [String: Any],
                      let tag = payload["type"] as? String, tag == "turn_started" || tag == "task_started" {
                anchors.append((start + UInt64(pos), true))
            }
        }
        end = start
        for anchor in anchors.reversed() {
            if anchor.isStart { sawStart = true }
            else {
                if newestUsage == nil { newestUsage = anchor.offset }
                if sawStart { return anchor.offset }
            }
        }
        if start == 0 { return sawStart ? 0 : newestUsage ?? 0 }
        return nil
    }
}

private struct JournalTail {
    let url: URL
    private var stamp: Stamp?
    private var initialOffset: UInt64 = 0
    private var live = JournalCursor()
    private var search: TurnSearch?
    private var replay: JournalCursor?

    var isRecoveringTurn: Bool { search != nil || replay != nil }

    init(url: URL) { self.url = url }

    mutating func poll(now: Date) throws -> MeterSnapshot {
        let next = try Stamp(url)
        if stamp == next && live.offset == next.size && search == nil && replay == nil {
            return live.meter.snapshot(at: now)
        }
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var reset = stamp == nil || stamp?.inode != next.inode || next.size < (stamp?.size ?? 0)
        if !reset, let stamp, stamp != next, !live.fence.isEmpty {
            try h.seek(toOffset: live.offset - UInt64(live.fence.count))
            reset = try h.read(upToCount: live.fence.count) != live.fence
        }
        if reset {
            self = JournalTail(url: url)
            if next.size > UInt64(chunkSize) {
                initialOffset = next.size - UInt64(chunkSize)
                live = JournalCursor(at: initialOffset, skipping: try startsInsideLine(h, at: initialOffset))
                search = TurnSearch(end: next.size)
            }
        }
        stamp = next
        try live.advance(h, through: next.size)
        if let anchor = try search?.step(h, size: next.size, now: now) {
            if anchor < initialOffset { replay = JournalCursor(at: anchor) }
            search = nil
        }
        if var restore = replay {
            try restore.advance(h, through: next.size)
            if restore.offset == next.size {
                live = restore
                replay = nil
            } else { replay = restore }
        }
        return live.offset == next.size ? live.meter.snapshot(at: now) : MeterSnapshot()
    }
}

public actor SessionStore {
    private let home: URL
    private let sessionsRoot: URL
    private var journals: [String: MainJournal] = [:]
    private var headerCache: [URL: (UInt64, String?)] = [:]
    private var titles: [String: String] = [:]
    private var indexStamp: Stamp?
    private var walk: [(URL, Int)] = []
    private var lastSweep = Date.distantPast
    private var lastDirectID: String?
    private var tail: JournalTail?
    private var quotaReader = QuotaReader()
    private let performances = PerformanceIndex()
    private var filesByDate: [URL: Date] = [:]
    private var catalogReady = false

    public init(home: URL) {
        self.home = home
        self.sessionsRoot = home.appendingPathComponent("sessions", isDirectory: true)
    }

    public func poll(lockedID: String?, now: Date, windowTitle: String? = nil) -> SessionReading {
        refreshTitles()
        let matches = titles.filter { $0.value == windowTitle }
        let match = matches.count == 1 ? matches.keys.first : nil
        let preferred = lockedID?.lowercased() ?? match
        do {
            if walk.isEmpty && (now.timeIntervalSince(lastSweep) >= 5 || now < lastSweep) {
                lastSweep = now
                walk = [(sessionsRoot, 0)]
            }
            try advanceCatalog(keeping: preferred)
            if walk.isEmpty { catalogReady = true }
            if let preferred, journals[preferred] == nil, lastDirectID != preferred {
                findByCreationDate(preferred)
            }
            lastDirectID = preferred
            quotaReader.poll()
        } catch {
            return reading(selected: nil, error: pulseText("暂时无法读取本机会话目录", "Unable to read the local sessions directory"))
        }

        // A locked or previously indexed file may have been removed between scans.
        let ordered = journals.values.sorted { $0.stamp.modified > $1.stamp.modified }
        let selected: MainJournal?
        if let preferred {
            selected = journals[preferred]
        } else if !matches.isEmpty {
            // An archived chat can still share the active window title. Do not
            // let an unrelated background task replace the visible readings.
            selected = ordered.first { matches[$0.id] != nil }
        } else {
            selected = ordered.first
        }
        guard let selected else {
            tail = nil
            return reading(selected: nil, error: lockedID == nil ? nil : pulseText("锁定的会话当前不可用", "Pinned session unavailable"))
        }
        if tail?.url != selected.url { tail = JournalTail(url: selected.url) }
        do {
            let snapshot = try tail?.poll(now: now)
            let source: SessionSelectionSource = if lockedID != nil { .locked } else if match != nil { .window } else { .recent }
            return reading(selected: selected, snapshot: snapshot, source: source)
        } catch {
            if !FileManager.default.fileExists(atPath: selected.url.path) {
                journals.removeValue(forKey: selected.id)
                headerCache.removeValue(forKey: selected.url)
            }
            tail = nil
            return reading(selected: nil, error: pulseText("暂时无法读取会话用量", "Unable to read session usage"))
        }
    }

    public func performanceReport(for sessionID: String, now: Date) async -> PerformanceReport {
        guard catalogReady, let file = journals[sessionID]?.url else { return .pending }
        return await performances.report(for: file, candidates: filesByDate, now: now)
    }

    private func reading(selected: MainJournal?, snapshot: MeterSnapshot? = nil, source: SessionSelectionSource = .none,
                         error: String? = nil) -> SessionReading {
        func display(_ j: MainJournal) -> PulseSession {
            PulseSession(id: j.id, title: titles[j.id] ?? j.fallback, modified: j.stamp.modified)
        }
        var list: [PulseSession] = journals.values.map { display($0) }
        list.sort {
            $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified
        }
        return SessionReading(selectionSource: source, quotas: quotaReader.windows,
                              isRecoveringTurn: selected != nil && tail?.isRecoveringTurn == true,
                              sessions: list, selected: selected.map(display),
                              snapshot: snapshot ?? MeterSnapshot(), errorMessage: error)
    }

    private func refreshTitles() {
        let url = home.appendingPathComponent("session_index.jsonl")
        guard let next = try? Stamp(url) else { titles.removeAll(); indexStamp = nil; return }
        guard next != indexStamp, let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        let length = min(next.size, UInt64(4 * 1024 * 1024))
        let start = next.size - length
        do {
            try file.seek(toOffset: start)
            let data = try file.read(upToCount: Int(length)) ?? Data()
            var lines = Lines(skipping: start > 0)
            var names: [String: String] = [:]
            lines.feed(data) { line in
                guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      let id = row["id"] as? String, let title = row["thread_name"] as? String,
                      !title.isEmpty else { return }
                names[id.lowercased()] = title
            }
            titles = names
            indexStamp = next
        } catch { return }
    }

    /// Newest creation folders first. An incremental sweep also finds resumed
    /// journals written in old folders without scanning all history every tick.
    private func advanceCatalog(keeping preferred: String?) throws {
        var budget = 256
        while budget > 0, let (url, level) = walk.popLast() {
            budget -= 1
            if level == 4 { consider(url, keeping: preferred); continue }
            do {
                let children = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                          options: [.skipsHiddenFiles])
                let sorted = children.filter {
                    level == 3 ? $0.lastPathComponent.hasPrefix("rollout-") &&
                        ($0.pathExtension == "jsonl" || $0.lastPathComponent.hasSuffix(".jsonl.zst")) :
                        $0.lastPathComponent.allSatisfy(\.isNumber)
                }.sorted { $0.lastPathComponent < $1.lastPathComponent }
                walk.append(contentsOf: sorted.map { ($0, level + 1) })
            } catch where level > 0 { continue }
        }
    }

    private func findByCreationDate(_ id: String) {
        guard UUID(uuidString: id) != nil, id.dropFirst(14).first == "7",
              let ms = UInt64(id.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else { return }
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy/MM/dd"
        for shift in [0, -86400, 86400] {
            let day = sessionsRoot.appendingPathComponent(formatter.string(from: date.addingTimeInterval(Double(shift))))
            let files = (try? FileManager.default.contentsOfDirectory(at: day, includingPropertiesForKeys: nil)) ?? []
            for url in files where url.lastPathComponent.lowercased().contains(id) && url.pathExtension == "jsonl" {
                consider(url, keeping: id)
            }
        }
    }

    private func consider(_ url: URL, keeping preferred: String?) {
        guard let stamp = try? Stamp(url) else { return }
        // Use modification dates here, not the creation folder. Older chats can be resumed today.
        if url.pathExtension == "zst" {
            // Archives feed only the historical index, never the live or quota readers.
            let original = url.deletingPathExtension()
            if !FileManager.default.fileExists(atPath: original.path) {
                filesByDate[original] = nil
                filesByDate[url] = stamp.modified
            }
            return
        }
        filesByDate[url.appendingPathExtension("zst")] = nil
        filesByDate[url] = stamp.modified
        quotaReader.note(url, stamp: stamp)
        if let (inode, knownID) = headerCache[url], inode == stamp.inode {
            guard let knownID else { return }
            if var known = journals[knownID], known.url == url {
                known.stamp = stamp
                journals[knownID] = known
                return
            }
        }
        // Keep recent main sessions and the user's selected older session.
        let capacity = 60
        let oldest = journals.count >= capacity ? journals.values.filter { $0.id != preferred }.min {
            $0.stamp.modified < $1.stamp.modified
        } : nil
        let preferredFile = preferred.map { url.lastPathComponent.lowercased().contains($0) } ?? false
        if let oldest, stamp.modified < oldest.stamp.modified, !preferredFile { return }
        guard let meta = Self.header(url) else { return } // May still be written.
        if headerCache.count >= 4096 { headerCache.removeAll(keepingCapacity: true) }
        guard let id = meta["id"] as? String else { return }
        let source = meta["source"] as? [String: Any]
        let agentPath = meta["agent_path"] as? String
        let child = source?["subagent"] != nil || meta["thread_source"] as? String == "subagent" ||
            meta["source"] as? String == "subagent" || (agentPath?.hasPrefix("/root/") ?? false)
        let key = id.lowercased()
        headerCache[url] = (stamp.inode, child ? nil : key)
        guard !child else { return }
        if let previous = journals[key], previous.url != url, previous.stamp.modified > stamp.modified { return }
        if journals[key] == nil, let oldest { journals.removeValue(forKey: oldest.id) }
        let project = (meta["cwd"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let fallback = "\(project.isEmpty ? pulseText("本地会话", "Local session") : project) · \(id.suffix(8))"
        journals[key] = MainJournal(id: key, url: url, fallback: fallback, stamp: stamp)
    }

    private static func header(_ url: URL) -> [String: Any]? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var buffer = Data()
        while buffer.count < 2 * 1024 * 1024 {
            guard let data = try? h.read(upToCount: 32 * 1024), !data.isEmpty else { return nil }
            if let end = data.firstIndex(of: 10) {
                buffer.append(contentsOf: data[..<end])
                guard let object = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any],
                      object["type"] as? String == "session_meta" else { return nil }
                return object["payload"] as? [String: Any]
            }
            buffer.append(data)
        }
        return nil
    }
}
