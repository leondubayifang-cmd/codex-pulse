import Foundation

public struct QuotaWindow: Equatable, Sendable {
    public let windowMinutes: Int
    public let usedPercent: Double
    public let resetsAt: Date?
    public let reportedAt: Date

    public init(windowMinutes: Int, usedPercent: Double, resetsAt: Date?, reportedAt: Date) {
        self.windowMinutes = windowMinutes
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.reportedAt = reportedAt
    }

    public enum Freshness: Equatable, Sendable {
        case current, stale, expired, clockSkew
    }

    public func freshness(at date: Date) -> Freshness {
        if isExpired(at: date) { return .expired }
        let age = date.timeIntervalSince(reportedAt)
        if age < -60 { return .clockSkew }
        return age >= 15 * 60 ? .stale : .current
    }

    public func isExpired(at date: Date) -> Bool { resetsAt.map { $0 <= date } ?? false }
}

private struct QuotaEvent: Decodable {
    struct Window: Decodable {
        let window_minutes: Int
        let used_percent: Double
        let resets_at: Double?
    }

    struct Limits: Decodable {
        let limit_id: String
        let primary: Window?
        let secondary: Window?

        private enum CodingKeys: String, CodingKey { case limit_id, primary, secondary }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            limit_id = try fields.decode(String.self, forKey: .limit_id)
            primary = try? fields.decode(Window.self, forKey: .primary)
            secondary = try? fields.decode(Window.self, forKey: .secondary)
        }
    }

    struct Payload: Decodable {
        let type: String
        let rate_limits: Limits?
    }

    let type: String
    let payload: Payload
    let timestamp: String
}

private struct QuotaReport {
    let time: Date
    let windows: [QuotaWindow]

    init?(_ row: Data) {
        guard let event = try? JSONDecoder().decode(QuotaEvent.self, from: row),
              event.type == "event_msg", event.payload.type == "token_count",
              let limits = event.payload.rate_limits, limits.limit_id == "codex",
              let time = (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(event.timestamp))
                      ?? (try? Date.ISO8601FormatStyle().parse(event.timestamp)) else { return nil }
        var result: [QuotaWindow] = []
        for slot in [limits.primary, limits.secondary].compactMap({ $0 }) {
            guard slot.window_minutes > 0, (0...100).contains(slot.used_percent),
                  !result.contains(where: { $0.windowMinutes == slot.window_minutes }) else { continue }
            let reset = slot.resets_at.flatMap { $0 > 0 && $0.isFinite ? Date(timeIntervalSince1970: $0) : nil }
            result.append(QuotaWindow(windowMinutes: slot.window_minutes, usedPercent: slot.used_percent,
                                      resetsAt: reset, reportedAt: time))
        }
        // Null rate data contains no observation. Retain the last reported windows.
        guard !result.isEmpty else { return nil }
        self.time = time
        windows = result.sorted { $0.windowMinutes < $1.windowMinutes }
    }
}

/// Lives inside SessionStore's actor. The source is account-wide within this
/// CODEX_HOME, including subagent and other main journals; no chat contents are retained.
struct QuotaReader {
    private struct Scan {
        var stamp: Stamp
        var end: UInt64
        var floor: UInt64
        var pending: Bool { end > floor }
        var searched: UInt64 { stamp.size - end }
    }

    private static let block: UInt64 = 128 * 1024
    private static let maxLine: UInt64 = 32 * 1024
    private static let lookback: UInt64 = 8 * 1024 * 1024
    private let marker = Data("\"rate_limits\"".utf8)
    private var files: [URL: Scan] = [:]
    private var latest: QuotaReport?
    var windows: [QuotaWindow] { latest?.windows ?? [] }

    mutating func note(_ url: URL, stamp: Stamp) {
        let old = files[url]
        guard stamp != old?.stamp else { return }
        if old == nil, files.count >= 128,
           let oldest = files.min(by: { $0.value.stamp.modified < $1.value.stamp.modified }) {
            guard oldest.value.stamp.modified <= stamp.modified else { return }
            files.removeValue(forKey: oldest.key)
        }
        var floor = stamp.size - min(stamp.size, Self.lookback)
        if let old, old.stamp.inode == stamp.inode, old.stamp.size < stamp.size {
            let tail = old.stamp.size - min(Self.maxLine, old.stamp.size)
            floor = max(floor, old.pending ? min(old.floor, tail) : tail)
        }
        files[url] = Scan(stamp: stamp, end: stamp.size, floor: floor)
    }

    mutating func poll() {
        // Discover appends between catalog sweeps without stat-ing the whole archive.
        let recent = files.sorted { $0.value.stamp.modified > $1.value.stamp.modified }.prefix(8)
        for (url, _) in recent {
            if let stamp = try? Stamp(url) { note(url, stamp: stamp) }
            else { files.removeValue(forKey: url) }
        }
        let pending = files.filter { $0.value.pending }.sorted {
            if $0.value.searched != $1.value.searched { return $0.value.searched < $1.value.searched }
            if $0.value.stamp.modified != $1.value.stamp.modified { return $0.value.stamp.modified > $1.value.stamp.modified }
            return $0.key.path < $1.key.path
        }
        // First sample recent tails. Go farther back incrementally only when a
        // quota is absent behind a large tool result and the file can still be newer.
        for (url, var scan) in pending.prefix(8) {
            if scan.searched > 0, let latest, scan.stamp.modified < latest.time {
                scan.end = scan.floor
            } else {
                do {
                    if let report = try scanBlock(url, scan: &scan) {
                        if latest.map({ report.time > $0.time }) ?? true { latest = report }
                        scan.end = scan.floor
                    }
                } catch { scan.end = scan.floor }
            }
            files[url] = scan
        }
    }

    private func scanBlock(_ url: URL, scan: inout Scan) throws -> QuotaReport? {
        let end = scan.end
        let length = min(Self.block, end - scan.floor)
        let start = end - length
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let skip = try startsInsideLine(file, at: start)
        try file.seek(toOffset: start)
        let readSize = Int(min(scan.stamp.size - start, length + Self.maxLine))
        let bytes = try file.read(upToCount: readSize) ?? Data()
        var pos = skip ? bytes.firstIndex(of: 10).map { $0 + 1 } ?? bytes.endIndex : bytes.startIndex
        var best: QuotaReport?
        while pos < Int(length), let newline = bytes[pos...].firstIndex(of: 10) {
            defer { pos = newline + 1 }
            guard newline - pos <= Self.maxLine else { continue }
            let row = bytes[pos..<newline]
            guard row.range(of: marker) != nil, let report = QuotaReport(row) else { continue }
            if best.map({ report.time >= $0.time }) ?? true { best = report }
        }
        scan.end = start
        return best
    }
}
