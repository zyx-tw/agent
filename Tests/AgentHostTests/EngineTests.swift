import Foundation
import Testing
@testable import AgentHost
import AgentKit

/// A tab opened with no engine named is Claude Code's, exactly as before there was another.
@Suite struct EngineTests {
    private func flags(_ engine: String?, mode: String = "default") -> [String] {
        Headless.flags(id: "i", engine: engine, projects: "/p", config: "/c", resume: true, mode: mode,
                       model: "fable", effort: "high", plugins: ["x@y": false], voice: nil, note: "n", mcp: "m")
    }

    @Test func claudeCodeIsStartedWithTheConfiguredPermissionMode() {
        #expect(flags(nil) == ["--session", "i", "--projects", "/p", "--config", "/c", "--permission-mode", "default", "--resume",
                               "--model", "fable", "--effort", "high", "--plugins", #"{"x@y":false}"#, "--note", "n", "--mcp", "m"])
        #expect(flags(nil, mode: "bypassPermissions").contains("bypassPermissions"))
    }

    @Test func codexGetsNothingOfClaudes() {
        let given = flags("codex")
        #expect(given.contains("--engine") && given.contains("codex"))
        for flag in ["--permission-mode", "--config", "--plugins"] { #expect(!given.contains(flag)) }
    }

    @Test func aTabFileFromBeforeEnginesReadsAsClaudes() throws {
        let old = Data(#"[{"id":"i","opened":1}]"#.utf8)
        let tabs = try JSONDecoder().decode([Headless.Tab].self, from: old)
        #expect(tabs.first?.engine == nil)
        #expect(!String(decoding: try JSONEncoder().encode(tabs), as: UTF8.self).contains("engine"))
    }

    @Test func aSessionNamesItsEngineOnlyWhenItIsNotClaudes() throws {
        var one = RemoteSession(id: "i", name: "n", status: "Idle", working: false, waiting: false, since: 0)
        #expect(!String(decoding: try JSONEncoder().encode(one), as: UTF8.self).contains("engine"))
        one.engine = "codex"
        #expect(try JSONDecoder().decode(RemoteSession.self, from: JSONEncoder().encode(one)).engine == "codex")
    }
}
