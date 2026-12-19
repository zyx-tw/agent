import Foundation

/// The chat page's view of the main conversation, read from the daemon. It shapes what the page draws; the daemon
/// stays the only one that talks to Claude Code.
public struct Chat: Sendable {
    /// A dialog the conversation waits on, as the page draws it. Read from the terminal's text by the daemon's own
    /// parser, which `main` passes in.
    public struct Dialog: Sendable, Equatable {
        public struct Choice: Sendable, Equatable {
            public let key: String
            public let label: String
            public init(key: String, label: String) {
                self.key = key
                self.label = label
            }
        }

        public let text: String
        public let choices: [Choice]
        public init(text: String, choices: [Choice]) {
            self.text = text
            self.choices = choices
        }
    }

    public let daemon: Daemon
    /// Reads a dialog's choices from the terminal's text; nil when the text holds none the page can answer.
    public let dialog: @Sendable (String) -> Dialog?

    public init(daemon: Daemon, dialog: @escaping @Sendable (String) -> Dialog?) {
        self.daemon = daemon
        self.dialog = dialog
    }

    /// The main conversation as the daemon lists it.
    public func home() async throws -> [String: Any] {
        guard let list = try await daemon.ask(["home": true]) as? [[String: Any]], let first = list.first,
              first["id"] is String else { throw Daemon.Failure.bad }
        return first
    }

    /// Everything the page draws, as JSON: the messages, whether the agent works, and the card it waits on.
    public func state() async throws -> [String: Any] {
        let home = try await home()
        let id = home["id"] as! String
        let history = try await daemon.ask(["messages": id]) as? [String: Any] ?? [:]
        // The owner's rows carry the id the page sent them with, so a message in flight is matched exactly.
        let sentAs = history["sent"] as? [String: String] ?? [:]
        let rows = (history["messages"] as? [[String: Any]] ?? []).compactMap(Self.row).map { row -> [String: Any] in
            guard row["role"] as? String == "owner", let id = row["id"] as? String else { return row }
            var row = row
            row["sent"] = sentAs[id] ?? id
            return row
        }
        var out: [String: Any] = ["messages": Array(rows.suffix(200)), "working": home["working"] as? Bool ?? false]
        if home["waiting"] as? Bool == true, let pane = try await daemon.ask(["screen": id]) as? [String: Any] {
            out["card"] = card(pane) ?? NSNull()
        }
        return out
    }

    /// Only the words of the two people: tool rows and marks stay in the terminal.
    static func row(_ message: [String: Any]) -> [String: Any]? {
        guard let id = message["id"] as? String, let text = message["text"] as? String, !text.isEmpty else { return nil }
        let role: String
        switch message["role"] as? String {
        case "user": role = "owner"
        case "assistant": role = "agent"
        default: return nil
        }
        var row: [String: Any] = ["id": id, "role": role, "text": text]
        if let at = message["at"] as? Double { row["at"] = at }
        return row
    }

    /// A question card for AskUserQuestion, a choice card for any other dialog with numbered choices, else a card
    /// that sends the owner to the terminal.
    func card(_ pane: [String: Any]) -> [String: Any]? {
        guard pane["waiting"] as? Bool == true, let seen = pane["mark"] as? String else { return nil }
        let text = pane["text"] as? String ?? ""
        if let form = pane["form"] as? [String: Any] {
            if let questions = form["questions"] as? [[String: Any]], !questions.isEmpty {
                return ["kind": "question", "seen": seen, "questions": questions.map { question in
                    [
                        "question": question["question"] as? String ?? "",
                        "header": question["header"] as? String ?? "",
                        "multi": question["multiSelect"] as? Bool ?? false,
                        "options": (question["options"] as? [[String: Any]] ?? []).map {
                            ["label": $0["label"] as? String ?? "", "description": $0["description"] as? String ?? ""]
                        },
                    ] as [String: Any]
                }]
            }
            // A form for secrets: typed on the host, never in the page.
            return ["kind": "terminal", "text": form["secret"] as? String ?? ""]
        }
        if let dialog = dialog(text), !dialog.choices.isEmpty {
            return ["kind": "choice", "seen": seen, "text": dialog.text,
                    "choices": dialog.choices.map { ["key": $0.key, "label": $0.label] }]
        }
        return ["kind": "terminal", "text": ""]
    }

    public func send(_ text: String, id: String) async throws -> Bool {
        let home = try await home()
        let answer = try await daemon.ask(["send": home["id"] as! String, "text": text, "uuid": id]) as? [String: Any]
        return answer?["ok"] as? Bool == true
    }

    public func answer(_ answers: [String], seen: String) async throws -> Bool {
        let home = try await home()
        let answer = try await daemon.ask(["answer": home["id"] as! String, "seen": seen, "answers": answers]) as? [String: Any]
        return answer?["ok"] as? Bool == true
    }

    public func press(_ key: String, seen: String) async throws -> Bool {
        let home = try await home()
        let answer = try await daemon.ask(["press": home["id"] as! String, "key": key, "seen": seen]) as? [String: Any]
        return answer?["ok"] as? Bool == true
    }

    /// A push's words: Markdown taken out, at most 180 characters.
    public static func excerpt(_ text: String) -> String {
        var plain = text.replacingOccurrences(of: "```[\\s\\S]*?```", with: " ", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "!?\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "[*_`#>|]", with: "", options: .regularExpression)
        plain = plain.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return plain.count > 180 ? String(plain.prefix(179)) + "…" : plain
    }
}
