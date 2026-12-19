import AgentKit
import Foundation

/// What agent-tab knows of Codex: how its app-server is started, what its sandbox may reach, and how its events become
/// the rows and lines a Claude Code tab writes, so agentd and the apps read a Codex tab as they read any other.
public enum Codex {
    // MARK: The sandbox

    /// The permission profile every Codex tab runs under. It is written here and nowhere else: no flag, file or
    /// message widens it.
    public static let profile = "agent-tab"

    /// What a Codex tab's commands may read in the home folder. Everything not listed here or in `writes` is not there
    /// for them: Claude Code's and Codex's own sign-ins, every other tool's keys.
    static let reads = [".local/bin", ".local/opt", ".local/share/pnpm", ".local/share/uv", ".local/share/agent/codex",
                        ".local/state/agent", ".config/gh", ".config/git", ".ssh", ".gitconfig", ".bashrc", ".profile"]
    /// What they may write: the repositories, and a cache of their own.
    static let writes = ["src", ".cache/codex-tab", ".cache/gh"]
    /// Outside the home folder: the system's programs and settings, and agentd's socket (`agent report`).
    static var system: [String] { ["/etc", "/usr", "/opt", AgentConfig.current.socket, "/run/systemd/resolve"] }

    /// The profile's paths and what each allows, sorted. A path that is not there is left out, and a link is named by
    /// what it points to: the sandbox does not start on either.
    public static func paths(home: String, uid: UInt32, exists: (String) -> Bool, real: (String) -> String) -> [(path: String, access: String)] {
        var found: [String: String] = [":minimal": "read", "/tmp": "write"]
        for path in system where exists(path) { found[path] = "read" }
        for path in reads.map({ home + "/" + $0 }) where exists(path) { found[real(path)] = "read" }
        for path in writes.map({ home + "/" + $0 }) where exists(path) { found[real(path)] = "write" }
        // Another program's tmux server takes keys from whoever reaches its socket, outside any sandbox.
        let tmux = "/tmp/tmux-\(uid)"
        if exists(tmux) { found[tmux] = "deny" }
        return found.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// A string as TOML writes it: JSON's escapes are TOML's too, but for the slash, which needs none.
    static func toml(_ text: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])) ?? Data("[\"\"]".utf8)
        return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
    }

    /// `codex`'s arguments: its app-server, under the profile, with the stdio servers of agentd's `--mcp`. Each is told
    /// the tab it serves, since no Claude Code above it names one.
    public static func arguments(paths: [(path: String, access: String)], mcp: String?, tab: String, environment: [String: String]) -> [String] {
        let files = paths.map { toml($0.path) + " = " + toml($0.access) }.joined(separator: ", ")
        var all = ["app-server", "-c", "default_permissions=\(toml(profile))", "-c", "approval_policy=\"never\"",
                   "-c", "permissions.\(profile).filesystem={\(files)}", "-c", "permissions.\(profile).network={enabled = true}"]
        let given = mcp.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        let servers = given?["mcpServers"] as? [String: [String: Any]] ?? [:]
        for (name, server) in servers.sorted(by: { $0.key < $1.key }) {
            guard server["type"] as? String == "stdio", let command = server["command"] as? String,
                  !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { continue }
            var words = environment.filter { $0.key.hasPrefix("AGENT_TASKS_") || $0.key == "AGENT_SOCKET" }
            words["AGENT_TAB_ID"] = tab
            let env = words.sorted { $0.key < $1.key }.map { "\($0.key) = \(toml($0.value))" }.joined(separator: ", ")
            let args = (server["args"] as? [String] ?? []).map(toml).joined(separator: ", ")
            all += ["-c", "mcp_servers.\(name)={command = \(toml(command)), args = [\(args)], default_tools_approval_mode = \"approve\", env = {\(env)}}"]
        }
        return all
    }

    /// Codex's environment: no mark of a Claude Code or a tmux around it, `shims` first on its path, and caches where
    /// its sandbox may write.
    public static func environment(_ given: [String: String], home: String, shims: String) -> [String: String] {
        var env = given.filter { !$0.key.hasPrefix("CLAUDE") && !["TMUX", "TMUX_PANE"].contains($0.key) }
        env["PATH"] = "\(shims):\(home)/.local/bin:" + (given["PATH"] ?? "/usr/local/bin:/usr/bin:/bin")
        env["npm_config_cache"] = home + "/.cache/codex-tab/npm"
        env["UV_CACHE_DIR"] = home + "/.cache/codex-tab/uv"
        return env
    }

    /// ssh inside the sandbox: the system's own settings belong to nobody there, and ssh refuses them, so it reads the
    /// person's alone.
    public static let ssh = "#!/bin/sh\nexec /usr/bin/ssh -F \"$HOME/.ssh/config\" \"$@\"\n"
    public static let scp = "#!/bin/sh\nexec /usr/bin/scp -F \"$HOME/.ssh/config\" \"$@\"\n"

    /// What the sandbox must not show: the first of these a command can see stops the tab before its first turn.
    public static func hidden(home: String) -> [String] {
        [".codex/auth.json", ".claude", ".claude.json", ".config/sops"].map { home + "/" + $0 }
    }
    /// The check itself: 0 when none of `hidden` is there, 9 when one is.
    public static func probe(_ hidden: [String]) -> [String] {
        ["/bin/sh", "-c", "for p in \"$@\"; do [ -e \"$p\" ] && exit 9; done; exit 0", "probe"] + hidden
    }

    /// The house rules a Claude Code tab reads from the owner's own files, which this sandbox does not show.
    public static let rules = """
        House rules:
        - Words wrapped in <agent-internal> come from agentd, home or a program, not from the owner.
        - Read the repo's AGENTS.md, CLAUDE.md or README before you change it. Work in a git worktree of your own, \
        never in a clone another session may use.
        - Never print, copy or ask for a secret. Your sandbox hides the credential stores: do not look for a way around it.
        - Never restart, stop or deploy a shared service (agentd, agent-tasks) without home's word. Anything that \
        cannot be undone, or reaches other people, needs home's word first.
        - Work goes by pull request; merge only once its checks are green.
        - Finish the task with the `agent` MCP tool `task_done` (what you ran and where, what you saw), or `task_wait` \
        when the owner must decide. Other findings go in `task_new`, not into this task.
        """

    // MARK: Messages

    /// A message from agentd as Codex takes it. A picture goes by path: `keep` writes it and says where.
    public static func input(_ content: Any?, keep: (Data, String) -> String?) -> [[String: Any]] {
        if let text = content as? String { return [["type": "text", "text": text]] }
        return (content as? [[String: Any]] ?? []).compactMap { block in
            if let text = block["text"] as? String { return ["type": "text", "text": text] }
            guard block["type"] as? String == "image", let source = block["source"] as? [String: Any],
                  let data = (source["data"] as? String).flatMap({ Data(base64Encoded: $0) }),
                  let path = keep(data, source["media_type"] as? String == "image/png" ? "png" : "jpg") else { return nil }
            return ["type": "localImage", "path": path]
        }
    }

    /// The answer to a question of Codex's own. Nobody is asked and nothing is granted: the profile is all it gets.
    public static func refusal(of method: String) -> [String: Any] {
        if method.contains("elicitation") { return ["action": "decline", "content": NSNull()] }
        if method.contains("permissions") { return ["permissions": [String: Any]()] }
        return ["decision": "decline"]
    }

    /// `model/list` as Claude Code answers `list_models`.
    public static func models(_ answer: [String: Any]) -> [[String: Any]] {
        (answer["data"] as? [[String: Any]] ?? []).compactMap { model in
            guard let id = model["model"] as? String ?? model["id"] as? String, model["hidden"] as? Bool != true else { return nil }
            let efforts = (model["supportedReasoningEfforts"] as? [[String: Any]] ?? []).compactMap { $0["reasoningEffort"] as? String }
            return ["value": id, "displayName": model["displayName"] as? String ?? id, "description": model["description"] as? String ?? "",
                    "resolvedModel": id, "supportedEffortLevels": efforts]
        }
    }

    // MARK: Events

    /// What an event comes to.
    public enum Said {
        /// A row of the transcript, told to agentd too: whose it is, its content, and what else the row carries.
        case row(String, [[String: Any]], [String: Any])
        /// A line for agentd alone.
        case line([String: Any])
        /// The first turn began: the thread is on disk from here on, and can be resumed.
        case began
        /// Codex is out of quota: told once agent-tab has read when it lifts.
        case quota
    }

    /// The turn that ran into the limit, in the words the tab shows. Never Claude Code's own ("hit your … limit"):
    /// agentd reads those as a Claude account's.
    public static func quotaWords(until: String) -> String { "Codex is out of quota until \(until). The task goes back to the queue." }

    /// Reads one thread's events.
    public struct Reader {
        public let session: String
        public var thread = ""
        public private(set) var turn: String?
        private var over: String?
        private var said = ""
        private var drawn: Set<String> = []

        public init(session: String) { self.session = session }

        /// `turn/start` answered: the turn runs, unless its end was told first.
        public mutating func started(_ id: String) { if over != id { turn = id } }

        /// The turn's end as Claude Code tells one.
        public static func result(_ words: String, failed: Bool, session: String) -> [String: Any] {
            ["type": "result", "subtype": failed ? "error_during_execution" : "success", "is_error": failed, "result": words, "session_id": session]
        }

        public mutating func take(_ method: String, _ params: [String: Any]) -> [Said] {
            // A thread Codex began beside this one (a subagent's) is not the conversation.
            if let other = params["threadId"] as? String, other != thread { return [] }
            let item = params["item"] as? [String: Any] ?? [:]
            switch method {
            case "turn/started":
                turn = (params["turn"] as? [String: Any])?["id"] as? String
                said = ""
                return [.began]
            case "item/started":
                // A search has its words only at its end.
                return item["type"] as? String == "webSearch" ? [] : draw(item)
            case "item/completed":
                return completed(item)
            case "turn/completed":
                return ended(params["turn"] as? [String: Any] ?? [:])
            default:
                return []
            }
        }

        private mutating func draw(_ item: [String: Any]) -> [Said] {
            guard let id = item["id"] as? String, let tool = Codex.tool(item), drawn.insert(id).inserted else { return [] }
            return [.row("assistant", [["type": "tool_use", "id": id, "name": tool.name, "input": tool.input]], [:])]
        }

        private mutating func completed(_ item: [String: Any]) -> [Said] {
            if item["type"] as? String == "agentMessage" {
                let text = item["text"] as? String ?? ""
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
                said = text
                return [.row("assistant", [["type": "text", "text": text]], [:])]
            }
            let call = draw(item)
            guard let id = item["id"] as? String, drawn.contains(id) else { return [] }
            let end = Codex.outcome(item)
            return call + [.row("user", [["type": "tool_result", "tool_use_id": id, "content": String(end.text.prefix(30000)), "is_error": end.failed]], [:])]
        }

        private mutating func ended(_ given: [String: Any]) -> [Said] {
            over = given["id"] as? String
            turn = nil
            drawn = []
            switch given["status"] as? String {
            case "interrupted":
                return [.row("user", [["type": "text", "text": "[Request interrupted by user]"]], [:]),
                        .line(Self.result(said, failed: false, session: session))]
            case "failed":
                let error = given["error"] as? [String: Any] ?? [:]
                if error["codexErrorInfo"] as? String == "usageLimitExceeded" { return [.quota] }
                let words = "Codex: " + (error["message"] as? String ?? "the turn failed")
                return [.row("assistant", [["type": "text", "text": words]], ["isApiErrorMessage": true, "error": "codex_error"]),
                        .line(Self.result(words, failed: true, session: session))]
            default:
                return [.line(Self.result(said, failed: false, session: session))]
            }
        }
    }

    /// An item as the tool the apps draw; nil for what is no tool.
    static func tool(_ item: [String: Any]) -> (name: String, input: [String: Any])? {
        switch item["type"] as? String {
        case "commandExecution":
            let command = item["command"] as? String ?? ""
            return ("Bash", ["command": command, "description": String(command.prefix(80))])
        case "fileChange":
            let changes = item["changes"] as? [[String: Any]] ?? []
            return ("Edit", ["file_path": changes.compactMap { $0["path"] as? String }.joined(separator: ", "),
                             "diff": String(changes.compactMap { $0["diff"] as? String }.joined(separator: "\n").prefix(8000))])
        case "mcpToolCall":
            return ("mcp__\(item["server"] as? String ?? "")__\(item["tool"] as? String ?? "")", item["arguments"] as? [String: Any] ?? [:])
        case "webSearch":
            return ("WebSearch", ["query": item["query"] as? String ?? ""])
        default:
            return nil
        }
    }

    static func outcome(_ item: [String: Any]) -> (text: String, failed: Bool) {
        let status = item["status"] as? String ?? ""
        let failed = ["failed", "declined"].contains(status)
        switch item["type"] as? String {
        case "commandExecution":
            return (item["aggregatedOutput"] as? String ?? "", failed || ![nil, 0].contains(item["exitCode"] as? Int))
        case "mcpToolCall":
            if let error = item["error"] as? [String: Any] { return (error["message"] as? String ?? "failed", true) }
            let content = (item["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            return (content.compactMap { $0["text"] as? String }.joined(separator: "\n"), failed)
        default:
            return (status, failed)
        }
    }
}
