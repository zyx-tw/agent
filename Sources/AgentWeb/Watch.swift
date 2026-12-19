import Foundation

/// Reads the daemon's `watch` stream and says when to push: when the main conversation ends a turn with words for
/// the owner, and when it starts to wait on the owner's answer.
public final class Watch: @unchecked Sendable {
    private let lock = NSLock()
    private var home: String?
    private var waiting = false

    public init() {}

    /// The main conversation's id, learned each time the stream starts.
    public func follow(home id: String) {
        lock.lock(); defer { lock.unlock() }
        if home != id { waiting = false }
        home = id
    }

    /// The words to push for one line of the stream, or nil.
    public func push(for line: [String: Any], name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        switch line["type"] as? String {
        case "agent_home_said":
            guard let text = line["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        case "agent_tabs":
            guard let home, let tabs = line["tabs"] as? [[String: Any]],
                  let tab = tabs.first(where: { $0["id"] as? String == home }) else { return nil }
            let now = tab["waiting"] as? Bool ?? false
            defer { waiting = now }
            return now && !waiting ? "\(name) has a question for you." : nil
        default:
            return nil
        }
    }
}
