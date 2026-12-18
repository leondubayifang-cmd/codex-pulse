import Foundation
import Testing
@testable import PulseCore

struct PulseConnectionTests {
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

@Test func automaticChecksAndRetriesNeverOpenTheDesktop() {
    #expect(!DesktopOpen.permitted(explicitRequest: false, running: false))
    #expect(!DesktopOpen.permitted(explicitRequest: false, running: true))
    #expect(!DesktopOpen.permitted(explicitRequest: true, running: true))
    #expect(DesktopOpen.permitted(explicitRequest: true, running: false))
}
