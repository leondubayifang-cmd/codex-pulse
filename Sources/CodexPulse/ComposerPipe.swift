import Darwin
import Foundation
import PulseCore

/// One private, anonymous connection to the desktop started by this process.
/// No addresses, commands or script paths are accepted from preferences or files.
final class ComposerPipe {
    private let output: Int32
    private let input: Int32
    private var sequence = 0
    private var received = Data()
    private var deadline = ContinuousClock.now
    private static let frameLimit = 1 << 20
    private(set) var ended = false

    init(output: Int32, input: Int32) {
        self.output = output
        self.input = input
    }

    deinit {
        // Other copies in the lifetime guard must not be shut down.
        close(output)
        close(input)
    }

    func begin() { deadline = .now.advanced(by: .milliseconds(800)) }

    private func wait(_ fd: Int32, _ events: Int32) throws {
        var item = pollfd(fd: fd, events: Int16(events), revents: 0)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero, !ended else { throw ComposerIssue.unavailable }
            let ms = max(1, remaining.components.attoseconds / 1_000_000_000_000_000)
            let ready = Darwin.poll(&item, 1, Int32(ms))
            if ready < 0 && errno == EINTR { continue }
            if ready > 0 && item.revents & Int16(events) != 0 { return }
            if ready != 0 { ended = true }
            throw ComposerIssue.unavailable
        }
    }

    private func writeFrame(_ data: Data) throws {
        var offset = 0
        do {
            try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let base = bytes.baseAddress else { throw ComposerIssue.unavailable }
                while offset < bytes.count {
                    try wait(output, POLLOUT)
                    let n = send(output, base.advanced(by: offset), bytes.count - offset, MSG_DONTWAIT)
                    if n < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                    guard n > 0 else { ended = true; throw ComposerIssue.unavailable }
                    offset += n
                }
            }
        } catch {
            // A partial frame cannot safely be followed by another request.
            if offset > 0 { ended = true }
            throw error
        }
    }

    private func readFrame() throws -> Data {
        while true {
            if let end = received.firstIndex(of: 0) {
                let frame = Data(received[..<end])
                received.removeSubrange(...end)
                return frame
            }
            guard received.count < Self.frameLimit else { ended = true; throw ComposerIssue.unavailable }
            try wait(input, POLLIN)
            var block = Data(count: min(32768, Self.frameLimit - received.count))
            let n = block.withUnsafeMutableBytes { recv(input, $0.baseAddress, $0.count, MSG_DONTWAIT) }
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0 else { ended = true; throw ComposerIssue.unavailable }
            received.append(block.prefix(n))
        }
    }

    enum Operation: String {
        case pages = "Target.getTargets"
        case attach = "Target.attachToTarget"
        case detach = "Target.detachFromTarget"
        case display = "Runtime.evaluate"
    }

    /// Each exchange is serialized by ComposerBridge. Ignore unsolicited events
    /// and delayed replies, and never print a payload containing window titles.
    func call(_ method: Operation, _ params: [String: Any] = [:], session: String? = nil) throws -> [String: Any] {
        sequence += 1
        var command: [String: Any] = ["id": sequence, "method": method.rawValue, "params": params]
        if let session { command["sessionId"] = session }
        var bytes = try JSONSerialization.data(withJSONObject: command)
        bytes.append(0)
        try writeFrame(bytes)
        while ContinuousClock.now < deadline {
            let frame = try readFrame()
            guard let reply = try JSONSerialization.jsonObject(with: frame) as? [String: Any],
                  reply["id"] as? Int == sequence, reply["sessionId"] as? String == session else { continue }
            guard let result = reply["result"] as? [String: Any] else { throw ComposerIssue.unavailable }
            return result
        }
        throw ComposerIssue.unavailable
    }
}
