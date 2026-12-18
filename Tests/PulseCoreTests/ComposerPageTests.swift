import Foundation
import Testing
@testable import PulseCore

struct ComposerPageTests {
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
