import Foundation
import PulseCore
import Testing

struct ComposerEndpointTests {
    private let activeState = Data(#"{"session":"active","codexPid":42,"port":9341}"#.utf8)

    private func filteredPages(type: String = "page", url: String = "app://-/index.html",
                               id: String = "id", socket: String = "ws://127.0.0.1:9341/devtools/page/id") throws -> [String] {
        let endpoint = try #require(ComposerEndpoint(state: activeState, runningPID: 42))
        let list = [
            ["id": id, "type": type, "url": url, "webSocketDebuggerUrl": socket],
            ["id": "main", "type": "page", "url": "app://-/index.html#chat",
             "webSocketDebuggerUrl": "ws://127.0.0.1:9341/devtools/page/main"]
        ]
        return endpoint.pages(from: try JSONEncoder().encode(list)).map(\.absoluteString)
    }

    @Test(arguments: [
        "https://example.org/index.html", "app://other/index.html", "app://user@-/index.html",
        "app://-/index.html.extra", "app://-/avatar-overlay-composition-surface.html",
        "app://-/index.html?initialRoute=%2Favatar-overlay",
        "app://-/index.html?theme=dark&initialRoute=/avatar-overlay/window#overlay",
        "app://-/index.html?initialRoute=avatar-overlay",
        "app://-/index.html?initialRoute=%2Favatar-overlay%3Fid%3D1"
    ])
    func excludesOtherPagesAndPetWindows(url: String) throws {
        #expect(try filteredPages(url: url) == ["ws://127.0.0.1:9341/devtools/page/main"])
    }

    @Test func skipsNonPageTargets() throws {
        #expect(try filteredPages(type: "worker") == ["ws://127.0.0.1:9341/devtools/page/main"])
    }

    @Test(arguments: [
        "wss://127.0.0.1:9341/devtools/page/id", "ws://localhost:9341/devtools/page/id",
        "ws://127.0.0.1:9342/devtools/page/id", "ws://127.0.0.1:9341@elsewhere.org/devtools/page/id",
        "ws://user@127.0.0.1:9341/devtools/page/id", "ws://127.0.0.1:9341/devtools/browser/id",
        "ws://127.0.0.1:9341/devtools/page/", "ws://127.0.0.1:9341/devtools/page/../id",
        "ws://127.0.0.1:9341/devtools/page/id/extra", "ws://127.0.0.1:9341/devtools/page/id%2Fextra",
        "ws://127.0.0.1:9341/devtools/page/id?query", "ws://127.0.0.1:9341/devtools/page/id#fragment",
        "ws://127.0.0.1:9341/devtools/page/id中", "ws://127.0.0.1:9341/devtools/page/id\n"
    ])
    func dropsSocketsOutsideTheSameLocalPageEndpoint(socket: String) throws {
        let id = socket.components(separatedBy: "/devtools/page/").last ?? "id"
        #expect(try filteredPages(id: id, socket: socket) == ["ws://127.0.0.1:9341/devtools/page/main"])
    }

    @Test func requiresExactPageIDAndLimitsItsLength() throws {
        let prefix = "ws://127.0.0.1:9341/devtools/page/"
        let longest = String(repeating: "a", count: 200)
        let tooLong = longest + "b"
        #expect(try filteredPages(id: longest, socket: prefix + longest) == [prefix + longest, prefix + "main"])
        #expect(try filteredPages(id: tooLong, socket: prefix + tooLong) == [prefix + "main"])
        #expect(try filteredPages(id: "ID", socket: prefix + "id") == [prefix + "main"])
        #expect(try filteredPages(id: "K", socket: prefix + "\u{212A}") == [prefix + "main"])
        #expect(try filteredPages(id: "\u{212A}", socket: prefix + "K") == [prefix + "main"])
    }

    @Test func identifiesNewSessionOnReusedPort() throws {
        let restarted = Data(#"{"session":"active","codexPid":43,"port":9341}"#.utf8)
        let first = try #require(ComposerEndpoint(state: activeState, runningPID: 42))
        let second = try #require(ComposerEndpoint(state: restarted, runningPID: 43))
        #expect(first != second)
    }

    @Test func returnsMainPagesInOrderAndSkipsInvalidEntries() throws {
        let endpoint = try #require(ComposerEndpoint(state: activeState, runningPID: 42))
        let list = Data("""
        [
          {"id":"AB123","type":"page","url":"app://-/index.html","webSocketDebuggerUrl":"ws://127.0.0.1:9341/devtools/page/AB123"},
          null, {}, {"id":"other","type":"page","url":"app://-/index.html"},
          {"type":"page","url":"app://-/index.html","webSocketDebuggerUrl":"ws://127.0.0.1:9341/devtools/page/missing"},
          {"id":"C_d-4","type":"page","url":"app://-/index.html?initialRoute=%2Fthread#chat","webSocketDebuggerUrl":"ws://127.0.0.1:9341/devtools/page/C_d-4"}
        ]
        """.utf8)
        #expect(endpoint.pages(from: list).map(\.absoluteString) == [
            "ws://127.0.0.1:9341/devtools/page/AB123",
            "ws://127.0.0.1:9341/devtools/page/C_d-4"
        ])
    }

    @Test(arguments: [1024, 9341, 65535])
    func usesOnlyTheValidatedPortOnLoopback(port: Int) throws {
        let state = Data(#"{"session":"active","codexPid":42,"port":\#(port),"host":"example.org"}"#.utf8)
        let endpoint = try #require(ComposerEndpoint(state: state, runningPID: 42))
        #expect(endpoint.listURL.absoluteString == "http://127.0.0.1:\(port)/json/list")
    }

    @Test(arguments: [
        #"{"session":"inactive","codexPid":42,"port":9341}"#,
        #"{"session":"active","codexPid":43,"port":9341}"#,
        #"{"session":"active","codexPid":"42","port":9341}"#,
        #"{"session":"active","codexPid":42,"port":1023}"#,
        #"{"session":"active","codexPid":42,"port":65536}"#,
        #"{"session":"active","codexPid":42,"port":"9341"}"#,
        #"{"session":"active","codexPid":42,"port":9341.5}"#,
        #"{"codexPid":42,"port":9341}"#,
        "{"
    ])
    func rejectsInactiveStaleOrMalformedState(json: String) {
        #expect(ComposerEndpoint(state: Data(json.utf8), runningPID: 42) == nil)
    }

    @Test(arguments: [Int32(0), -1])
    func rejectsNonpositivePIDEvenWhenItMatches(pid: Int32) {
        let state = Data(#"{"session":"active","codexPid":\#(pid),"port":9341}"#.utf8)
        #expect(ComposerEndpoint(state: state, runningPID: pid) == nil)
    }
}
