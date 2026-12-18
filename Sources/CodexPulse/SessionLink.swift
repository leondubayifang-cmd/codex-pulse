import Darwin
import Foundation
import PulseCore
import PulseLaunch

// The session process is the only reader of the desktop pipe. A reconnected
// menu can request typed display operations only, never a script or descriptor.
private enum DisplayRequest: Codable {
    case hello
    case prepare
    case paint(InlineMetrics?)
    case clear
}

private struct DisplayReply: Codable {
    let pid: pid_t
    var title: String?
    var issue: ComposerIssue?
}

private enum DisplayChannel {
    private static let maximum = 32_768

    static func sendValue(_ value: some Encodable, to fd: Int32) throws {
        let payload = try JSONEncoder().encode(value)
        guard payload.count <= maximum else { throw ComposerIssue.unavailable }
        var size = UInt32(payload.count).bigEndian
        var frame = withUnsafeBytes(of: &size) { Data($0) }
        frame.append(payload)
        try frame.withUnsafeBytes { ptr in
            var offset = 0
            while offset < ptr.count {
                let n = send(fd, ptr.baseAddress!.advanced(by: offset), ptr.count - offset, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { throw ComposerIssue.unavailable }
                offset += n
            }
        }
    }

    static func receive<T: Decodable>(_ type: T.Type, from fd: Int32) throws -> T {
        func read(_ count: Int) throws -> Data {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes { ptr in
                var offset = 0
                while offset < count {
                    let n = recv(fd, ptr.baseAddress!.advanced(by: offset), count - offset, 0)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { throw ComposerIssue.unavailable }
                    offset += n
                }
            }
            return data
        }
        let size = try read(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...maximum).contains(size) else { throw ComposerIssue.unavailable }
        return try JSONDecoder().decode(type, from: read(size))
    }
}

/// This mode has no NSApplication, menu item, launch command or journal access.
/// It only exists between an explicit launch and the end of that desktop process.
enum SessionWorker {
    static func serve(pid: pid_t, scriptURL: URL? = Bundle.main.url(forResource: "Composer", withExtension: "js")) async {
        guard pid > 1, getppid() > 1, kill(pid, 0) == 0, let scriptURL else { return }
        let listener = pulse_link_listen(pid)
        guard listener >= 0 else { return }
        defer { pulse_link_cleanup(listener, pid) }
        guard pulse_session_ready() == 1 else { return }
        let bridge = ComposerBridge(scriptURL: scriptURL, pipe: ComposerPipe(output: 3, input: 4))
        var client: Int32 = -1
        defer { if client >= 0 { close(client) } }
        while kill(pid, 0) == 0 {
            // One menu owns a session at a time. An exited client is cleaned up
            // before accepting another. No desktop read happens while idle.
            var item = pollfd(fd: client < 0 ? listener : client, events: Int16(POLLIN), revents: 0)
            let n = Darwin.poll(&item, 1, 1000)
            if n < 0, errno != EINTR { break }
            if n <= 0 { continue }
            if client < 0 {
                guard item.revents & Int16(POLLIN) != 0 else { break }
                client = pulse_link_accept(listener)
                continue
            }
            do {
                let request = try DisplayChannel.receive(DisplayRequest.self, from: client)
                var reply = DisplayReply(pid: pid)
                switch request {
                case .hello: break
                case .prepare:
                    switch await bridge.prepare(enabled: true) {
                    case .failure(let issue): reply.issue = issue
                    case .success(let title): reply.title = title.utf8.count <= 4096 ? title : ""
                    }
                case .paint(let metrics): reply.issue = await bridge.render(metrics)
                case .clear: await bridge.disconnect()
                }
                try DisplayChannel.sendValue(reply, to: client)
            } catch {
                close(client)
                client = -1
                await bridge.disconnect()
            }
        }
        await bridge.hostExited()
    }
}

/// Serialized on a separate actor so reconnects never block the menu.
actor SessionClient {
    private var client: Int32 = -1
    private var host: pid_t?
    private var direct: ComposerBridge?
    private var local: LocalComposer?
    var reusingLocal: Bool { local != nil }
    private var managed = false

    deinit { if client >= 0 { close(client) } }

    // Only after the user explicitly approved a desktop launch. If local
    // session hosting is unavailable, retain the original anonymous pipe.
    func connect(pid: pid_t, output: Int32, input: Int32) {
        closeClient()
        host = pid
        direct = nil
        local = nil
        if let path = Bundle.main.executableURL?.path,
           pulse_session_start(path, pid, output, input) == 0 {
            managed = true
            close(output)
            close(input)
        } else {
            managed = false
            direct = ComposerBridge(pipe: ComposerPipe(output: output, input: input))
        }
    }

    /// Prefer an existing verified loopback connection. Otherwise only a peer
    /// from this build holding the original private pipe can restore a link.
    /// Neither path can start, stop or change how the desktop is launched.
    func resume(pid: pid_t) -> Bool {
        guard host == nil, pid > 1 else { return false }
        host = pid
        if let existing = LocalComposer.verified(pid: pid) {
            // Automatic reuse needs the same signed resources as a manual launch.
            guard DesktopLaunch.bundledGuard() != nil else {
                host = nil
                return false
            }
            local = existing
            managed = false
            return true
        }
        managed = true
        guard let hello = exchange(.hello), hello.pid == pid, hello.issue == nil else {
            closeClient()
            managed = false
            host = nil
            return false
        }
        return true
    }

    private func closeClient() {
        if client >= 0 { close(client) }
        client = -1
    }

    private func exchange(_ request: DisplayRequest) -> DisplayReply? {
        guard managed, let host else { return nil }
        if client < 0 {
            client = pulse_link_connect(host)
            if client < 0 {
                // This session cannot be recreated by retrying if its owner
                // has exited or no longer matches this build.
                if errno == ENOENT || errno == ECONNREFUSED || errno == EACCES {
                    return DisplayReply(pid: host, issue: .sessionEnded)
                }
                return nil
            }
        }
        do {
            try DisplayChannel.sendValue(request, to: client)
            let reply = try DisplayChannel.receive(DisplayReply.self, from: client)
            guard reply.pid == host else { throw ComposerIssue.unavailable }
            return reply
        } catch {
            closeClient()
            return nil
        }
    }

    func prepare() async -> Result<String, ComposerIssue> {
        if let local { return await local.prepare() }
        if let direct { return await direct.prepare(enabled: true) }
        guard let reply = exchange(.prepare) else { return .failure(.unavailable) }
        if let issue = reply.issue { return .failure(issue) }
        guard let title = reply.title else { return .failure(.noPage) }
        return .success(title)
    }

    @discardableResult
    func render(_ metrics: InlineMetrics?) async -> ComposerIssue? {
        if let local { return await local.render(metrics) }
        if let direct { return await direct.render(metrics) }
        guard let reply = exchange(.paint(metrics)) else { return .unavailable }
        return reply.issue
    }

    func disconnect() async {
        if let local { await local.disconnect() }
        if let direct { await direct.disconnect() }
        if client >= 0 { _ = exchange(.clear) }
        closeClient()
    }

    func hostExited(_ pid: pid_t) {
        guard host == pid else { return }
        closeClient()
        direct = nil
        local = nil
        host = nil
        managed = false
    }
}
