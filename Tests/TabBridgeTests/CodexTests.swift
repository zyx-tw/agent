import Foundation
import Testing
@testable import TabBridge

@Suite struct CodexTests {
    private func paths(_ there: @escaping (String) -> Bool = { _ in true }) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Codex.paths(home: "/home/u", uid: 7, exists: there, real: { $0 }).map { ($0.path, $0.access) })
    }

    // MARK: The sandbox

    @Test func noCredentialStoreIsWithinReach() {
        let open = paths().filter { $0.value != "deny" }.keys
        for hidden in Codex.hidden(home: "/home/u") + ["/home/u/.claude-a@b/.credentials.json", "/home/u/.config/mailer", "/run/user/7",
                                                       "/var/lib/agent/tui", "/home/u/.cache/claude-tmp"] {
            #expect(!open.contains { hidden == $0 || hidden.hasPrefix($0 + "/") }, "\(hidden) is within reach")
        }
        // Never the whole disk or the whole home: what is not listed is not there.
        #expect(paths()[":root"] == nil && paths()["/home/u"] == nil && paths()["/"] == nil)
        #expect(paths()["/tmp/tmux-7"] == "deny")
    }

    @Test func onlyTheRepositoriesAndItsOwnCachesAreWritten() {
        #expect(Set(paths().filter { $0.value == "write" }.keys) == ["/tmp", "/home/u/src", "/home/u/.cache/codex-tab", "/home/u/.cache/gh"])
    }

    @Test func aPathThatIsNotThereIsLeftOut() {
        #expect(Set(paths { _ in false }.keys) == [":minimal", "/tmp"])
    }

    @Test func theArgumentsFixTheProfileAndNeverAsk() {
        let mcp = #"{"mcpServers":{"agent":{"type":"stdio","command":"/k","args":["mcp"]},"metrics":{"type":"http","url":"https://g"}}}"#
        let all = Codex.arguments(paths: [("/a \"b\"", "read")], mcp: mcp, tab: "t1", environment: ["AGENT_SOCKET": "/s", "SECRET": "x"])
        #expect(all.first == "app-server")
        #expect(all.contains(#"default_permissions="agent-tab""#) && all.contains(#"approval_policy="never""#))
        #expect(all.contains(#"permissions.agent-tab.filesystem={"/a \"b\"" = "read"}"#))
        #expect(all.last == #"mcp_servers.agent={command = "/k", args = ["mcp"], default_tools_approval_mode = "approve", env = {AGENT_SOCKET = "/s", AGENT_TAB_ID = "t1"}}"#)
        #expect(!all.joined().contains("metrics") && !all.joined().contains("SECRET"))
    }

    @Test func whateverCodexAsksIsDeclined() {
        #expect(Codex.refusal(of: "item/commandExecution/requestApproval")["decision"] as? String == "decline")
        #expect((Codex.refusal(of: "item/permissions/requestApproval")["permissions"] as? [String: Any])?.isEmpty == true)
        #expect(Codex.refusal(of: "mcpServer/elicitation/request")["action"] as? String == "decline")
    }

    @Test func theEnvironmentLosesClaudeCodesMarks() {
        let env = Codex.environment(["CLAUDE_CODE_X": "1", "CLAUDECODE": "1", "TMUX": "s", "PATH": "/usr/bin", "LANG": "C"], home: "/h", shims: "/h/s")
        #expect(env["CLAUDE_CODE_X"] == nil && env["CLAUDECODE"] == nil && env["TMUX"] == nil && env["LANG"] == "C")
        #expect(env["PATH"] == "/h/s:/h/.local/bin:/usr/bin")
    }

    // MARK: Events

    private func reader() -> Codex.Reader { var one = Codex.Reader(session: "s"); one.thread = "t"; return one }
    private func kinds(_ all: [Codex.Said]) -> [String] {
        all.map { switch $0 { case .row(let kind, let content, _): "\(kind):\(content.first?["type"] as? String ?? "")"
                  case .line(let line): "line:\(line["subtype"] as? String ?? "")"; case .began: "began"; case .quota: "quota" } }
    }

    @Test func aTurnIsToldAsClaudeCodeTellsOne() {
        var one = reader()
        #expect(kinds(one.take("turn/started", ["threadId": "t", "turn": ["id": "1"]])) == ["began"] && one.turn == "1")
        let command: [String: Any] = ["type": "commandExecution", "id": "c", "command": "ls", "aggregatedOutput": "a", "exitCode": 0, "status": "completed"]
        #expect(kinds(one.take("item/started", ["threadId": "t", "item": command])) == ["assistant:tool_use"])
        #expect(kinds(one.take("item/completed", ["threadId": "t", "item": command])) == ["user:tool_result"])
        // A search has no start of its own: its call and its end come together.
        let search: [String: Any] = ["type": "webSearch", "id": "w", "query": "q"]
        #expect(one.take("item/started", ["threadId": "t", "item": search]).isEmpty)
        #expect(kinds(one.take("item/completed", ["threadId": "t", "item": search])) == ["assistant:tool_use", "user:tool_result"])
        #expect(kinds(one.take("item/completed", ["threadId": "t", "item": ["type": "agentMessage", "id": "m", "text": "done"]])) == ["assistant:text"])
        let end = one.take("turn/completed", ["threadId": "t", "turn": ["id": "1", "status": "completed"]])
        #expect(kinds(end) == ["line:success"] && one.turn == nil)
        if case .line(let line)? = end.first { #expect(line["result"] as? String == "done") }
        // Its end was told before `turn/start` was answered: it does not run again.
        one.started("1")
        #expect(one.turn == nil)
    }

    @Test func anotherThreadsEventsAreNotTheConversations() {
        var one = reader()
        #expect(one.take("turn/started", ["threadId": "sub", "turn": ["id": "9"]]).isEmpty && one.turn == nil)
    }

    @Test func outOfQuotaIsItsOwnAndNeverReadAsClaudes() {
        var one = reader()
        let full = one.take("turn/completed", ["threadId": "t", "turn": ["id": "1", "status": "failed", "error": ["message": "You've hit your usage limit", "codexErrorInfo": "usageLimitExceeded"]]])
        #expect(kinds(full) == ["quota"])
        let words = Codex.quotaWords(until: "12-20 08:00").lowercased()
        #expect(!words.contains("hit your") && words.contains("12-20 08:00"))
        let other = one.take("turn/completed", ["threadId": "t", "turn": ["id": "2", "status": "failed", "error": ["message": "m", "codexErrorInfo": ["httpConnectionFailed": [:]]]]])
        #expect(kinds(other) == ["assistant:text", "line:error_during_execution"])
    }

    @Test func aMessageKeepsItsPicturesByPath() {
        let blocks: [[String: Any]] = [["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "AAAA"]], ["type": "text", "text": "w"]]
        let given = Codex.input(blocks) { data, ending in data.count == 3 ? "/x.\(ending)" : nil }
        #expect(given.map { $0["type"] as? String } == ["localImage", "text"] && given.first?["path"] as? String == "/x.png")
    }
}
