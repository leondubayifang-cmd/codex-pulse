import Foundation

public struct ComposerEndpoint: Equatable, Sendable {
    public let listURL: URL
    private let socketPrefix: String
    // A restarted Codex can reuse the same port but needs a fresh connection.
    private let codexPID: Int32

    private struct SkinState: Decodable {
        let session: String
        let codexPid: Int32?
        let codexVersion: String?
        let port: Int?
    }

    public static func resolve(enabled: Bool, hosts: [ComposerHost], state: Data?) -> Result<Self, ComposerIssue> {
        guard enabled else { return .failure(.disabled) }
        guard !hosts.isEmpty else { return .failure(.closed) }
        guard let state else { return .failure(.missing) }
        guard let skin = try? JSONDecoder().decode(SkinState.self, from: state) else { return .failure(.invalid) }
        guard skin.session == "active" else { return .failure(.inactive) }
        guard let pid = skin.codexPid, pid > 0, let port = skin.port, (1024...65535).contains(port)
        else { return .failure(.invalid) }
        let host = hosts.first { $0.pid == pid }
        let versions = host.map { [$0] } ?? hosts
        if let recorded = skin.codexVersion, !recorded.isEmpty,
           versions.allSatisfy({ $0.version != nil && $0.version != recorded }) {
            return .failure(.updated)
        }
        guard host != nil else { return .failure(.restarted) }
        guard let endpoint = Self(port: port, pid: pid) else { return .failure(.invalid) }
        return .success(endpoint)
    }

    public init?(state: Data, runningPID: Int32) {
        let host = ComposerHost(pid: runningPID, version: nil)
        guard case let .success(endpoint) = Self.resolve(enabled: true, hosts: [host], state: state) else { return nil }
        self = endpoint
    }

    private init?(port: Int, pid: Int32) {
        guard let listURL = URL(string: "http://127.0.0.1:\(port)/json/list") else { return nil }
        self.listURL = listURL
        self.socketPrefix = "ws://127.0.0.1:\(port)/devtools/page/"
        self.codexPID = pid
    }

    public func pages(from data: Data) -> [URL] {
        guard let targets = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
        return targets.compactMap { target in
            guard let page = target as? [String: Any],
                  page["type"] as? String == "page",
                  let url = page["url"] as? String, Self.isMainPage(url),
                  let socket = page["webSocketDebuggerUrl"] as? String,
                  let id = page["id"] as? String, (1...200).contains(id.utf8.count),
                  id.allSatisfy({
                      $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_")
                  }) else { return nil }

            // Compare bytes because Swift String equality accepts Unicode equivalents.
            let expected = socketPrefix + id
            guard socket.utf8.elementsEqual(expected.utf8) else { return nil }
            return URL(string: expected)
        }
    }

    private static func isMainPage(_ url: String) -> Bool {
        guard url.prefix(while: { $0 != "?" && $0 != "#" }) == "app://-/index.html",
              let components = URLComponents(string: url, encodingInvalidCharacters: false) else { return false }
        for item in components.queryItems ?? [] where item.name == "initialRoute" {
            let route = item.value ?? ""
            if route.split(whereSeparator: { "/?#".contains($0) }).first == "avatar-overlay" {
                return false
            }
        }
        return true
    }
}
