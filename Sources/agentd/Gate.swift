import Foundation

/// Why no conversation may start yet, or nil once one may: until Claude Code is signed in and set up (`SignIn`), and
/// the tabs a previous agentd left are taken over. The socket serves from the start, so a client hears the reason.
enum Gate {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var why: String? = "the daemon is starting"

    static var missing: String? {
        lock.lock(); defer { lock.unlock() }
        return why
    }

    static func set(_ reason: String?) {
        lock.lock(); why = reason; lock.unlock()
    }

    /// The requests that start or reach a conversation: refused while the gate is shut.
    static let starts: Set<String> = ["create", "home", "attach", "open", "report", "notify_home", "send"]
}
