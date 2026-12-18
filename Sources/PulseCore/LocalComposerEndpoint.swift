import Foundation

/// Construct only after checking the running desktop's signature and listener ownership.
/// The PID participates in equality so a relaunched desktop cannot reuse stale page sockets.
public struct LocalComposerEndpoint: Equatable, Sendable {
    public static let listByteLimit = 2_000_000

    public let pid: Int32
    public let port: Int
    public let listURL: URL

    public init?(pid: Int32, port: Int) {
        guard pid > 1, (1024...65535).contains(port),
              let url = URL(string: "http://127.0.0.1:\(port)/json/list") else { return nil }
        self.pid = pid
        self.port = port
        listURL = url
    }

    private struct Target: Decodable {
        let id: String?
        let type: String?
        let url: String?
        let webSocketDebuggerUrl: String?
    }

    public func pages(from data: Data) -> [URL] {
        guard data.count < Self.listByteLimit,
              let targets = try? JSONDecoder().decode([Target].self, from: data) else { return [] }
        var accepted = Set<String>()
        var pages: [URL] = []
        for target in targets {
            guard let id = target.id, let type = target.type, let page = target.url,
                  let socket = target.webSocketDebuggerUrl,
                  ComposerPage.validID(type: type, url: page, id: id) != nil else { continue }
            // Compare bytes before URL parsing to reject Unicode equivalents,
            // aliases, credentials and normalization of paths or escape sequences.
            let expected = "ws://127.0.0.1:\(port)/devtools/page/\(id)"
            guard socket.utf8.elementsEqual(expected.utf8), let url = URL(string: expected),
                  accepted.insert(id).inserted else { continue }
            pages.append(url)
        }
        return pages
    }
}
