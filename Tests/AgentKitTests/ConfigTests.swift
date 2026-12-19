import Foundation
import Testing
@testable import AgentKit

@Suite struct ConfigTests {
    private func parse(_ json: String) -> Result<AgentConfig, ConfigError> {
        AgentConfig.parse(Data(json.utf8), home: "/home/a", runtime: "/run/user/1000")
    }

    @Test func theSmallestFileGetsEveryDefault() throws {
        let config = try parse(#"{"version": 1, "name": "Mochi", "owner": {"name": "Alex"}}"#).get()
        #expect(config.name == "Mochi" && config.owner == "Alex")
        #expect(config.state == "/home/a/.local/state/agent")
        #expect(config.memory == "/home/a/.local/share/agent/memory")
        #expect(config.socket == "/run/user/1000/agent.sock")
        #expect(config.permissionMode == "default")
        #expect(!config.codex)
        #expect(config.tasks == nil)
    }

    @Test func tasksTakeTheirDefaultsAndNeedTheOwnersLogin() throws {
        let config = try parse(#"{"version": 1, "name": "M", "owner": {"name": "A", "github": "a"}, "tasks": {"repos": ["a/t"]}}"#).get()
        #expect(config.tasks?.label == "agent" && config.tasks?.maxTabs == 3 && config.tasks?.perHour == 4)
        #expect(throws: ConfigError.self) { try parse(#"{"version": 1, "name": "M", "owner": {"name": "A"}, "tasks": {"repos": ["a/t"]}}"#).get() }
    }

    @Test func theOwnersAllowListAndPrivilegeAreRead() throws {
        let plain = try parse(#"{"version": 1, "name": "M", "owner": {"name": "A"}}"#).get()
        #expect(plain.allow.isEmpty && !plain.privileged)
        let set = try parse(#"{"version": 1, "name": "M", "owner": {"name": "A"}, "permissions": {"allow": ["Bash(npm test)"], "privileged": true}}"#).get()
        #expect(set.allow == ["Bash(npm test)"] && set.privileged)
        #expect(throws: ConfigError.self) { try parse(#"{"version": 1, "name": "M", "owner": {"name": "A"}, "permissions": {"allow": [""]}}"#).get() }
    }

    @Test func aBrokenFileSaysWhy() {
        #expect(throws: ConfigError.self) { try parse(#"{"version": 2, "name": "M", "owner": {"name": "A"}}"#).get() }
        #expect(throws: ConfigError.self) { try parse(#"{"version": 1, "name": "1M", "owner": {"name": "A"}}"#).get() }
        #expect(throws: ConfigError.self) { try parse(#"{"version": 1, "name": "M", "owner": {"name": "A"}, "permissions": {"mode": "yolo"}}"#).get() }
    }

    @Test func pathsExpandOnlyTheHomeAndTheRuntimeFolder() {
        #expect(AgentConfig.expand("~/x", home: "/h", runtime: "/r") == "/h/x")
        #expect(AgentConfig.expand("$XDG_RUNTIME_DIR/s", home: "/h", runtime: "/r") == "/r/s")
        #expect(AgentConfig.expand("$HOME/x", home: "/h", runtime: "/r") == "$HOME/x")
    }

    @Test func theVersionIsReadFromClaudesOwnWords() {
        #expect(ClaudePin.parse("2.1.353 (Claude Code)\n") == "2.1.353")
        #expect(ClaudePin.parse("claude: not found") == nil)
    }
}
