import Foundation
import Testing
@testable import PulseCore

struct StatsProtocolTests {
    @Test func menuUsesSameCacheAndPricePolicy() throws {
        let totals = #"{"total":110,"cached":90,"inputUSD":8,"cachedUSD":3.6,"outputUSD":4,"unpriced":0}"#
        let doc = #"{"type":"summary","today":\#(totals),"month":\#(totals),"net":true,"partial":false}"#
        let summary = try JSONDecoder().decode(PulseSummary.self, from: Data(doc.utf8))
        #expect(summary.today.tokens(net: summary.net) == 20)
        #expect(summary.today.cost(net: true) == "$12.00")
        #expect(summary.month.cost(net: false) == "$15.60")
        let unknown = totals.replacingOccurrences(of: #""unpriced":0"#, with: #""unpriced":110"#)
        let part = try JSONDecoder().decode(PulseTotal.self, from: Data(unknown.utf8))
        #expect(part.cost(net: false) == "—")
    }

    @Test func menuAndDashboardUseSamePrecision() {
        #expect(PulseTotal.compact(999) == "999")
        #expect(PulseTotal.compact(8_673_126) == "8.67M")
        #expect(PulseTotal.compact(98_186_011) == "98.2M")
        #expect(PulseTotal.compact(672_642_911) == "673M")
    }

    @Test func browserCannotSpecifyAnInstallerPathOrShutdown() {
        #expect(StatsBridge.command(["type":"install","path":"/tmp/file"]) == nil)
        #expect(StatsBridge.command(["type":"quitForUpdate"]) == nil)
        #expect(StatsBridge.command(["type":"manual","url":"https://example.com"]) == nil)
        #expect(StatsBridge.command(["type":"mode","net":1]) == nil)
        #expect(StatsBridge.command(["type":"mode","net":true]) != nil)
        #expect(StatsBridge.command(["type":"assign","ids":["a","b"],"project":"项目"]) != nil)
        #expect(StatsBridge.command(["type":"assign","ids":["a\nb"],"project":""]) == nil)
        #expect(StatsBridge.command(["type":"assign","ids":Array(repeating:"x",count:501),"project":""]) == nil)
        #expect(StatsBridge.command(["type":"assign","ids":["x"],"project":String(repeating:"🥳", count:80)]) != nil)
    }
}
