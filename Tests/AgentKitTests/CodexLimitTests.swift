import Foundation
import Testing
import AgentKit

@Suite struct CodexLimitTests {
    private func answer(_ used: Int) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: Data(#"{"rateLimits":{"primary":{"usedPercent":\#(used),"windowDurationMins":10080,"resetsAt":1800000000},"secondary":null}}"#.utf8))
    }

    @Test func theWeeklyWindowIsARowNamedCodex() throws {
        let rows = RemoteLimit.codex(try answer(12))
        #expect(rows.count == 1)
        #expect(rows.first?.group == "weekly" && rows.first?.model == "Codex" && rows.first?.percent == 12)
        #expect(RemoteLimit.codex(nil).isEmpty)
    }

    @Test func itLiftsWhenTheUsedUpWindowResets() throws {
        #expect(RemoteLimit.codexLifts(try answer(99)) == nil)
        #expect(RemoteLimit.codexLifts(try answer(100)) == Date(timeIntervalSince1970: 1_800_000_000))
    }
}
