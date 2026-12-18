import Foundation
import PulseCore
import PulseLaunch

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Reuse the signed desktop's existing loopback listener. This path cannot start
/// an app, change launch arguments, open a listener or read another app's state.
actor LocalComposer {
    private let endpoint: LocalComposerEndpoint
    private let script: String?
    private let discovery: URLSession
    private let transport: URLSession
    private var sockets: [URL: URLSessionWebSocketTask] = [:]
    private var selected: URL?
    private var ownership = ComposerOwnership()
    private var sequence = 0

    static func verified(pid: pid_t) -> LocalComposer? {
        guard let endpoint = LocalComposerEndpoint(pid: pid, port: Int(pulse_desktop_port(pid))) else { return nil }
        return LocalComposer(endpoint: endpoint, scriptURL: Bundle.main.url(forResource: "Composer", withExtension: "js"))
    }

    init(endpoint: LocalComposerEndpoint, scriptURL: URL?) {
        self.endpoint = endpoint
        script = scriptURL.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 1.5
        // A resource timeout also expires a healthy WebSocket on macOS.
        // Bound discovery separately and time each socket exchange below.
        transport = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        config.timeoutIntervalForResource = 3
        discovery = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        discovery.invalidateAndCancel()
        transport.invalidateAndCancel()
    }

    private func verifyHost() throws {
        guard !Task.isCancelled, ownership.valid,
              ownership.check(pulse_desktop_owns_port(endpoint.pid, Int32(endpoint.port)) == 1)
        else { throw ComposerIssue.unavailable }
    }

    private func discover() async throws -> [URL] {
        try verifyHost()
        let (stream, response) = try await discovery.bytes(from: endpoint.listURL)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == endpoint.listURL,
              http.expectedContentLength < LocalComposerEndpoint.listByteLimit else {
            stream.task.cancel()
            throw ComposerIssue.unavailable
        }
        var data = Data()
        for try await byte in stream {
            data.append(byte)
            if data.count >= LocalComposerEndpoint.listByteLimit {
                stream.task.cancel()
                throw ComposerIssue.unavailable
            }
        }
        return endpoint.pages(from: data)
    }

    func prepare() async -> Result<String, ComposerIssue> {
        guard script != nil else { return .failure(.missingScript) }
        do {
            let pages = try await discover()
            for url in Array(sockets.keys) where !pages.contains(url) { close(url) }
            // One separate WebSocket per verified main page. Give background
            // windows the same deadline in parallel, never N serial timeouts.
            var windows: [URL: ComposerWindow] = [:]
            var failed = false
            await withTaskGroup(of: Result<ComposerWindow?, ComposerIssue>.self) { tasks in
                for url in pages {
                    tasks.addTask { await self.probe(url, pageCount: pages.count) }
                }
                for await result in tasks {
                    switch result {
                    case .success(let page):
                        if let page { windows[page.url] = page }
                    case .failure: failed = true
                    }
                }
            }
            try Task.checkCancellation()
            guard ownership.valid else { return .failure(.unavailable) }
            let choice = ComposerWindow.select(pages.compactMap { windows[$0] }, keeping: selected)
            if let selected, selected != choice?.url { await clear(selected) }
            guard ownership.valid else { return .failure(.unavailable) }
            selected = choice?.url
            guard let choice else { return .failure(failed ? .unavailable : .noPage) }
            return .success(choice.title)
        } catch {
            return .failure(.unavailable)
        }
    }

    private func probe(_ url: URL, pageCount: Int) async -> Result<ComposerWindow?, ComposerIssue> {
        do {
            let value = try await evaluate(ComposerDisplay.probe, at: url)
            guard let page = ComposerPage.window(value, pageCount: pageCount) else { return .success(nil) }
            return .success(ComposerWindow(url: url, title: page.title, focused: page.focused))
        } catch {
            close(url)
            return .failure(.unavailable)
        }
    }

    func render(_ metrics: InlineMetrics?) async -> ComposerIssue? {
        guard let selected, let script else { return .unavailable }
        do {
            guard let metrics else {
                await clear(selected)
                return nil
            }
            let call = try ComposerDisplay.paint(metrics, script: script)
            return ComposerDisplay.issue(try await evaluate(call, at: selected))
        } catch {
            close(selected)
            return .unavailable
        }
    }

    private func clear(_ url: URL) async {
        guard sockets[url]?.state == .running else { return }
        _ = try? await evaluate(ComposerDisplay.remove, at: url)
    }

    private func close(_ url: URL) {
        sockets.removeValue(forKey: url)?.cancel(with: .goingAway, reason: nil)
    }

    func disconnect() async {
        if let selected { await clear(selected) }
        selected = nil
        for url in Array(sockets.keys) { close(url) }
    }

    private func evaluate(_ expression: String, at url: URL) async throws -> Any? {
        try verifyHost()
        let socket: URLSessionWebSocketTask
        if let current = sockets[url], current.state == .running {
            socket = current
        } else {
            close(url)
            socket = transport.webSocketTask(with: url)
            socket.maximumMessageSize = 65_536
            sockets[url] = socket
            socket.resume()
        }
        sequence += 1
        let id = sequence
        let command: [String: Any] = ["id": id, "method": "Runtime.evaluate",
                                      "params": ComposerDisplay.parameters(expression)]
        let data = try JSONSerialization.data(withJSONObject: command)
        let expiry = Task {
            try await Task.sleep(for: .milliseconds(1500))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { expiry.cancel() }
        try await socket.send(.string(String(decoding: data, as: UTF8.self)))
        while true {
            guard case .string(let json) = try await socket.receive(),
                  let reply = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
            else { throw ComposerIssue.unavailable }
            guard reply["id"] as? Int == id else { continue }
            guard let result = reply["result"] as? [String: Any], result["exceptionDetails"] == nil,
                  let value = result["result"] as? [String: Any] else { throw ComposerIssue.unavailable }
            return value["value"]
        }
    }
}
