import Foundation

/// A JSON value, kept whole so a tool's input can go back to Claude Code unchanged.
public enum JSON: Codable, Sendable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSON].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    public subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var number: Double? { if case .number(let n) = self { return n }; return nil }
    public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    /// As `JSONSerialization` reads it, for code written against `[String: Any]`.
    public var any: Any {
        switch self {
        case .null: NSNull()
        case .bool(let v): v
        case .number(let v): v
        case .string(let v): v
        case .array(let v): v.map(\.any)
        case .object(let v): v.mapValues(\.any)
        }
    }

    public var line: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? "null"
    }
}

/// One node of a mod's panel, as Claude Code's `ui_render` returns it: Ink's Box and Text.
public indirect enum InkNode: Sendable, Equatable {
    case text(String)
    case element(type: String, props: [String: JSON], children: [InkNode])

    public init?(_ json: JSON) {
        switch json {
        case .string(let s): self = .text(s)
        case .number(let n): self = .text(n == n.rounded() ? String(Int(n)) : String(n))
        case .object(let o):
            guard let type = o["type"]?.string else { return nil }
            let props: [String: JSON]
            if case .object(let p)? = o["props"] { props = p } else { props = [:] }
            self = .element(type: type, props: props, children: (o["children"]?.array ?? []).compactMap(InkNode.init))
        default: return nil
        }
    }

    /// All the text under this node, as a terminal would print it on one line.
    public var plain: String {
        switch self {
        case .text(let s): s
        case .element(_, _, let children): children.map(\.plain).joined()
        }
    }
}

/// What a line of Claude Code's `stream-json` output means to a client.
public enum StreamEvent: Sendable, Equatable {
    case ready(session: String, model: String)
    case text(String)
    /// A summary of Claude's thinking, present when the session runs with `--thinking-display summarized`.
    case thinking(String)
    /// `summary` is what shows: the tool's own description, else a path or a pattern, never a raw command; `input`
    /// is the whole of what it was given, behind the step's disclosure.
    case tool(id: String, name: String, summary: String, input: String = "")
    case toolResult(id: String, text: String, failed: Bool)
    /// Claude Code asks whether a tool may run. `input` goes back as it came when allowed.
    case ask(request: String, tool: String, summary: String, input: JSON)
    /// A mod's panel changed: ask for it again.
    case invalidate
    case panel(request: String, tree: InkNode)
    case done(failed: Bool)
    /// What the person will likely type next, sent after a turn when the session runs with `--prompt-suggestions`.
    case suggestion(String)
    /// A piece of a reply or of thinking as it is written, when the session runs with `--include-partial-messages`.
    /// The whole block follows as `text` or `thinking`.
    case textDelta(String)
    /// The slash commands the session takes: skills, plugins' commands and the built-in ones that work without a terminal.
    case commands([String])
    case thinkingDelta(String)
    /// The work running in the background now, whole: shells, monitors and subagents.
    case tasks([BackgroundTask])
    /// The person's message as Claude Code recorded it, with its id, its words and its pictures.
    case echo(uuid: String, text: String, pictures: [Data])
    /// A host that keeps the session lets this client follow it: the session's id, whether its Claude Code runs
    /// now, and whether a turn is under way.
    case attached(session: String, running: Bool, working: Bool)
    /// The host let this client go: the session `ended`, is `missing`, or the host is `offline`.
    case detached(reason: String)
    /// A message of the person's did not go, by the id it was sent with; `typed` when it was typed into Claude Code and
    /// never seen taken.
    case unsent(uuid: String, typed: Bool)
    /// A question no longer waits for this client: it was answered elsewhere, or the turn went on without it.
    case cancel(request: String)
    /// The answer to a control request this client sent: its body, or why it failed.
    case reply(request: String, body: JSON, error: String?)
    /// Claude Code compacted the conversation: a mark where it did, with the id of its summary.
    case compacted(uuid: String)

    /// The events in one output line. An unknown or partial line gives none.
    public static func parse(_ line: String) -> [StreamEvent] {
        guard let json = try? JSONDecoder().decode(JSON.self, from: Data(line.utf8)) else { return [] }
        switch json["type"]?.string {
        case "system":
            switch json["subtype"]?.string {
            case "init":
                var events: [StreamEvent] = [.ready(session: json["session_id"]?.string ?? "", model: json["model"]?.string ?? "")]
                if let names = json["slash_commands"]?.array?.compactMap(\.string) {
                    // Commands that only work in the terminal are left out.
                    let terminal = Set(json["terminal_slash_commands"]?.array?.compactMap(\.string) ?? [])
                    events.append(.commands(names.filter { !terminal.contains($0) }))
                }
                return events
            case "ui_invalidate": return [.invalidate]
            case "agent_unsent", "agent_unconfirmed": return json["uuid"]?.string.map { [.unsent(uuid: $0, typed: json["subtype"]?.string == "agent_unconfirmed")] } ?? []
            case "compact_boundary": return [.compacted(uuid: json["uuid"]?.string ?? "")]
            case "background_tasks_changed":
                return [.tasks((json["tasks"]?.array ?? []).compactMap {
                    guard let id = $0["task_id"]?.string else { return nil }
                    return BackgroundTask(id: id, kind: $0["task_type"]?.string ?? "",
                                          description: $0["description"]?.string ?? "")
                })]
            default: return []
            }
        case "assistant":
            // A subagent's own words and tools carry the Agent call they belong to: the main conversation leaves them out.
            if json["parent_tool_use_id"]?.string != nil { return [] }
            return (json["message"]?["content"]?.array ?? []).compactMap { block in
                switch block["type"]?.string {
                case "text": return block["text"]?.string.map(StreamEvent.text)
                case "thinking":
                    guard let text = block["thinking"]?.string, !text.isEmpty else { return nil }
                    return .thinking(text)
                case "tool_use":
                    let input = block["input"] ?? .null
                    return .tool(id: block["id"]?.string ?? "", name: block["name"]?.string ?? "",
                                 summary: brief(of: input), input: summary(of: input))
                default: return nil
                }
            }
        case "user":
            if json["parent_tool_use_id"]?.string != nil { return [] }
            // The person's own message, sent back with the id Claude Code gave it (--replay-user-messages).
            if json["isReplay"]?.bool == true, let uuid = json["uuid"]?.string {
                // A message with pictures comes back as blocks: its words are the text blocks.
                let content = json["message"]?["content"]
                let text = content?.string ?? (content?.array ?? []).compactMap {
                    $0["type"]?.string == "text" ? $0["text"]?.string : nil
                }.joined(separator: "\n")
                let pictures = (content?.array ?? []).compactMap {
                    $0["type"]?.string == "image" ? $0["source"]?["data"]?.string.flatMap { Data(base64Encoded: $0) } : nil
                }
                // The harness's own turns (a background task's notice, a reminder) replay too: they are not the person's.
                if Transcript.isHarness(text) { return [] }
                return [.echo(uuid: uuid, text: text, pictures: pictures)]
            }
            return (json["message"]?["content"]?.array ?? []).compactMap { block in
                guard block["type"]?.string == "tool_result" else { return nil }
                let content = block["content"]
                let text = content?.string ?? (content?.array ?? []).compactMap { $0["text"]?.string }.joined(separator: "\n")
                return .toolResult(id: block["tool_use_id"]?.string ?? "", text: text,
                                   failed: block["is_error"]?.bool ?? false)
            }
        case "agent_attached":
            return [.attached(session: json["session_id"]?.string ?? "", running: json["running"]?.bool ?? false,
                              working: json["working"]?.bool ?? false)]
        case "agent_detached":
            return [.detached(reason: json["reason"]?.string ?? "")]
        case "control_cancel_request":
            return json["request_id"]?.string.map { [.cancel(request: $0)] } ?? []
        case "control_request":
            guard let request = json["request"], request["subtype"]?.string == "can_use_tool",
                  let id = json["request_id"]?.string else { return [] }
            let input = request["input"] ?? .object([:])
            return [.ask(request: id, tool: request["tool_name"]?.string ?? "",
                         summary: request["description"]?.string ?? summary(of: input), input: input)]
        case "control_response":
            guard let response = json["response"], let id = response["request_id"]?.string else { return [] }
            guard response["subtype"]?.string == "success" else {
                return [.reply(request: id, body: .null, error: response["error"]?.string ?? "failed")]
            }
            if let tree = response["response"]?["tree"].flatMap(InkNode.init) { return [.panel(request: id, tree: tree)] }
            return [.reply(request: id, body: response["response"] ?? .null, error: nil)]
        case "stream_event":
            guard let event = json["event"], event["type"]?.string == "content_block_delta",
                  let delta = event["delta"] else { return [] }
            switch delta["type"]?.string {
            case "text_delta": return delta["text"]?.string.map { [.textDelta($0)] } ?? []
            case "thinking_delta": return delta["thinking"]?.string.map { [.thinkingDelta($0)] } ?? []
            default: return []
            }
        case "result":
            return [.done(failed: json["is_error"]?.bool ?? false)]
        case "prompt_suggestion":
            return json["suggestion"]?.string.map { [.suggestion($0)] } ?? []
        default:
            return []
        }
    }

    /// The one input field that says what a tool does: a command, a path, a pattern.
    /// What a tool row says: its description, else what it read, searched or fetched. A command shows only behind
    /// the disclosure.
    static func brief(of input: JSON) -> String {
        for key in ["description", "file_path", "pattern", "url", "query", "skill"] {
            if let s = input[key]?.string, !s.isEmpty { return s }
        }
        return ""
    }

    static func summary(of input: JSON) -> String {
        for key in ["command", "file_path", "pattern", "url", "query", "description", "prompt"] {
            if let s = input[key]?.string { return s }
        }
        return ""
    }
}

/// The lines a client writes to Claude Code's `stream-json` input.
public enum StreamInput {
    /// `uuid` names the message: the host's echo of it (`isReplay`) carries the same one.
    public static func message(_ text: String, uuid: String? = nil) -> String {
        var object: [String: JSON] = ["type": .string("user"),
                                      "message": .object(["role": .string("user"), "content": .string(text)])]
        if let uuid { object["uuid"] = .string(uuid) }
        return JSON.object(object).line
    }

    /// A message with pictures: each picture as an image block, its media type and its bytes in base64, then the words.
    public static func message(_ text: String, images: [(mediaType: String, data: Data)], uuid: String? = nil) -> String {
        guard !images.isEmpty else { return message(text, uuid: uuid) }
        var blocks: [JSON] = images.map {
            .object(["type": .string("image"),
                     "source": .object(["type": .string("base64"), "media_type": .string($0.mediaType),
                                        "data": .string($0.data.base64EncodedString())])])
        }
        if !text.isEmpty { blocks.append(.object(["type": .string("text"), "text": .string(text)])) }
        var object: [String: JSON] = ["type": .string("user"),
                                      "message": .object(["role": .string("user"), "content": .array(blocks)])]
        if let uuid { object["uuid"] = .string(uuid) }
        return JSON.object(object).line
    }

    public static func initialize(id: String) -> String {
        request(id, ["subtype": .string("initialize")])
    }

    /// Attaches this client as a surface, so mods draw for it.
    public static func attach(id: String, client: String, columns: Int, rows: Int) -> String {
        request(id, ["subtype": .string("ui_attach"), "surface": .string("desktop"), "client_id": .string(client),
                     "viewport": viewport(columns, rows)])
    }

    /// Asks for what the mods draw at `component`, such as the band above the prompt.
    public static func render(id: String, client: String, component: String, columns: Int, rows: Int) -> String {
        request(id, ["subtype": .string("ui_render"), "surface": .string("desktop"), "client_id": .string(client),
                     "component": .string(component), "instance_id": .string("main"), "props": .object([:]),
                     "viewport": viewport(columns, rows)])
    }

    /// Answers a `can_use_tool` request.
    public static func answer(request: String, allow: Bool, input: JSON) -> String {
        let decision: [String: JSON] = allow
            ? ["behavior": .string("allow"), "updatedInput": input]
            : ["behavior": .string("deny"), "message": .string("The person declined.")]
        return JSON.object(["type": .string("control_response"),
                            "response": .object(["subtype": .string("success"), "request_id": .string(request),
                                                 "response": .object(decision)])]).line
    }

    /// Any control request: its subtype and fields.
    public static func control(id: String, _ subtype: String, _ fields: [String: JSON] = [:]) -> String {
        var body = fields
        body["subtype"] = .string(subtype)
        return request(id, body)
    }

    private static func request(_ id: String, _ body: [String: JSON]) -> String {
        JSON.object(["type": .string("control_request"), "request_id": .string(id), "request": .object(body)]).line
    }

    private static func viewport(_ columns: Int, _ rows: Int) -> JSON {
        .object(["columns": .number(Double(columns)), "rows": .number(Double(rows))])
    }
}

/// A shell, a monitor or a subagent that runs beside the conversation.
public struct BackgroundTask: Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: String
    public let description: String
}
