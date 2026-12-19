import Foundation
import AgentKit

/// Claude Code's interactive mode, driven from afar: what agentd's `agent-tab` types into it, reads off its screen and
/// its transcript, and tells agentd in `stream-json`, the language agentd spoke with `claude -p`. Only the logic is here,
/// with no terminal, so it is tested on its own; `agent-tab` holds the tmux and the sockets.
///
/// The interactive mode is the one Anthropic counts as Claude Code's own (`entrypoint` `cli`); nothing here sets
/// `CLAUDE_CODE_ENTRYPOINT`, and the environment Claude Code starts in carries no mark of another Claude Code.
public enum ClaudeTUI {
    // MARK: Typing

    /// The most one paste may hold so Claude Code takes it as typed and not as `[Pasted text #N]`: under its 800
    /// characters (a tab counts four), at most two line breaks, and under 1000 bytes with the paste's own marks.
    /// A message pasted whole becomes material to Claude Code, not the person's words.
    public static let partUnits = 780
    public static let partBytes = 988
    public static let partBreaks = 2

    /// The UTF-16 units Claude Code counts, a tab as four.
    public static func units(_ text: String) -> Int {
        text.utf16.count + text.filter { $0 == "\t" }.count * 3
    }

    /// The words in pieces, each taken as typed; together they are the words exactly. A piece never ends inside a
    /// character.
    public static func parts(_ text: String) -> [String] {
        var parts: [String] = []
        var part = ""
        var size = 0, bytes = 0, breaks = 0
        for character in text {
            let string = String(character)
            let more = units(string), moreBytes = string.utf8.count, moreBreaks = character.isNewline ? 1 : 0
            if !part.isEmpty, size + more > partUnits || bytes + moreBytes > partBytes || breaks + moreBreaks > partBreaks {
                parts.append(part)
                part = ""; size = 0; bytes = 0; breaks = 0
            }
            part.append(character)
            size += more; bytes += moreBytes; breaks += moreBreaks
        }
        if !part.isEmpty { parts.append(part) }
        return parts
    }

    // MARK: The screen

    public enum Screen: Equatable, Sendable {
        /// Nothing to type into yet.
        case starting
        /// The prompt waits, empty of a turn.
        case ready
        /// A turn is under way: what is typed now waits in Claude Code's queue.
        case working
        /// A choice is on screen (a question, the trust question): keys go to it, not to the prompt.
        case dialog
    }

    /// What the screen shows, read from its last lines, where Claude Code draws its prompt and its footer. History
    /// above them may quote any of these words.
    public static func screen(_ text: String) -> Screen {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let bottom = lines.suffix(8)
        if bottom.contains(where: { $0.contains("esc to interrupt") }) { return .working }
        // Claude Code 2.1.347 writes these hints in lowercase ("enter to confirm · esc to exit"): any case counts.
        if bottom.contains(where: { let hint = $0.lowercased(); return hint.contains("enter to confirm") || hint.contains("enter to select") || hint.contains("to navigate") }) {
            return .dialog
        }
        let footer = bottom.contains { $0.hasPrefix("⏵⏵") || $0.contains("bypass permissions on") || $0.contains("? for shortcuts") }
        if footer, bottom.contains(where: { $0.hasPrefix("❯") }) { return .ready }
        return .starting
    }

    // MARK: Claude Code's own menus

    /// What to do about a menu Claude Code opened by itself in the middle of a conversation.
    public enum MenuStep: Equatable, Sendable {
        case wait
        /// Esc: it declines, and agrees to nothing.
        case decline
        /// The screen goes to the person.
        case handOn
    }

    /// Decides by what Claude Code writes of itself, never by the words on its screen: `waiting` is its session
    /// file's status (`waitingFor` "dialog open" for a menu). A menu that holds a turn back is declined: Claude Code
    /// then ends the turn and writes why in the transcript (`apiError` `consent_unanswered` for a model that now
    /// needs usage credits), which agentd reads to go on with its fallback model. A menu that holds no turn is one the
    /// person opened (`/model`), and one Esc does not close is not known: both go to the person.
    /// - Parameters:
    ///   - asked: a hook's question waits on agentd, so Claude Code waits for that and not for a menu.
    ///   - holdsTurn: a turn has begun and has no end.
    ///   - open: seconds it has been open; `declined`: seconds since Esc was pressed at it, nil when it was not.
    public static func menu(_ status: Agent.Status, asked: Bool, holdsTurn: Bool, open: TimeInterval,
                            declined: TimeInterval?, patience: TimeInterval = 10) -> MenuStep {
        guard case .waiting(let what) = status, !asked else { return .wait }
        if let declined { return declined >= patience ? .handOn : .wait }
        if what == "dialog open", holdsTurn { return open >= 1 ? .decline : .wait }
        return open >= patience ? .handOn : .wait
    }

    // MARK: The transcript

    /// Claude Code's words for a turn its account's limit refused: "You've hit your session limit · resets 4:20am".
    public static func atLimit(_ said: String) -> Bool {
        let words = said.lowercased()
        return words.contains("hit your") && words.contains("limit")
    }

    /// Reads a conversation's transcript, row by row, and tells it as `claude -p --output-format stream-json` would:
    /// Claude's messages whole, tools' results, the person's own messages sent back, and a turn's end as its result.
    public struct Reader {
        public var session: String
        /// A turn has begun and its result is not told yet.
        public private(set) var open = false
        /// The words the turn's last message said, for its result.
        private var said = ""
        /// The turn's last message is Claude Code's own word of a refusal, not an answer.
        public private(set) var refused = false
        /// The work running in the background now, in the order it began. The interactive mode tells agentd none of
        /// it, as `claude -p` does with `background_tasks_changed`: the transcript shows each start and each end.
        public private(set) var tasks: [RemoteTask] = []
        /// The notices of the work that ended in the row read last: how each ended, for agentd to tell when a tab that
        /// waited on it stops.
        private var endedNow: [[String: Any]] = []
        /// What each tool call that may go to the background is about, by its id, until its result comes.
        private var calls: [String: (kind: String, description: String)] = [:]

        public init(session: String) { self.session = session }

        /// The lines a row becomes: none for Claude Code's own bookkeeping.
        public mutating func take(_ row: [String: Any]) -> [[String: Any]] {
            let before = tasks
            endedNow = []
            var lines: [[String: Any]]
            switch row["type"] as? String {
            case "assistant":
                lines = assistant(row)
            case "user":
                started(row)
                ended(row["origin"] as? [String: Any] == nil ? nil : words(row))
                lines = user(row)
            case "queue-operation" where row["operation"] as? String == "enqueue":
                // A notice queued while a turn runs is read inside it, with no row of its own: its queueing tells it.
                ended(row["content"] as? String)
                lines = []
            case "system" where row["subtype"] as? String == "turn_duration":
                lines = end().map { [$0] } ?? []
            case "custom-title":
                // A name given in the middle of a turn (`/rename`, or a line written into the transcript): agentd
                // reads names from the transcript, and tells the tabs again on this word.
                lines = [["type": "system", "subtype": "agent_renamed", "session_id": session]]
            default:
                lines = []
            }
            if tasks != before {
                var line = tasksChanged()
                if !endedNow.isEmpty { line["ended"] = endedNow }
                lines.insert(line, at: 0)
            }
            return lines
        }

        /// Claude Code started again: its background work ended with it. The line to tell, if any ran.
        public mutating func restarted() -> [String: Any]? {
            calls = [:]
            guard !tasks.isEmpty else { return nil }
            tasks = []
            // Marked, so agentd knows no notice will come for them: they did not finish, they were ended.
            var line = tasksChanged()
            line["agent_cut"] = true
            return line
        }

        /// The background work as `claude -p` tells it, for a agentd that connects.
        public func tasksChanged() -> [String: Any] {
            ["type": "system", "subtype": "background_tasks_changed", "session_id": session,
             "tasks": tasks.map { ["task_id": $0.id, "task_type": $0.kind, "description": $0.description] }]
        }

        /// A tool's result that sent its work to the background: a shell, a subagent or a Monitor.
        private mutating func started(_ row: [String: Any]) {
            let blocks = (row["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            guard let use = blocks.first(where: { $0["type"] as? String == "tool_result" })?["tool_use_id"] as? String,
                  let call = calls.removeValue(forKey: use) else { return }
            let result = row["toolUseResult"] as? [String: Any] ?? [:]
            let id: String?
            switch call.kind {
            case "local_bash": id = result["backgroundTaskId"] as? String
            case "local_agent": id = result["status"] as? String == "async_launched" ? result["agentId"] as? String : nil
            default: id = result["taskId"] as? String
            }
            guard let id, !tasks.contains(where: { $0.id == id }) else { return }
            tasks.append(RemoteTask(id: id, kind: call.kind, description: call.description))
        }

        /// A task's notice that it is over: completed, failed, killed or stopped. A Monitor's notice of an event
        /// carries no status, and the Monitor runs on.
        private mutating func ended(_ notice: String?) {
            guard let notice, notice.contains("<task-notification>"),
                  let id = Self.tag("task-id", in: notice), let status = Self.tag("status", in: notice) else { return }
            guard tasks.contains(where: { $0.id == id }) else { return }
            tasks.removeAll { $0.id == id }
            var ended: [String: Any] = ["task_id": id, "status": status]
            if let summary = Self.tag("summary", in: notice) { ended["summary"] = summary }
            if let file = Self.tag("output-file", in: notice) { ended["output_file"] = file }
            endedNow.append(ended)
        }

        private static func tag(_ name: String, in text: String) -> String? {
            guard let open = text.range(of: "<\(name)>"),
                  let close = text.range(of: "</\(name)>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound])
        }

        private func words(_ row: [String: Any]) -> String {
            let content = (row["message"] as? [String: Any])?["content"]
            return (content as? String) ?? (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        }

        /// The screen shows the prompt again: a turn that wrote no end of its own ends now. Nil when none is open.
        public mutating func idle() -> [String: Any]? { end() }

        private mutating func begin() {
            if !open { said = ""; refused = false }
            open = true
        }

        private mutating func end() -> [String: Any]? {
            guard open else { return nil }
            open = false
            return ["type": "result", "subtype": refused ? "error_during_execution" : "success", "is_error": refused,
                    "result": said, "session_id": session]
        }

        /// Whether a transcript row's `timestamp` is from the last 2 minutes. A row with no readable time counts as
        /// recent, as before.
        static func recent(_ stamp: String?, now: Date = Date()) -> Bool {
            guard let stamp else { return true }
            let withFraction = ISO8601DateFormatter()
            withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let at = withFraction.date(from: stamp) ?? ISO8601DateFormatter().date(from: stamp) else { return true }
            return now.timeIntervalSince(at) < 120
        }

        private mutating func assistant(_ row: [String: Any]) -> [[String: Any]] {
            begin()
            let message = row["message"] as? [String: Any] ?? [:]
            for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let input = block["input"] as? [String: Any] else { continue }
                let description = input["description"] as? String ?? ""
                // Its result says whether it went to the background: a shell also goes there by itself past its timeout.
                switch block["name"] as? String {
                case "Bash": calls[id] = ("local_bash", description)
                case "Agent": calls[id] = ("local_agent", description)
                case "Monitor": calls[id] = ("monitor", description)
                default: break
                }
            }
            // Words Claude Code writes in Claude's place with no error, as the "No response requested." of a turn
            // that chose to say nothing: no one said them, and the turn did not fail.
            if message["model"] as? String == "<synthetic>", row["isApiErrorMessage"] as? Bool != true { return [] }
            var line: [String: Any] = ["type": "assistant", "message": message, "session_id": session, "parent_tool_use_id": NSNull()]
            for key in ["uuid", "isApiErrorMessage", "error", "apiError"] { if let value = row[key] { line[key] = value } }
            let texts = (message["content"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            if !texts.isEmpty { said = texts.joined(separator: "\n") }
            let error = row["isApiErrorMessage"] as? Bool == true || message["model"] as? String == "<synthetic>"
            refused = error
            var lines = [line]
            // The interactive mode tells no rate limit of its own: its words for a refusal do.
            // Only a refusal written just now: a conversation copied to another account carries the old account's
            // refusal in its history, and reading that again must not send the new account away too.
            if error, atLimit(said), Self.recent(row["timestamp"] as? String) {
                lines.append(["type": "rate_limit_event", "rate_limit_info": ["status": "rejected"], "session_id": session])
            }
            return lines
        }

        private mutating func user(_ row: [String: Any]) -> [[String: Any]] {
            guard row["isMeta"] as? Bool != true, let message = row["message"] as? [String: Any] else { return [] }
            // The summary Claude Code writes when it compacts is its own note, not the person's words: a mark, as
            // `compact_boundary` in its print mode, never a message sent back as taken.
            if row["isCompactSummary"] as? Bool == true || row["isVisibleInTranscriptOnly"] as? Bool == true {
                var mark: [String: Any] = ["type": "system", "subtype": "compact_boundary", "session_id": session]
                if let uuid = row["uuid"] { mark["uuid"] = uuid }
                return [mark]
            }
            var line: [String: Any] = ["type": "user", "message": message, "session_id": session, "parent_tool_use_id": NSNull()]
            if let uuid = row["uuid"] { line["uuid"] = uuid }
            let content = message["content"]
            let blocks = content as? [[String: Any]] ?? []
            // A tool's result goes on within the turn.
            if blocks.contains(where: { $0["type"] as? String == "tool_result" }) { return [line] }
            let words = (content as? String) ?? blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if words.hasPrefix("[Request interrupted by user") {
                return [line] + (end().map { [$0] } ?? [])
            }
            // The person's own message: sent back as taken, as `--replay-user-messages` did.
            line["isReplay"] = true
            begin()
            said = ""
            return [line]
        }
    }

    /// A message typed into the prompt, waiting for the transcript to show Claude Code took it.
    public struct Typed: Sendable {
        public let uuid: String
        public let words: String
        /// A slash command: the transcript names it, not its words.
        public let command: Bool

        public init(uuid: String, words: String, command: Bool) {
            self.uuid = uuid
            self.words = words
            self.command = command
        }

        static func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }

        /// The id Claude Code keeps a queued message under when its running turn takes it: the `queued_command`
        /// attachment it writes there (not a user row) carries this message's words and that id as `source_uuid`.
        /// Nil for any other row, and for another message's.
        public func absorbed(by row: [String: Any]) -> String? {
            guard row["type"] as? String == "attachment", let attachment = row["attachment"] as? [String: Any],
                  attachment["type"] as? String == "queued_command", let id = attachment["source_uuid"] as? String,
                  let prompt = attachment["prompt"] as? String
            else { return nil }
            let mine = Self.plain(words)
            return Self.plain(prompt) == mine || Self.withoutMarkers(prompt) == mine ? id : nil
        }

        /// Claude Code's queue row for a message with pictures puts each picture's marker before the words:
        /// "[Image #4][image 2] words", where agent-tab typed "[image 2] words".
        static func withoutMarkers(_ text: String) -> String {
            var rest = Substring(text)
            while rest.hasPrefix("[Image #"), let end = rest.firstIndex(of: "]") { rest = rest[rest.index(after: end)...] }
            return plain(String(rest))
        }

        /// Whether this row is Claude Code taking the message: as the turn's first words, or into its queue while
        /// it works.
        public func taken(by row: [String: Any]) -> Bool {
            let mine = Self.plain(words)
            switch row["type"] as? String {
            case "queue-operation":
                guard row["operation"] as? String == "enqueue", let content = row["content"] as? String else { return false }
                return Self.plain(content) == mine || Self.withoutMarkers(content) == mine
            case "user":
                guard let message = row["message"] as? [String: Any] else { return false }
                if let content = message["content"] as? String {
                    if command {
                        let name = mine.split(separator: " ").first.map(String.init) ?? mine
                        return content.contains("<command-name>\(name)</command-name>")
                    }
                    return Self.plain(content) == mine
                }
                let blocks = message["content"] as? [[String: Any]] ?? []
                guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return false }
                let text = Self.plain(blocks.compactMap { $0["text"] as? String }.joined(separator: "\n"))
                return mine.isEmpty ? blocks.contains { $0["type"] as? String == "image" } : text.hasSuffix(mine)
            default:
                return false
            }
        }
    }

    // MARK: Starting Claude Code

    /// The environment Claude Code starts in: agentd's own, without any mark of a Claude Code or a tmux it may have
    /// been started from, so the run counts as the interactive mode's own and finds no outer session. Without the
    /// user's bus too: a tmux built with systemd moves each pane it can into a scope of its own (`tmux-spawn-…`),
    /// out of the cgroup agentd stops a tab with, and closing the tab would leave Claude Code running.
    public static func environment(_ from: [String: String]) -> [String: String] {
        var kept = from.filter { key, _ in
            !(key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" || key.hasPrefix("CLAUDE_PLUGIN_") || key == "CLAUDE_PID"
              || key == "CLAUDE_EFFORT" || key == "CLAUDE_CONFIG_DIR" || key == "TMUX" || key == "TMUX_PANE"
              || key == "NOTIFY_SOCKET" || key.hasPrefix("LISTEN_") || key.hasPrefix("WATCHDOG_")
              || key == "DBUS_SESSION_BUS_ADDRESS" || key == "XDG_RUNTIME_DIR")
        }
        kept["TERM"] = "xterm-256color"
        // The host runs the Claude Code version this release was tested with (`ClaudePin`): it never updates itself.
        kept["DISABLE_AUTOUPDATER"] = "1"
        if kept["LANG"] == nil { kept["LANG"] = "C.UTF-8" }
        return kept
    }

    /// The settings given on the command line, so no file of the owner's changes: no warning before a bypassed
    /// permission mode the owner chose, the agent's memory folder, the host's own tools allowed, and every question
    /// and permission Claude Code would draw asked through `hook` instead. `guard` is the host's gate on every tool
    /// call (`Guard`), with Claude Code's own deny rules for the same credentials beside it.
    public static func settings(hook: String, guard gate: String? = nil, effort: String?, plugins: [String: Bool]?,
                                memory: String? = nil, home: Bool = true, allow: [String] = []) -> String {
        let call: [[String: Any]] = [["type": "command", "command": hook, "timeout": 86400]]
        var before: [[String: Any]] = [["matcher": "AskUserQuestion|ExitPlanMode", "hooks": call]]
        // The gate fails closed: a crash or a timeout refuses the call (Claude Code 2.1.295 and later).
        if let gate {
            before.append(["matcher": "*", "hooks": [["type": "command", "command": gate, "timeout": 86400, "onFailure": "block"]]])
        }
        var object: [String: Any] = [
            "skipDangerousModePermissionPrompt": true,
            "hooks": [
                "PreToolUse": before,
                "PermissionRequest": [["matcher": "*", "hooks": call]],
            ],
            // A settings file cannot turn the gate off: the command line comes before every file but the managed one.
            "disableAllHooks": false,
            // The classic renderer, named, so no tab starts at the menu that offers the fullscreen one: the screens
            // this bridge reads are the classic renderer's.
            "tui": "default",
            "permissions": ["allow": baseAllow(home: home) + allow, "deny": Guard.denyRules],
        ]
        if let memory { object["autoMemoryDirectory"] = memory }
        if let effort { object["effortLevel"] = effort }
        if let plugins, !plugins.isEmpty { object["enabledPlugins"] = plugins }
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The calls that never wait for the owner. Home runs the host: all of its own `agent` tools. A work tab reads
    /// its tasks, reports, hands its task to the owner and closes it; filing a task or anything of tabs asks first.
    public static func baseAllow(home: Bool) -> [String] {
        let tools = home ? ["mcp__agent"] : ["task_list", "task_wait", "task_done", "tab_list"].map { "mcp__agent__" + $0 }
        return tools + ["Bash(agent report:*)"]
    }

    /// Claude Code's arguments: the interactive mode's, never `-p`.
    public static func arguments(session: String, resume: Bool, mode: String = "default", model: String?, settings: String,
                                 voice: String?, note: String? = nil, mcp: String? = nil) -> [String] {
        var args = [resume ? "--resume" : "--session-id", session, "--permission-mode", mode, "--settings", settings]
        if let model { args += ["--model", model] }
        // The host's own MCP server (`agent`), added to the owner's: the same tools in home and in every tab.
        if let mcp, !mcp.isEmpty { args += ["--mcp-config", mcp] }
        // The voice file is read at each start; the snapshot would keep a conversation's first system prompt.
        if let voice { args += ["--system-prompt-snapshot", "off", "--append-system-prompt-file", voice] }
        // A work tab's note from agentd: kept by the snapshot from the conversation's first start, so it costs no
        // rewrite of the prompt cache; a conversation begun before it never hears it.
        else if let note, !note.isEmpty { args += ["--append-system-prompt", note] }
        return args
    }

    /// Whether a restart that was asked for is due now: something it starts with changed (or it was forced), and no
    /// work runs in the background that it would end, unless that has waited `longest` seconds already.
    public static func restartDue(changed: Bool, forced: Bool, tasks: Int, waited: TimeInterval, longest: TimeInterval = 1200) -> Bool {
        guard changed || forced else { return false }
        return tasks == 0 || waited >= longest
    }

    // MARK: The hook

    /// A hook's call as the `can_use_tool` request agentd answers. `askRules` are the owner's `ask` rules for the
    /// call's folder (`askRules(_:)`), nil when a settings file could not be read. A `PermissionRequest` hook is
    /// not told why Claude Code asks (an `ask` rule or a safety check look the same, measured on 2.1.351), so a
    /// request for a tool that any `ask` rule names is marked as the rule's, and agentd leaves it to the person.
    public static func canUseTool(_ call: [String: Any], askRules: [String]? = []) -> [String: Any] {
        let event = call["hook_event_name"] as? String ?? ""
        let tool = call["tool_name"] as? String ?? ""
        var request: [String: Any] = ["subtype": "can_use_tool", "tool_name": tool, "input": call["tool_input"] as? [String: Any] ?? [:]]
        if let id = call["tool_use_id"] { request["tool_use_id"] = id }
        request["decision_reason_type"] = event == "PermissionRequest" ? "permission_request" : "pre_tool_use"
        if event == "PreToolUse" { request["requires_user_interaction"] = true }
        // Why the host's gate asks the owner (`Guard`): shown with the request.
        if let reason = call["agent_guard"] as? String { request["reason"] = reason }
        if event == "PermissionRequest" {
            // Unreadable settings may hold a rule: closed, never allowed.
            if let rules = askRules {
                if let rule = askRule(for: tool, in: rules) { request["matched_ask_rule"] = rule }
            } else {
                request["matched_ask_rule"] = "(a settings file could not be read)"
            }
        }
        return request
    }

    // MARK: The owner's ask rules

    /// The settings files Claude Code may take `permissions.ask` from for a call in `cwd`: the managed ones, the
    /// account's and the shared user settings, and `.claude/settings.json` and `.claude/settings.local.json` in
    /// `cwd` and every folder above it. More than Claude Code reads for one call: a rule read too many asks the
    /// person once too often, a rule missed would be allowed without them.
    public static func settingsFiles(cwd: String?, config: String, home: String, managed: String = "/etc/claude-code") -> [String] {
        var files = [managed + "/managed-settings.json"]
        let dropIns = managed + "/managed-settings.d"
        if let names = try? FileManager.default.contentsOfDirectory(atPath: dropIns) {
            files += names.filter { $0.hasSuffix(".json") }.sorted().map { dropIns + "/" + $0 }
        }
        files += [config + "/settings.json", home + "/.claude/settings.json"]
        if let cwd, cwd.hasPrefix("/") {
            var folder = URL(fileURLWithPath: cwd).standardizedFileURL
            while true {
                files += [folder.path + "/.claude/settings.json", folder.path + "/.claude/settings.local.json"]
                let up = folder.deletingLastPathComponent()
                if up.path == folder.path { break }
                folder = up
            }
        }
        var seen = Set<String>()
        return files.filter { seen.insert($0).inserted }
    }

    /// The `permissions.ask` rules of the files that exist, in order; nil when one that exists cannot be read as
    /// settings, since it may hold a rule.
    public static func askRules(_ files: [String]) -> [String]? {
        var rules: [String] = []
        for path in files {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let data = FileManager.default.contents(atPath: path),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            guard let permissions = object["permissions"] else { continue }
            guard let table = permissions as? [String: Any] else { return nil }
            guard let ask = table["ask"] else { continue }
            guard let list = ask as? [Any] else { return nil }
            for rule in list {
                guard let text = rule as? String else { return nil }
                rules.append(text)
            }
        }
        return rules
    }

    /// Every `allow`, `ask` and `deny` rule of the files that exist, as `list_permission_rules` tells them: the
    /// rule, its behavior and the file it came from. Nil when a file that exists cannot be read as settings.
    public static func permissionRules(_ files: [String]) -> [[String: Any]]? {
        var rules: [[String: Any]] = []
        for path in files {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let data = FileManager.default.contents(atPath: path),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            guard let permissions = object["permissions"] else { continue }
            guard let table = permissions as? [String: Any] else { return nil }
            for behavior in ["deny", "ask", "allow"] {
                guard let list = table[behavior] else { continue }
                guard let texts = list as? [String] else { return nil }
                rules += texts.map { ["rule": $0, "behavior": behavior, "source": path] }
            }
        }
        return rules
    }

    /// The first `ask` rule that names `tool`, judged by the tool's name alone (`Bash(touch *)` names every Bash
    /// call): the content of a rule is Claude Code's to match, and a match missed here would be allowed without
    /// the person. `mcp__server` names each of that server's tools; a name with `*`, or one that cannot be read,
    /// names every tool.
    public static func askRule(for tool: String, in rules: [String]) -> String? {
        rules.first { rule in
            let name = rule.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: false).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if name.isEmpty || name.contains("*") { return true }
            return name == tool || tool.hasPrefix(name + "__")
        }
    }

    /// agentd's answer as the hook's output.
    public static func hookOutput(event: String, response: [String: Any]) -> String {
        let allow = response["behavior"] as? String == "allow"
        let message = response["message"] as? String ?? "Declined."
        var out: [String: Any] = ["hookEventName": event]
        if event == "PermissionRequest" {
            var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
            if allow, let input = response["updatedInput"] { decision["updatedInput"] = input }
            if !allow { decision["message"] = message }
            out["decision"] = decision
        } else {
            out["permissionDecision"] = allow ? "allow" : "deny"
            if allow, let input = response["updatedInput"] { out["updatedInput"] = input }
            if !allow { out["permissionDecisionReason"] = message }
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": out])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: Models, from Claude Code's headless mode

extension ClaudeTUI {
    /// The request that asks a `claude -p` in `stream-json` for the models it offers.
    public static let modelsRequest = #"{"type":"control_request","request_id":"models","request":{"subtype":"list_models"}}"# + "\n"

    /// The models in a `claude -p`'s answer to `modelsRequest`, as `list_models` tells them; nil when it gave none.
    public static func models(_ output: String) -> [[String: Any]]? {
        for line in output.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["type"] as? String == "control_response",
                  let response = object["response"] as? [String: Any], response["request_id"] as? String == "models",
                  response["subtype"] as? String == "success",
                  let models = (response["response"] as? [String: Any])?["models"] as? [[String: Any]], !models.isEmpty
            else { continue }
            return models
        }
        return nil
    }
}

// MARK: MCP, through Claude Code's own `claude mcp` commands

extension ClaudeTUI {
    /// The servers `claude mcp list` names, as `mcp_status` tells them: name, status (`connected`, `failed`,
    /// `needs-auth`, `pending`, `disabled`) and a failure's words. Where a server lives is left out: a URL or a
    /// command may carry a key.
    public static func mcpServers(_ list: String) -> [[String: Any]] {
        let marks = ["✔", "✘", "!", "⏸", "Not checked", "Disabled"]
        var servers: [[String: Any]] = []
        for raw in list.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = line.range(of: ": ") else { continue }
            // The last " - " that a status follows: a command may hold one of its own.
            var at = line.endIndex
            var said: Substring?
            while let dash = line.range(of: " - ", options: .backwards, range: line.startIndex..<at) {
                let rest = line[dash.upperBound...]
                if marks.contains(where: { rest.hasPrefix($0) }) { said = rest; break }
                at = dash.lowerBound
            }
            guard let said, colon.lowerBound < line.endIndex else { continue }
            var server: [String: Any] = ["name": String(line[..<colon.lowerBound])]
            if said.contains("Connected") && said.hasPrefix("✔") {
                server["status"] = "connected"
            } else if said.contains("Needs authentication") {
                server["status"] = "needs-auth"
            } else if said.hasPrefix("⏸") || said.hasPrefix("Not checked") {
                server["status"] = "pending"
            } else if said.hasPrefix("Disabled") {
                server["status"] = "disabled"
            } else {
                server["status"] = "failed"
                var why = said.drop(while: { $0 == "✘" || $0 == "!" || $0 == " " })
                if why.hasPrefix("Failed to connect") { why = why.dropFirst("Failed to connect".count) }
                let words = why.trimmingCharacters(in: CharacterSet(charactersIn: " —:-"))
                if !words.isEmpty { server["error"] = words }
            }
            servers.append(server)
        }
        return servers
    }

    /// The page `claude mcp login --no-browser` asks to sign in on, and the port on localhost the browser comes back
    /// to, when it names one.
    public static func signIn(_ screen: String) -> (url: String, port: Int?)? {
        guard let start = screen.range(of: "Visit this URL to authorize:") else { return nil }
        let after = screen[start.upperBound...]
        guard let link = after.split(whereSeparator: { $0 == " " || $0 == "\n" }).first(where: { $0.hasPrefix("https://") || $0.hasPrefix("http://") })
        else { return nil }
        let url = String(link)
        let back = URLComponents(string: url)?.queryItems?.first { $0.name == "redirect_uri" }?.value.flatMap(URLComponents.init(string:))
        let port = back.flatMap { ["localhost", "127.0.0.1"].contains($0.host ?? "") ? $0.port : nil }
        return (url, port)
    }

    /// How a sign-in ended, read off its screen: `.some(nil)` signed in, `.some(words)` failed with them, nil not yet.
    public static func signedIn(_ screen: String) -> String?? {
        if screen.contains("Authenticated with") { return .some(nil) }
        for line in screen.split(separator: "\n") where line.hasPrefix("Couldn't") || line.hasPrefix("Error") || line.contains("failed") {
            return .some(line.trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}
