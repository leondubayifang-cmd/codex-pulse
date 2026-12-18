import Foundation
import Testing
@testable import PulseCore

struct ComposerPageTests {
    @Test func keepsOnlyAnUnambiguousCoveredWindowReady() {
        let covered: [String: Any] = ["hidden": true, "focused": false, "title": "Ready"]
        #expect(ComposerPage.window(covered, pageCount: 1)?.title == "Ready")
        #expect(ComposerPage.window(covered, pageCount: 2) == nil)
        #expect(ComposerPage.window(covered, pageCount: 0) == nil)
        #expect(ComposerPage.window(["title": "Missing flags"], pageCount: 1) == nil)
        let visible: [String: Any] = ["hidden": false, "focused": true, "title": "Selected"]
        #expect(ComposerPage.window(visible, pageCount: 2)?.focused == true)
    }

    @Test(arguments: [
        "https://example.org/index.html", "app://other/index.html", "app://user@-/index.html",
        "app://-/index.html.extra", "app://-/avatar-overlay-composition-surface.html",
        "app://-/index.html?initialRoute=%2Favatar-overlay",
        "app://-/index.html?theme=dark&initialRoute=/avatar-overlay/window#overlay",
        "app://-/index.html?initialRoute=avatar-overlay",
        "app://-/index.html?initialRoute=%2Favatar-overlay%3Fid%3D1",
        "app://-/index.html?initialRoute=thread&initialRoute=%2Favatar-overlay"
    ])
    func excludesOtherPagesAndPetWindows(url: String) {
        #expect(ComposerPage.validID(type: "page", url: url, id: "A1") == nil)
    }

    @Test(arguments: ["", "../page", "abc?query", "a/b", "id中", "id\n", "\u{212A}", String(repeating: "a", count: 201)])
    func forbidsMalformedIDs(id: String) {
        #expect(ComposerPage.validID(type: "page", url: "app://-/index.html", id: id) == nil)
    }

    @Test func onlyMainPages() {
        for url in ["app://-/index.html", "app://-/index.html#chat", "app://-/index.html?initialRoute=%2Fthread"] {
            #expect(ComposerPage.validID(type: "page", url: url, id: "C_d-4") == "C_d-4")
            #expect(ComposerPage.validID(type: "worker", url: url, id: "C_d-4") == nil)
        }
    }

    @Test func permitsOnlyTheProductionDesktopShell() {
        let revision = String(repeating: "abc09def", count: 8)
        let base = "codex-frame://prod/desktop-frame/public/installed/" + revision
        let shell = base + "/shell.html?desktopFrame=1"
        for route in ["", "&desktopRpcLevel=18#initialRoute=%2Fthread%2Fexample"] {
            #expect(ComposerPage.validID(type: "page", url: shell + route, id: "P1") == "P1")
        }
        #expect(ComposerPage.validID(type: "iframe", url: shell, id: "P1") == nil)
        for url in [
            base + "/shell.html", base + "/shell.html?desktopFrame=0",
            base + "/index.html?desktopFrame=1", base + "/detached-window.html?desktopFrame=1",
            shell + "&desktopFrame=1", shell + "&detached=1", shell + "#detached=1",
            shell + "#initialRoute=%2Favatar-overlay%2Ffloat", shell + "#initialRoute=thread&initialRoute=avatar-overlay",
            shell.replacingOccurrences(of: "://prod/", with: "://user@prod/"),
            shell.replacingOccurrences(of: "://prod/", with: "://prod:8080/"),
            shell.replacingOccurrences(of: "://prod/", with: "://prod.local/"),
            shell.replacingOccurrences(of: "public/", with: "beta/"),
            shell.replacingOccurrences(of: revision, with: revision.uppercased()),
            shell.replacingOccurrences(of: revision, with: revision + "0"),
            shell.replacingOccurrences(of: revision, with: String(revision.dropLast())),
            shell.replacingOccurrences(of: revision, with: "../" + revision),
            shell.replacingOccurrences(of: "codex-frame:", with: "https:"),
            "app://-/index.html?detached=1", "app://-/index.html#initialRoute=%2Favatar-overlay",
            "app://-/index.html#/avatar-overlay", "app://-/shell.html?desktopFrame=1"
        ] {
            #expect(ComposerPage.validID(type: "page", url: url, id: "P1") == nil, "Rejected page: \(url)")
        }
    }

    @Test func refusesFakeOrMissingDesktop() throws {
        let mock = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + "/ChatGPT.app")
        defer { try? FileManager.default.removeItem(at: mock.deletingLastPathComponent()) }
        #expect(DesktopIdentity.verifiedExecutable(in: mock) == nil)
        let file = mock.appending(path: "Contents/MacOS/ChatGPT")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 1".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #expect(DesktopIdentity.verifiedExecutable(in: mock) == nil)
    }
}
