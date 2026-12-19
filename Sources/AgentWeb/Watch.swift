import Foundation

/// Reads the daemon's `watch` stream and says what to push: the words a home turn ends with, and the question home
/// starts to wait on.
public enum Watch {
    public static func push(for line: [String: Any]) -> String? {
        switch line["type"] as? String {
        case "agent_home_said", "agent_home_asked":
            guard let text = line["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        default:
            return nil
        }
    }
}
