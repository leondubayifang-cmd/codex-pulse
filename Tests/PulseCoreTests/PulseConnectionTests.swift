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

@Test func opensOnceOnlyAfterExplicitRequestAndNormalExit() {
    var request = PendingOpen()
    let time = Date(timeIntervalSince1970: 500)
    let idleAtLaunch = !request.consumeIfReady(running: false, now: time)
    #expect(idleAtLaunch)
    request.arm(now: time)
    let stillWaiting = !request.consumeIfReady(running: true, now: time.addingTimeInterval(1))
    #expect(stillWaiting)
    let openedAfterQuit = request.consumeIfReady(running: false, now: time.addingTimeInterval(2))
    #expect(openedAfterQuit)
    let consumedOnce = !request.consumeIfReady(running: false, now: time.addingTimeInterval(3))
    #expect(consumedOnce)
    request.arm(now: time)
    let expired = !request.consumeIfReady(running: false, now: time.addingTimeInterval(120))
    #expect(expired)
    #expect(!request.isArmed)
    request.arm(now: time)
    request.cancel()
    let cancelled = !request.consumeIfReady(running: false, now: time.addingTimeInterval(2))
    #expect(cancelled)
}
