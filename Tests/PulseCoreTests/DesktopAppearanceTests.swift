import Foundation
import Testing
@testable import PulseCore

@Test func explicitDesktopAppearanceIsSectionBound() {
    let source = """
    appearanceTheme = "light"
    [profiles.dev]
    appearanceTheme = "light"
    [ 'desktop' ] # written by the desktop client
    'appearanceTheme' = 'dark' # explicit override
    [desktop.tools]
    appearanceTheme = "light"
    """
    #expect(DesktopAppearance.parse(source) == .dark)
    #expect(DesktopAppearance.parse("[desktop]\n\"appearanceTheme\" = \"light\"") == .light)
}

@Test func missingUnknownAndEmbeddedThemesUseSystem() {
    for value in ["", "[other]\nappearanceTheme='dark'", "[desktop]\nappearanceTheme='system'",
                  "[desktop]\nappearanceTheme='something new'", "# [desktop]\nappearanceTheme='light'",
                  "notes = '''\n[desktop]\nappearanceTheme = 'dark'\n'''",
                  "notes = \"\"\"\n[desktop]\nappearanceTheme = 'dark'\n\"\"\""] {
        #expect(DesktopAppearance.parse(value) == .system)
    }
}

@Test func appearanceReaderAdoptsUpdatesAndReturnsToSystemOnRemoval() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let config = dir.appendingPathComponent("config.toml")
    let reader = DesktopAppearanceReader(home: dir)
    let now = Date()
    #expect(await reader.current(at: now) == .system)
    try "[desktop]\nappearanceTheme='dark'".write(to: config, atomically: true, encoding: .utf8)
    #expect(await reader.current(at: now.addingTimeInterval(5)) == .dark)
    try "[desktop]\nappearanceTheme='light'".write(to: config, atomically: true, encoding: .utf8)
    #expect(await reader.current(at: now.addingTimeInterval(10)) == .light)
    try FileManager.default.removeItem(at: config)
    #expect(await reader.current(at: now.addingTimeInterval(15)) == .system)
}
