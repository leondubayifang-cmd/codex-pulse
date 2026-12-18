import Foundation

public struct ComposerEndpoint: Equatable, Sendable {
    public let listURL: URL
    private let socketPrefix: String
    // A restarted Codex can reuse the same port but needs a fresh connection.
    private let codexPID: Int32

    public init?(state: Data, runningPID: Int32) {
        struct SkinState: Decodable {
            let session: String
            let codexPid: Int32
            let port: Int
        }
        guard let skin = try? JSONDecoder().decode(SkinState.self, from: state),
              skin.session == "active", runningPID > 0, skin.codexPid == runningPID,
              (1024...65535).contains(skin.port),
              let listURL = URL(string: "http://127.0.0.1:\(skin.port)/json/list") else { return nil }
        self.listURL = listURL
        self.socketPrefix = "ws://127.0.0.1:\(skin.port)/devtools/page/"
        self.codexPID = runningPID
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
