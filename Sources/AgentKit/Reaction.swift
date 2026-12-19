import Foundation

/// The agent reacts to the person's message with an emoji instead of a reply of no substance: a `the host` block of type
/// `react` in its words, as ` ```the host ` then `{"type": "react", "emoji": "🫡"}` then ` ``` `. The reaction belongs
/// to the person's last message before those words; the block itself never shows.
public enum Reaction {
    /// The emoji the agent may react with: the ones its voice (`~/.claude/home.md`) uses.
    public static let allowed: Set<String> = ["🫡", "👀", "🫠"]

    /// The emoji a text reacts with, the last one when there are several, and the text without its reaction blocks.
    /// A block with another emoji, or not a reaction, stays as it was.
    public static func split(_ text: String) -> (emoji: String?, rest: String) {
        guard text.contains("```agent") else { return (nil, text) }
        var emoji: String?
        var rest = text
        let pattern = /```agent[ \t]*\n(?<json>[^`]*?)\n?```/
        for match in text.matches(of: pattern).reversed() {
            guard let object = try? JSONSerialization.jsonObject(with: Data(match.output.json.utf8)) as? [String: Any],
                  object["type"] as? String == "react",
                  let picked = object["emoji"] as? String, allowed.contains(picked) else { continue }
            if emoji == nil { emoji = picked }
            rest.replaceSubrange(match.range, with: "")
        }
        guard emoji != nil else { return (nil, text) }
        return (emoji, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Puts each of the agent's reactions on the person's message it answers, and takes the blocks out of the agent's words;
    /// words left empty by it go.
    public static func apply(_ messages: [RemoteMessage]) -> [RemoteMessage] {
        var out: [RemoteMessage] = []
        for message in messages {
            guard message.role == .assistant, message.image != true else { out.append(message); continue }
            let (emoji, rest) = split(message.text)
            guard let emoji else { out.append(message); continue }
            if let i = out.lastIndex(where: { $0.role == .user }) { out[i].reaction = emoji }
            if !rest.isEmpty {
                var kept = RemoteMessage(id: message.id, role: message.role, text: rest, image: message.image, at: message.at)
                kept.reaction = message.reaction
                out.append(kept)
            }
        }
        return out
    }
}
