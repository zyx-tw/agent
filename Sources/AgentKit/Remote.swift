import Foundation

/// A Claude Code session on the Mac, as a client lists it.
public struct RemoteSession: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    /// The status in words, like "Working" or "Needs you".
    public let status: String
    public let working: Bool
    public let waiting: Bool
    /// Its turn is done, but work it started still runs in the background: it waits on that, not on you.
    public let background: Bool
    /// When the status last changed, in milliseconds since 1970.
    public let since: Double
    /// Stopped by a usage limit with no account free (status `Limited`): when the soonest limit lifts and it goes on by
    /// itself, in milliseconds since 1970.
    public var limited: Double?
    /// Why a tab shows `Stopped`: its run ended on its own and nothing has started it again.
    public var problem: String?
    /// The last sentence Claude wrote in the conversation, for a list of tabs. Nil for home and for a tab with none.
    public var said: String?
    /// What runs in the tab when it is not Claude Code: `codex`.
    public var engine: String?
    /// The conversation ids the tab had before this one, oldest first; nil when it always had this one.
    public var was: [String]?

    public init(id: String, name: String, status: String, working: Bool, waiting: Bool, background: Bool = false, since: Double) {
        self.id = id
        self.name = name
        self.status = status
        self.working = working
        self.waiting = waiting
        self.background = background
        self.since = since
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        status = try c.decode(String.self, forKey: .status)
        working = try c.decode(Bool.self, forKey: .working)
        waiting = try c.decode(Bool.self, forKey: .waiting)
        // A agentd from before this field says nothing of it.
        background = try c.decodeIfPresent(Bool.self, forKey: .background) ?? false
        limited = try c.decodeIfPresent(Double.self, forKey: .limited)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        said = try c.decodeIfPresent(String.self, forKey: .said)
        engine = try c.decodeIfPresent(String.self, forKey: .engine)
        was = try c.decodeIfPresent([String].self, forKey: .was)
        since = try c.decode(Double.self, forKey: .since)
    }
}

/// Work a session runs in the background: a shell, a subagent, a Monitor, a workflow or a long MCP call.
public struct RemoteTask: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    /// Claude Code's `task_type`, such as `local_bash` or `local_agent`.
    public let kind: String
    public let description: String

    public init(id: String, kind: String, description: String) {
        self.id = id
        self.kind = kind
        self.description = description
    }

    /// The kind in a word a person reads.
    public var label: String {
        switch kind {
        case "local_bash": "Shell"
        case "local_agent": "Agent"
        case "local_workflow": "Workflow"
        case "monitor": "Monitor"
        case "mcp_task": "MCP"
        case "in_process_teammate": "Teammate"
        case "remote_agent": "Cloud"
        default: kind
        }
    }

    /// A task id as Claude Code makes them: short, letters, digits and dashes. Nothing else reaches Claude Code.
    public static func isID(_ text: String) -> Bool {
        (1...64).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }
}

/// Where a client puts a tab: its place in the list, from 0.
public struct RemotePlace: Codable, Equatable, Sendable {
    public let to: Int

    public init(to: Int) { self.to = to }
}

/// A slash command a client may offer: its name without the slash, and what it is for.
public struct RemoteCommand: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    public let about: String
    public var id: String { name }

    public init(name: String, about: String) {
        self.name = name
        self.about = about
    }
}

/// A model Claude Code offers on this Mac, as its /model picker lists it.
public struct RemoteModel: Codable, Hashable, Identifiable, Sendable {
    /// What /model takes, like `opus`.
    public let value: String
    public let name: String
    public let about: String
    /// The model it stands for now, like `claude-opus-5-5`.
    public let resolved: String
    /// The effort levels it takes, lowest first; nil when it takes none or the host does not say.
    public var efforts: [String]?
    public var id: String { value }

    public init(value: String, name: String, about: String, resolved: String, efforts: [String]? = nil) {
        self.value = value
        self.name = name
        self.about = about
        self.resolved = resolved
        self.efforts = efforts
    }
}

/// An MCP server of a session, as Claude Code's /mcp lists it.
public struct RemoteMCP: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    /// `connected`, `failed`, `needs-auth`, `pending` or `disabled`.
    public let status: String
    public let error: String?
    public let tools: Int
    public var id: String { name }

    public init(name: String, status: String, error: String? = nil, tools: Int = 0) {
        self.name = name
        self.status = status
        self.error = error
        self.tools = tools
    }
}

/// A plugin of a session, and whether it is on.
public struct RemotePlugin: Codable, Hashable, Identifiable, Sendable {
    /// As settings name it: `name@marketplace`.
    public let id: String
    public let on: Bool

    public init(id: String, on: Bool) {
        self.id = id
        self.on = on
    }
}

/// What a session runs with, read from its own Claude Code: the model, the effort, the MCP servers, the plugins.
public struct RemoteControls: Codable, Equatable, Sendable {
    /// The model in use, as Claude Code names it, like `claude-opus-5-5`.
    public var model: String?
    public var effort: String?
    public var models: [RemoteModel]
    public var servers: [RemoteMCP]
    /// True when Claude Code could not list its MCP servers: `servers` is then empty, not a list of none.
    public var serversFailed: Bool?
    public var plugins: [RemotePlugin]

    public init(model: String? = nil, effort: String? = nil, models: [RemoteModel] = [], servers: [RemoteMCP] = [],
                serversFailed: Bool? = nil, plugins: [RemotePlugin] = []) {
        self.model = model
        self.effort = effort
        self.models = models
        self.servers = servers
        self.serversFailed = serversFailed
        self.plugins = plugins
    }

    /// The order the MCP page lists servers in: the ones that want something from the person first (sign in, then
    /// reconnect), then the rest, each by name.
    public static func order(_ status: String) -> Int {
        ["needs-auth", "failed", "pending", "connected", "disabled"].firstIndex(of: status) ?? 9
    }
}

/// One change to what a session runs with. Exactly one of `model`, `effort`, `plugin` and `server` is set.
public struct RemoteChange: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case on, off, reconnect, login, callback }

    public var model: String?
    public var effort: String?
    /// With `on`.
    public var plugin: String?
    public var on: Bool?
    /// With `action`.
    public var server: String?
    public var action: Action?
    /// With `callback`: the address the sign-in page sent the browser to.
    public var url: String?

    public init(model: String? = nil, effort: String? = nil, plugin: String? = nil, on: Bool? = nil,
                server: String? = nil, action: Action? = nil, url: String? = nil) {
        self.model = model
        self.effort = effort
        self.plugin = plugin
        self.on = on
        self.server = server
        self.action = action
        self.url = url
    }

    public static let efforts = ["low", "medium", "high", "xhigh", "max"]

    /// The change a typed `/model <name>` asks for, or nil for any other words. Typed into the terminal, a switch on
    /// a long conversation waits on a confirmation the chat does not show, and lasts only until the next restart.
    public static func model(typed text: String) -> RemoteChange? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[0] == "/model" else { return nil }
        let change = RemoteChange(model: String(words[1]))
        return change.sound ? change : nil
    }

    /// Whether the change names one thing, in words short and plain enough to hand to Claude Code.
    public var sound: Bool {
        func plain(_ text: String, _ more: String) -> Bool {
            !text.isEmpty && text.utf8.count <= 128
                && text.unicodeScalars.allSatisfy { ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) || more.unicodeScalars.contains($0) }
        }
        switch (model, effort, plugin, server) {
        case (let model?, nil, nil, nil): return plain(model, "-._[]")
        case (nil, let effort?, nil, nil): return Self.efforts.contains(effort)
        case (nil, nil, let plugin?, nil): return on != nil && plain(plugin, "-._@")
        case (nil, nil, nil, let server?):
            guard let action, !server.isEmpty, server.utf8.count <= 128,
                  !server.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }) else { return false }
            guard action == .callback else { return url == nil }
            // Only what a sign-in page sends back: an address on the browser's own device.
            guard let url, url.utf8.count <= 4096, !url.contains("\\"), !url.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7F }),
                  let parts = URLComponents(string: url), parts.scheme == "http", parts.user == nil, parts.password == nil,
                  parts.host == "localhost" || parts.host == "127.0.0.1", let port = parts.port, (1024...65535).contains(port)
            else { return false }
            return true
        default: return false
        }
    }
}

/// What a change answers. A sign-in gives the page to open, and the port the page comes back to on the
/// browser's own device; nil when it comes back to no port.
public struct RemoteChanged: Codable, Equatable, Sendable {
    public var url: String?
    public var port: Int?

    public init(url: String? = nil, port: Int? = nil) {
        self.url = url
        self.port = port
    }
}

/// One usage limit of the account: how much of it is used, and when it starts over.
public struct RemoteLimit: Codable, Hashable, Identifiable, Sendable {
    /// The limit's span: `session` (the five hours) or `weekly`, or another Claude Code names.
    public let group: String
    /// For a limit on one model only, its name, like "Fable".
    public let model: String?
    public let percent: Double
    public let resets: Date?
    /// Claude Code's name for the limit, like `weekly_all`.
    public let kind: String?
    public var id: String { (kind ?? "") + group + (model ?? "") }

    public init(kind: String? = nil, group: String, model: String?, percent: Double, resets: Date?) {
        self.kind = kind
        self.group = group
        self.model = model
        self.percent = percent
        self.resets = resets
    }
}

/// The models and the usage limits, read from Claude Code on the Mac.
public struct RemoteAccount: Codable, Equatable, Sendable {
    public let models: [RemoteModel]
    public let limits: [RemoteLimit]

    public init(models: [RemoteModel], limits: [RemoteLimit]) {
        self.models = models
        self.limits = limits
    }
}

/// One row of a session's conversation.
public struct RemoteMessage: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user, assistant
        /// A tool Claude used: its name and what it was for, one line.
        case tool
        /// A mark in the conversation, not words: where Claude Code compacted it.
        case note
    }

    public let id: String
    public let role: Role
    public let text: String
    /// True when the row is a picture, fetched by this row's id.
    public var image: Bool?
    /// When it was written, in milliseconds since 1970: the conversation shows a line with the time where a pause
    /// came before it. Nil from a host that does not send it.
    public var at: Double?
    /// For the person's message, the emoji the agent reacted to it with (`Reaction`). Nil from a host that does not send it.
    public var reaction: String?

    public init(id: String, role: Role, text: String, image: Bool? = nil, at: Double? = nil) {
        self.id = id
        self.role = role
        self.text = text
        self.image = image
        self.at = at
    }
}

public struct RemoteHistory: Codable, Equatable, Sendable {
    public let messages: [RemoteMessage]
    /// The model that answered last, as Claude Code names it.
    public var model: String?
    /// The tokens the conversation held when it last answered.
    public var context: Int?
    /// The session as it is right now: working, waiting or idle.
    public var session: RemoteSession?
    /// Where in the transcript the first of these messages starts: the earlier ones are asked for with
    /// `?before=` this. Zero when these reach back to the beginning.
    public var start: Int?
    /// True on a host that answers `controls`: the model, the effort, the MCP servers and the plugins are picked
    /// there, not typed as commands.
    public var controls: Bool?
    /// The work the session runs in the background now; nil from a host that does not say.
    public var tasks: [RemoteTask]?

    public init(messages: [RemoteMessage], model: String? = nil, context: Int? = nil, session: RemoteSession? = nil,
                start: Int? = nil) {
        self.messages = messages
        self.model = model
        self.context = context
        self.session = session
        self.start = start
    }
}

/// What a client posts to send a message.
public struct RemoteSend: Codable, Equatable, Sendable {
    public let text: String
    /// The names the Mac gave the files uploaded for this message.
    public var files: [String]?
    /// A client's id for the message, a UUID: the conversation's row for it carries the same one, and a send
    /// that arrives again with it is taken once.
    public var id: String?

    public init(text: String, files: [String]? = nil, id: String? = nil) {
        self.text = text
        self.files = files
        self.id = id
    }
}

/// The name the Mac gave an uploaded file.
public struct RemoteFile: Codable, Equatable, Sendable {
    public let name: String

    public init(name: String) {
        self.name = name
    }
}

/// What a session's terminal shows right now, as text.
public struct RemotePane: Codable, Equatable, Sendable {
    public let text: String
    /// True while the session waits on a dialog.
    public let waiting: Bool
    /// A short mark of the text: a key pressed into a dialog names the
    /// mark it was pressed at, so it never answers a dialog nobody saw.
    public let mark: String
    /// The questions of the dialog, for a client that draws them as a form of its own (a client). Nil for a
    /// dialog that is no question, such as a tool's permission.
    public var form: RemoteForm?

    public init(text: String, waiting: Bool) {
        self.text = text
        self.waiting = waiting
        mark = Self.mark(of: text)
    }

    /// What tmux captured with its colors: the text is shown without
    /// them, the mark is taken with them, so a highlight that moved to
    /// another choice is another screen.
    public init(captured: String, waiting: Bool) {
        text = Self.tidy(screen: captured.replacingOccurrences(of: "\u{1B}\\[[0-9;:?]*[A-Za-z]", with: "", options: .regularExpression))
        self.waiting = waiting
        mark = Self.mark(of: captured)
    }

    /// What a pane shows, without the blank space a wide terminal pads it with.
    public static func tidy(screen: String) -> String {
        var lines = screen.components(separatedBy: "\n").map { line -> String in
            var line = Substring(line)
            while line.last?.isWhitespace == true { line.removeLast() }
            return String(line)
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        return lines.suffix(120).joined(separator: "\n")
    }

    /// FNV-1a over the text, in hex: enough to tell two screens apart.
    public static func mark(of text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}

/// A list Claude Code shows with an arrow and no numbers, such as /resume's sessions: the arrow keys move
/// through it and Return picks. Read from the pane's text.
public struct RemotePicker: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public let label: String
        /// The line under it, such as "2 hours ago · HEAD · 322.7KB".
        public let detail: String
    }

    public let items: [Item]
    /// The item the arrow is on.
    public let selected: Int
    /// What the list says in place of items when it has none, such as "No sessions in this project yet".
    public let empty: String?

    /// Nil unless the bottom of the pane is a list with Claude Code's arrow on one line and its key hints under it.
    public init?(screen: String) {
        let lines = screen.components(separatedBy: "\n").suffix(60).map { line -> String in
            var line = Substring(line)
            while line.last?.isWhitespace == true { line.removeLast() }
            return String(line)
        }
        func indent(_ line: String) -> Int { line.prefix { $0 == " " }.count }
        func hint(_ line: String) -> Bool { line.contains("Esc to") || line.contains("Enter to") }
        guard let arrow = lines.lastIndex(where: { line in
            let rest = line.drop { $0 == " " }
            return rest.hasPrefix("❯ ") && rest.count > 2
        }) else {
            // A list with nothing in it: the line above the hints says so, and Escape closes it.
            // The hints may wrap onto a second line in a narrow terminal.
            let shown = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard let hints = shown.indices.suffix(3).last(where: { hint(shown[$0]) }),
                  let said = shown[..<hints].suffix(3).last(where: { $0.hasPrefix("No ") })
            else { return nil }
            items = []
            selected = 0
            empty = said
            return
        }
        let column = indent(lines[arrow]) + 2
        func inList(_ index: Int) -> Bool {
            let line = lines[index]
            if index == arrow { return true }
            return !line.isEmpty && indent(line) == column
        }
        var first = arrow
        while first > 0, inList(first - 1) { first -= 1 }
        var last = arrow
        while last + 1 < lines.count, inList(last + 1) { last += 1 }
        // The hints under the list say how to pick: without them this is no list Claude Code asks about.
        let below = lines[(last + 1)...].prefix(3)
        guard below.contains(where: hint) else { return nil }
        func text(_ index: Int) -> String {
            var rest = Substring(lines[index].drop { $0 == " " })
            if rest.hasPrefix("❯ ") { rest = rest.dropFirst(2) }
            return rest.trimmingCharacters(in: .whitespaces)
        }
        func meta(_ index: Int) -> Bool {
            let t = text(index)
            return t.contains(" ago") || t.contains(" · ")
        }
        var items: [Item] = []
        var selected: Int?
        let block = Array(first...last)
        let described = block.contains(where: meta)
        var i = 0
        while i < block.count {
            let index = block[i]
            let next = i + 1 < block.count ? block[i + 1] : nil
            if described {
                // A described list: an item is a line with its description under it; a lone line is a heading.
                if !meta(index), let next, meta(next) {
                    if index == arrow { selected = items.count }
                    items.append(Item(label: text(index), detail: text(next)))
                    i += 2
                    continue
                }
            } else {
                if index == arrow { selected = items.count }
                items.append(Item(label: text(index), detail: ""))
            }
            i += 1
        }
        guard let selected, !items.isEmpty else { return nil }
        self.items = items
        self.selected = selected
        empty = nil
    }

    /// The keys that move the arrow from where it is to `index`, then pick.
    public func keys(to index: Int) -> [RemoteKey] {
        let step: RemoteKey = index > selected ? .down : .up
        return Array(repeating: step, count: abs(index - selected)) + [.enter]
    }
}

/// A dialog Claude Code shows at the bottom of its pane: what it says, and
/// the numbered choices under it, which the digit keys pick.
public struct RemoteDialog: Equatable, Sendable {
    public struct Choice: Equatable, Identifiable, Sendable {
        public let key: RemoteKey
        public let label: String
        /// The lines under the label: its description, or the rest of a long label.
        public let detail: String
        /// In a list of boxes to tick, whether this one is ticked; nil in a list that answers with one tap.
        public let ticked: Bool?
        public var id: String { key.rawValue }
    }

    /// What the dialog says above its choices: the command, the plan, the question.
    public let text: String
    /// The choices one tap answers. Empty when the dialog needs the terminal.
    public let choices: [Choice]
    /// A dialog whose start has scrolled off the pane is answered in the terminal.
    public let needsTerminal: Bool
    /// A question with boxes to tick (multiSelect): a tap ticks or unticks its box, and Right moves on to the
    /// next question or to the page that submits the answers.
    public var ticks: Bool { choices.contains { $0.ticked != nil } }
    /// A question Claude asks (AskUserQuestion), worded for a person, not a command to read in a fixed-width font.
    public let question: Bool

    /// The hint lines Claude Code puts under a dialog.
    static let hints = ["Esc to", "Enter to", "Tab to", "ctrl+"]

    /// Choices that open a field to type in rather than answer.
    static let typed = ["Type something", "Tell Claude", "Chat about this"]

    /// Read from the pane's text. Nil unless the bottom of the pane is a list
    /// with Claude Code's selection arrow on one of its numbered lines.
    public init?(screen: String) {
        let digits: [RemoteKey] = [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine]
        let lines = screen.components(separatedBy: "\n").suffix(80).map { line -> String in
            // A box's side borders are not part of the text.
            var line = Substring(line)
            while line.last?.isWhitespace == true { line.removeLast() }
            if line.hasSuffix("│") { line.removeLast() }
            if let first = line.firstIndex(where: { !$0.isWhitespace }), line[first] == "│" {
                line.replaceSubrange(first...first, with: " ")
            }
            return String(line)
        }
        func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespaces) }
        // A rule may carry the session's name near its end, as "──── App ─" under a named session's input.
        func rule(_ line: String) -> Bool {
            let t = trimmed(line)
            return t.count >= 10 && t.hasPrefix("──────────") && t.hasSuffix("─") && t.filter { $0 != "─" }.count <= 40
        }
        func dashed(_ line: String) -> Bool { let t = trimmed(line); return !t.isEmpty && t.allSatisfy { $0 == "╌" } }
        /// A numbered line: whether the arrow is on it, its number, the column of the number, its label.
        func choice(_ line: String) -> (arrow: Bool, number: Int, column: Int, label: String)? {
            let indent = line.prefix { $0 == " " }.count
            var rest = Substring(line.dropFirst(indent))
            let arrow = rest.first == "❯"
            if arrow { rest = rest.dropFirst().drop { $0 == " " } }
            guard let digit = rest.first?.wholeNumberValue, (1...9).contains(digit), rest.dropFirst().hasPrefix(". ") else { return nil }
            let label = trimmed(String(rest.dropFirst(3)))
            return label.isEmpty ? nil : (arrow, digit, line.count - rest.count, label)
        }

        // The arrow marks the list Claude Code is asking about; a list in an answer has none.
        // Of several arrows, the one furthest left: an arrow inside a choice's description sits deeper.
        let arrows = lines.indices.compactMap { index in choice(lines[index]).flatMap { $0.arrow ? (index, $0.column) : nil } }
        guard let leftmost = arrows.map(\.1).min(), let cursor = arrows.last(where: { $0.1 == leftmost })?.0,
              let marked = choice(lines[cursor]) else { return nil }
        let column = marked.column
        func sameList(_ index: Int) -> (number: Int, label: String)? {
            guard let found = choice(lines[index]), found.column == column else { return nil }
            return (found.number, found.label)
        }
        // Up to its first choice, which is 1.
        guard let first = lines.indices[...cursor].last(where: { sameList($0)?.number == 1 }) else { return nil }

        // Down from there: each choice in order, with the lines under it until the next.
        var parsed: [(number: Int, label: String, detail: [String])] = []
        var after = 0
        var hinted = false
        for index in first..<lines.count {
            let line = lines[index]
            if let found = sameList(index) {
                guard found.number == parsed.count + 1, after == 0 else { return nil }
                parsed.append((found.number, found.label, []))
            } else if rule(line) || trimmed(line).isEmpty {
                continue
            } else if line.prefix(while: { $0 == " " }).count > column, after == 0, !parsed.isEmpty {
                parsed[parsed.count - 1].detail.append(trimmed(line))
            } else {
                // Past the list: only Claude Code's own hint lines may follow, as "Esc to cancel".
                after += 1
                guard after <= 2, Self.hints.contains(where: line.contains) else { return nil }
                hinted = true
            }
        }
        // Claude Code puts its hints under a dialog, but not under the last page of its
        // questions (Submit answers or Cancel), which ends the pane instead.
        guard parsed.count >= 2, hinted || after == 0 else { return nil }

        // What it says: from the rule that opens the dialog, and past a dashed block above it, as a plan's.
        // When that rule has scrolled off the pane, part of what a tap would approve is unseen.
        // A rule inside a dashed block (a command's own text) opens nothing.
        func opens(_ index: Int) -> Bool {
            rule(lines[index]) && lines[(index + 1)..<first].filter(dashed).count % 2 == 0
        }
        var opening = lines.indices[..<first].last(where: opens)
        if let found = opening, let above = lines[..<found].lastIndex(where: { !trimmed($0).isEmpty }), dashed(lines[above]) {
            opening = lines.indices[..<above].last(where: { rule(lines[$0]) })
        }
        let whole = opening != nil
        let top = opening ?? -1
        var body: [String] = []
        for line in lines[min(top + 1, first)..<first] where !dashed(line) {
            let text = trimmed(line)
            if text.isEmpty && (body.last?.isEmpty ?? true) { continue }
            body.append(text)
        }
        // A question opens with Claude Code's row of its questions' headers ("☐ Topic", "← ☐ A  ☐ B  ✔ Submit →"),
        // which the terminal colors to show where it is: without the colors it says nothing.
        let tabs = body.first.map { line in line.hasPrefix("←") || line.hasPrefix("☐") || line.hasPrefix("☒") || line.hasPrefix("✔") } ?? false
        if tabs { body.removeFirst() }
        while body.first?.isEmpty == true { body.removeFirst() }
        while body.last?.isEmpty == true { body.removeLast() }
        question = tabs
        text = body.joined(separator: "\n")

        // A box to tick: "[ ] Apple", ticked as "[✔] Apple".
        func box(_ label: String) -> (ticked: Bool, label: String)? {
            for (mark, ticked) in [("[ ] ", false), ("[✔] ", true), ("[x] ", true), ("[X] ", true)] where label.hasPrefix(mark) {
                return (ticked, String(label.dropFirst(mark.count)))
            }
            return nil
        }
        // Boxes only when every choice has one: a single choice that merely starts with "[x]" is its own text.
        let own = parsed.filter { choice in !Self.typed.contains(where: { box(choice.label)?.label.hasPrefix($0) ?? choice.label.hasPrefix($0) }) }
        let boxed = !own.isEmpty && own.allSatisfy { box($0.label) != nil }
        // A client ticks boxes only in Claude Code's own questions, whose Right goes to the page that submits.
        // Boxes anywhere else are answered in the terminal.
        let multi = boxed && tabs
        needsTerminal = !whole || (boxed && !tabs)
        choices = needsTerminal ? [] : parsed
            .compactMap { choice -> Choice? in
                let boxed = multi ? box(choice.label) : nil
                let label = boxed?.label ?? choice.label
                guard !Self.typed.contains(where: label.hasPrefix) else { return nil }
                // Under the last box, Claude Code's own Submit row, not a description.
                let detail = (multi && choice.number == parsed.last?.number ? choice.detail.filter { $0 != "Submit" } : choice.detail)
                    .joined(separator: " ")
                return Choice(key: digits[choice.number - 1], label: label, detail: detail, ticked: boxed?.ticked)
            }
    }
}

/// A key a client may press in a session's terminal: enough to answer a
/// dialog or walk a menu. A client names one of these; the Mac alone
/// knows what tmux calls it.
public enum RemoteKey: String, Codable, CaseIterable, Sendable {
    case enter, escape, up, down, left, right, tab, backtab, space
    case one, two, three, four, five, six, seven, eight, nine
    case yes, no

    /// Whether the key can agree to what is on the screen. Such a key is
    /// pressed only at the screen the person saw; Escape and the arrows
    /// agree to nothing and need no such proof.
    public var confirms: Bool {
        switch self {
        case .escape, .up, .down, .left, .right, .backtab: false
        default: true
        }
    }

    /// Whether the key picks a numbered choice: only a dialog has those to pick.
    public var picks: Bool {
        switch self {
        case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine: true
        default: false
        }
    }

    /// The key as `tmux send-keys` names it.
    public var tmux: String {
        switch self {
        case .enter: "Enter"
        case .escape: "Escape"
        case .up: "Up"
        case .down: "Down"
        case .left: "Left"
        case .right: "Right"
        case .tab: "Tab"
        case .backtab: "BTab"
        case .space: "Space"
        case .one: "1"
        case .two: "2"
        case .three: "3"
        case .four: "4"
        case .five: "5"
        case .six: "6"
        case .seven: "7"
        case .eight: "8"
        case .nine: "9"
        case .yes: "y"
        case .no: "n"
        }
    }
}

/// Questions the agent asks the person, as Claude Code's AskUserQuestion holds them.
public struct RemoteForm: Codable, Equatable, Sendable {
    public struct Option: Codable, Equatable, Sendable {
        public let label: String
        public let description: String?
        /// The label as the person reads it, without the "(Recommended)" Claude adds for itself.
        public var title: String { RemoteForm.shown(label) }

        public init(label: String, description: String? = nil) {
            self.label = label
            self.description = description
        }
    }

    public struct Question: Codable, Equatable, Sendable {
        public let question: String
        public let header: String?
        public let options: [Option]
        /// More than one option may be picked.
        public let multiSelect: Bool

        public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
            self.question = question
            self.header = header
            self.options = options
            self.multiSelect = multiSelect
        }
    }

    public let questions: [Question]
    /// A form for secrets instead: what they are for, and a label for each value asked. The names they are kept
    /// under stay on the host; a client sends the values in this order.
    public var title: String?
    public var fields: [String]?

    public init(questions: [Question]) {
        self.questions = questions
    }

    /// A form for secrets: their values go to the host's store, never into the conversation.
    public init(secret title: String, fields: [String]) {
        questions = []
        self.title = title
        self.fields = fields
    }

    /// The options picked, as Claude Code joins them for a question that takes several.
    public static func joined(_ labels: [String]) -> String {
        labels.joined(separator: ", ")
    }

    /// AskUserQuestion's questions, as its input holds them. Nil when there are none.
    public init?(asking questions: [[String: Any]]) {
        guard !questions.isEmpty else { return nil }
        self.init(questions: questions.map { question in
            Question(question: question["question"] as? String ?? "",
                     header: question["header"] as? String,
                     options: (question["options"] as? [[String: Any]] ?? []).map {
                         Option(label: $0["label"] as? String ?? "", description: $0["description"] as? String)
                     },
                     multiSelect: question["multiSelect"] as? Bool ?? false)
        })
    }

    /// One question's answer: the options picked, in their order, then words of the person's own.
    public static func answer(_ question: Question, picked: Set<String>, own: String) -> String {
        let typed = own.trimmingCharacters(in: .whitespacesAndNewlines)
        return joined(question.options.map(\.label).filter(picked.contains) + (typed.isEmpty ? [] : [typed]))
    }

    /// Words as the person reads them: an option's "(Recommended)", which Claude Code's form adds for the model,
    /// taken out wherever it is.
    public static func shown(_ words: String) -> String {
        words.replacing(/\s*\(Recommended\)/.ignoresCase(), with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The answers as AskUserQuestion takes them back in its input: each question's words, by its text.
    public func answered(_ answers: [String]) -> [String: String] {
        var by: [String: String] = [:]
        for (question, words) in zip(questions, answers) {
            by[question.question] = words.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return by
    }
}

/// What a client posts to answer a form: one answer per question, in order, at the screen it saw.
public struct RemoteAnswer: Codable, Equatable, Sendable {
    public let seen: String
    public let answers: [String]
    /// The longest answer a person may type.
    public static let longest = 4000

    public init(seen: String, answers: [String]) {
        self.seen = seen
        self.answers = answers
    }

    /// The longest secret: a key in a PEM file fits.
    public static let longestSecret = 16 * 1024

    /// Whether these answers fit the form: one per question or field, none empty or too long.
    public func fits(_ form: RemoteForm) -> Bool {
        if let fields = form.fields {
            return answers.count == fields.count && answers.allSatisfy {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= Self.longestSecret
            }
        }
        return answers.count == form.questions.count && answers.allSatisfy {
            let words = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !words.isEmpty && words.count <= Self.longest
        }
    }
}

/// What a client posts to press a key.
public struct RemotePress: Codable, Equatable, Sendable {
    public let key: RemoteKey
    /// The mark of the screen the person saw when they pressed.
    public var seen: String?
    /// Sent from the Lock Screen, which may show a dialog that is already gone: the key goes only to a
    /// session that still waits on it. Without this, Escape would stop a session that went back to work.
    public var dialog: Bool?

    public init(key: RemoteKey, seen: String? = nil, dialog: Bool? = nil) {
        self.key = key
        self.seen = seen
        self.dialog = dialog
    }

    /// Whether the session's state lets this key in at all: one that answers a dialog needs a dialog.
    public func fits(waiting: Bool) -> Bool {
        if dialog == true && (!waiting || seen == nil) { return false }
        return !key.picks || waiting
    }
}

/// What a client may send: the files it may upload and the words it may type.
public enum RemoteGate {
    /// The kinds of file a client may upload, and the ending each gets.
    public static let uploads = [
        "image/jpeg": "jpg", "image/png": "png", "application/pdf": "pdf", "text/plain": "txt",
        "text/csv": "csv", "text/markdown": "md", "text/html": "html", "application/json": "json",
        "application/zip": "zip",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
        "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
    ]

    /// The type a client uploads a file with, from its name's ending: nil for an ending the host does not take
    /// (a picture is made a JPEG first, so it is not asked here). Text of an ending not listed goes as plain text.
    public static func uploadType(ending: String) -> String? {
        let ending = ending.lowercased()
        if let type = uploads.first(where: { $0.value == ending && !$0.key.hasPrefix("image/") })?.key { return type }
        return textEndings.contains(ending) ? "text/plain" : nil
    }

    /// Endings of files that are words, sent as plain text.
    public static let textEndings: Set<String> = ["txt", "text", "log", "swift", "py", "js", "ts", "tsx", "jsx", "go", "rs", "c",
        "h", "cpp", "java", "kt", "rb", "sh", "yaml", "yml", "toml", "xml", "ini", "conf", "sql", "tex", "bib", "srt", "vtt"]

    /// The most files one message may carry.
    public static let mostFiles = 6

    /// The ending for an upload, when its bytes are what its type says.
    public static func upload(type: String?, body: Data) -> String? {
        guard let type = type?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
              let ending = uploads[type], !body.isEmpty else { return nil }
        let opens: (String) -> Bool = { body.starts(with: Data($0.utf8)) }
        switch ending {
        case "jpg": return body.starts(with: [0xFF, 0xD8, 0xFF]) ? ending : nil
        case "png": return body.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) ? ending : nil
        case "pdf": return opens("%PDF-") ? ending : nil
        // An Office file is a ZIP archive.
        case "zip", "docx", "xlsx", "pptx": return body.starts(with: [0x50, 0x4B, 0x03, 0x04]) ? ending : nil
        default: return String(data: body, encoding: .utf8) != nil && !body.contains(0) ? ending : nil
        }
    }

    /// Whether `name` is one the Mac gave an upload: a UUID and a known ending, nothing else.
    public static func isUpload(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && uploads.values.contains(String(parts[1]))
    }

    /// The most a message may hold, in UTF-8 bytes.
    public static let longest = 12_000

    /// The message as it may be typed into a terminal, or nil when it may
    /// not: empty, too long, or holding a control character. Escape and its
    /// kin could end the paste early and press keys of their own.
    public static func message(_ text: String) -> String? {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= longest else { return nil }
        let unsafe = text.unicodeScalars.contains { scalar in
            scalar != "\n" && scalar != "\t" && (scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value))
        }
        return unsafe ? nil : text
    }

}

/// How much of a message reached the session's input when it stopped before Return:
/// the first `files` attachments, and the words when `words` is true.
public struct RemotePartial: Codable, Equatable, Sendable {
    public var partial = true
    public var files: Int
    public var words: Bool

    public init(files: Int, words: Bool) {
        self.files = files
        self.words = words
    }
}
