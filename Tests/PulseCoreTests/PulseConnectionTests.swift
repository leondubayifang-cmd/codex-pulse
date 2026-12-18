import Foundation
import Testing
@testable import PulseCore

struct PulseConnectionTests {
    let host = ComposerHost(pid: 52, version: "26.1215.22330")
    let old = Data(#"{"session":"active","codexPid":42,"port":9341,"codexVersion":"26.1212.42035"}"#.utf8)
    let new = Data(#"{"session":"active","codexPid":52,"port":9341,"codexVersion":"26.1215.22330"}"#.utf8)

    @Test func staleSessionCannotAttachAndFreshStateRecoversOnSamePort() throws {
        let oldHost = ComposerHost(pid: 42, version: "26.1212.42035")
        let previous = try ComposerEndpoint.resolve(enabled: true, hosts: [oldHost], state: old).get()
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [host], state: old) == .failure(.updated))
        let current = try ComposerEndpoint.resolve(enabled: true, hosts: [host], state: new).get()
        #expect(previous.listURL == current.listURL)
        #expect(previous != current)
        #expect(try ComposerEndpoint.resolve(enabled: true, hosts: [oldHost, host], state: new).get() == current)
    }

    @Test func rejectsStalePIDAndReusedPIDWithAnotherVersion() {
        let other = ComposerHost(pid: 32, version: host.version)
        let reused = ComposerHost(pid: 52, version: "27")
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [other], state: new) == .failure(.restarted))
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [reused], state: new) == .failure(.updated))
    }

    @Test func distinguishesUnavailableConnections() {
        let inactive = Data(#"{"session":"stale","port":9341,"codexPid":52}"#.utf8)
        let badPort = Data(#"{"session":"active","port":90,"codexPid":52}"#.utf8)
        #expect(ComposerEndpoint.resolve(enabled: false, hosts: [host], state: new) == .failure(.disabled))
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [], state: new) == .failure(.closed))
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [host], state: nil) == .failure(.missing))
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [host], state: inactive) == .failure(.inactive))
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [host], state: badPort) == .failure(.invalid))
        #expect(ComposerEndpoint.resolve(enabled: true, hosts: [host], state: Data()) == .failure(.invalid))
        #expect(ComposerIssue.updated.needsSkin)
        #expect(!ComposerIssue.noSpace.needsSkin)
        #expect(!ComposerIssue.editing.needsSkin)
        #expect(!ComposerIssue.noToolbar.needsSkin)
    }

    @Test func languageIsExplicitOrFollowsSystem() {
        #expect(PulseLanguage.resolve(choice: "en", preferred: ["zh-Hans"]) == .english)
        #expect(PulseLanguage.resolve(choice: "zh", preferred: ["en"]) == .chinese)
        #expect(PulseLanguage.resolve(choice: nil, preferred: ["zh-Hant-TW"]) == .chinese)
        #expect(PulseLanguage.resolve(choice: nil, preferred: ["de"]) == .english)
        let reading = InlineMetrics(snapshot: MeterSnapshot(), totalMode: false, hasSession: true,
                                    failed: false, locked: false, language: .english)
        #expect(reading.language == .english)
        #expect(reading.speed == "Sampling")
    }
}

@Test func recoveryRejectsUntrustedCopiesAndMissingFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let mock = directory.appending(path: "Codex Dream Skin.app")
    #expect(SkinRecovery.verifiedEntry(in: mock) == nil)
    let scripts = mock.appending(path: "Contents/Resources/engine/scripts")
    try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
    let file = scripts.appending(path: "apply-from-menubar-macos.sh")
    try Data("#!/bin/bash\nexit 0".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    #expect(SkinRecovery.verifiedEntry(in: mock) == nil)
}
