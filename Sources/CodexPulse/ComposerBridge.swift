import Foundation
import PulseCore

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// Reuse the local renderer connection that Dream Skin has already enabled.
/// Pulse never starts the host, opens a listening port, or modifies either installation.
actor ComposerBridge {
    private let stateURL = URL.applicationSupportDirectory
        .appending(path: "CodexDreamSkinStudio/state.json")
    private let client: URLSession
    private let script: String?
    private var endpoint: ComposerEndpoint?
    private var sockets: [URL: URLSessionWebSocketTask] = [:]
    private var selected: URL?
    private var nextDiscovery = Date.distantPast
    private var sequence = 0
    private static let remove = "(document.querySelector('[data-codex-pulse]')?.disposePulse?.(), true)"

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.connectionProxyDictionary = [:]
        client = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        var url = Bundle.main.url(forResource: "Composer", withExtension: "js")
        #if DEBUG
        if url == nil {
            url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Composer.js")
        }
        #endif
        script = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private struct Page: Decodable {
        let title: String
        let focused: Bool
    }

    /// Pick one renderer even when multiple windows and inactive tabs are retained.
    func prepare(processIDs: [Int32]) async -> String? {
        guard !processIDs.isEmpty, let data = try? Data(contentsOf: stateURL),
              let current = processIDs.compactMap({ ComposerEndpoint(state: data, runningPID: $0) }).first,
              script != nil else {
            await disconnect()
            return nil
        }
        if endpoint != current {
            await disconnect()
            endpoint = current
        }
        if sockets.isEmpty || Date() >= nextDiscovery {
            await discover(current)
        }
        var choice: (url: URL, title: String)?
        for url in Array(sockets.keys) {
            let probe = "({title:document.title, focused:document.hasFocus() && !document.hidden})"
            guard let page: Page = await evaluate(probe, at: url) else { continue }
            if page.focused || selected == url || choice == nil { choice = (url, page.title) }
            if page.focused { break }
        }
        if selected != choice?.url {
            if let selected { await clear(selected) }
            selected = choice?.url
        }
        return choice?.title
    }

    @discardableResult
    func render(_ metrics: InlineMetrics?) async -> Bool {
        guard let selected, let script else { return false }
        guard let metrics, let bytes = try? JSONEncoder().encode(metrics) else {
            await clear(selected)
            return false
        }
        // Only numbers, fixed labels and display flags cross into the footer.
        let call = "(\(script)\n)(\(String(decoding: bytes, as: UTF8.self)))"
        let result: Bool? = await evaluate(call, at: selected)
        return result == true
    }

    private func clear(_ url: URL) async {
        let _: Bool? = await evaluate(Self.remove, at: url)
    }

    func disconnect() async {
        if let selected { await clear(selected) }
        for socket in sockets.values { socket.cancel(with: .normalClosure, reason: nil) }
        sockets.removeAll()
        selected = nil
        endpoint = nil
        nextDiscovery = .distantPast
    }

    private func discover(_ endpoint: ComposerEndpoint) async {
        nextDiscovery = Date().addingTimeInterval(4)
        let request = URLRequest(url: endpoint.listURL, timeoutInterval: 1.5)
        guard let (data, response) = try? await client.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 2_000_000 else { return }
        let pages = Set(endpoint.pages(from: data))
        for url in Set(sockets.keys).subtracting(pages) {
            sockets.removeValue(forKey: url)?.cancel(with: .normalClosure, reason: nil)
        }
        for url in pages where sockets[url] == nil {
            let socket = client.webSocketTask(with: url)
            socket.maximumMessageSize = 64 * 1024
            sockets[url] = socket
            socket.resume()
        }
    }

    private struct Reply<Value: Decodable>: Decodable {
        struct Result: Decodable {
            struct Remote: Decodable { let value: Value? }
            let result: Remote?
        }
        let id: Int?
        let result: Result?
    }

    // One request at a time per connection. If the renderer stalls or reloads,
    // discard its socket so the next poll starts with a fresh, validated endpoint.
    private func evaluate<Value: Decodable>(_ expression: String, at url: URL) async -> Value? {
        guard let socket = sockets[url] else { return nil }
        sequence += 1
        let id = sequence
        let localPage = "location.origin==='app://-' && location.pathname==='/index.html'"
        let params: [String: Any] = ["expression": "(()=>{if(\(localPage)){return \(expression)}})()",
                                     "returnByValue": true, "silent": true]
        let deadline = Task {
            try await Task.sleep(for: .seconds(2))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer { deadline.cancel() }
        do {
            let body = try JSONSerialization.data(withJSONObject: ["id": id, "method": "Runtime.evaluate", "params": params])
            try await socket.send(.string(String(decoding: body, as: UTF8.self)))
            while true {
                let bytes: Data
                switch try await socket.receive() {
                case .string(let text): bytes = Data(text.utf8)
                case .data(let data): bytes = data
                @unknown default: throw URLError(.cannotParseResponse)
                }
                let reply = try JSONDecoder().decode(Reply<Value>.self, from: bytes)
                if reply.id == id { return reply.result?.result?.value }
            }
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            sockets.removeValue(forKey: url)
            nextDiscovery = .distantPast
            return nil
        }
    }
}
