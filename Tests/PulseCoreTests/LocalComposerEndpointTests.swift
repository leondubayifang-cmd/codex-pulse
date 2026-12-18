import Foundation
import PulseCore
import Testing

struct LocalComposerEndpointTests {
    private let prefix = "ws://127.0.0.1:9341/devtools/page/"

    private func target(_ id: String, type: String = "page", url: String = "app://-/index.html",
                        socket: String? = nil) -> [String: String] {
        ["id": id, "type": type, "url": url, "webSocketDebuggerUrl": socket ?? prefix + id]
    }

    @Test func bindsToExactlyOneProcessAndUnprivilegedPort() throws {
        for pid: Int32 in [-1, 0, 1] {
            #expect(LocalComposerEndpoint(pid: pid, port: 9341) == nil)
        }
        for port in [Int.min, 0, 80, 1023, 65536, Int.max] {
            #expect(LocalComposerEndpoint(pid: 42, port: port) == nil)
        }
        for port in [1024, 9341, 65535] {
            let endpoint = try #require(LocalComposerEndpoint(pid: 42, port: port))
            #expect(endpoint.pid == 42)
            #expect(endpoint.port == port)
            #expect(endpoint.listURL.absoluteString == "http://127.0.0.1:\(port)/json/list")
            #expect(endpoint != LocalComposerEndpoint(pid: 43, port: port))
        }
    }

    @Test func acceptsBothLayoutsOnceInDiscoveryOrder() throws {
        let endpoint = try #require(LocalComposerEndpoint(pid: 42, port: 9341))
        let shell = "codex-frame://prod/desktop-frame/public/installed/" + String(repeating: "a", count: 64)
            + "/shell.html?desktopFrame=1"
        var first = target("Z_1", url: shell)
        first["title"] = "Not used to choose a window"
        let items = [
            target("other", type: "worker"), target("hidden", url: shell + "#initialRoute=/avatar-overlay"),
            target("foreign", url: "https://example.org/index.html"), first,
            target("A-2", url: "app://-/index.html?initialRoute=%2Fthread"),
            target("Z_1"), target("../bad"), target("bad/path"), target("A-2")
        ]
        let data = try JSONEncoder().encode(items)
        #expect(endpoint.pages(from: data).map(\.absoluteString) == [prefix + "Z_1", prefix + "A-2"])
    }

    @Test func refusesAlteredSocketBytesOrMismatchedIDs() throws {
        let endpoint = try #require(LocalComposerEndpoint(pid: 42, port: 9341))
        let urls = [
            "ws://localhost:9341/devtools/page/K",
            "ws://user@127.0.0.1:9341/devtools/page/K",
            "ws://127.0.0.1:9341@127.0.0.2:9341/devtools/page/K",
            "ws://127.0.0.1:9342/devtools/page/K",
            "ws://127.0.0.1:9341/devtools/browser/K",
            "wss://127.0.0.1:9341/devtools/page/K",
            prefix + "different", prefix + "\u{212A}", prefix + "%4B", prefix + "K#",
            prefix + "K?extra", prefix + "K\n", prefix + "other/../K"
        ]
        let data = try JSONEncoder().encode(urls.map { target("K", socket: $0) })
        #expect(endpoint.pages(from: data).isEmpty)
    }

    @Test func multiWindowChoiceSurvivesStaleTargetsInAnyOrder() throws {
        let a = try #require(URL(string: prefix + "A"))
        let b = try #require(URL(string: prefix + "B"))
        let c = try #require(URL(string: prefix + "C"))
        let old = ComposerWindow(url: a, title: "old", focused: false)
        let visible = ComposerWindow(url: b, title: "visible", focused: false)
        let active = ComposerWindow(url: c, title: "new", focused: true)
        #expect(ComposerWindow.select([old, visible, active], keeping: a) == active)
        #expect(ComposerWindow.select([active, old, visible], keeping: a) == active)
        #expect(ComposerWindow.select([visible, old], keeping: a) == old)
        #expect(ComposerWindow.select([visible], keeping: a) == visible)
        #expect(ComposerWindow.select([], keeping: a) == nil)
    }

    @Test func limitSimultaneousPageConnections() throws {
        let endpoint = try #require(LocalComposerEndpoint(pid: 42, port: 9341))
        let targets = (0..<25).map { target(String($0)) }
        let data = try JSONEncoder().encode(targets)
        #expect(endpoint.pages(from: data).isEmpty)
    }

    @Test func failedOwnershipDuringAnyPageProbeRevokesTheEntireEndpoint() {
        var ownership = ComposerOwnership()
        let states = [true, false, true].map { ownership.check($0) }
        #expect(states == [true, false, false])
        var fresh = ComposerOwnership()
        let verified = fresh.check(true)
        #expect(verified)
    }

    @Test func rejectsMalformedAndOversizedListsBeforeUsingAnySocket() throws {
        let endpoint = try #require(LocalComposerEndpoint(pid: 42, port: 9341))
        for body in ["", "{", "{}", "[{}]", "[null]", "[{\"id\":false}]"] {
            #expect(endpoint.pages(from: Data(body.utf8)).isEmpty)
        }
        var padded = try JSONEncoder().encode([target("ok")])
        padded.append(Data(repeating: 0x20, count: LocalComposerEndpoint.listByteLimit - padded.count))
        #expect(endpoint.pages(from: padded).isEmpty)
    }
}
