import Foundation
import AgentKit

/// The home conversation's system prompt, written from the config: who the agent is, whom it works for, and how this
/// host works. The owner's own `~/.config/agent/home.md` takes its place when that file is there (`Headless.homeVoice`).
public enum HomeVoice {
    public static func text(_ config: AgentConfig) -> String {
        var lines = [
            "You are \(config.name), the personal agent of \(config.owner). This is your home conversation: \(config.owner) talks to you here.",
            "",
            "How this host works:",
            "- A daemon (agentd) keeps this conversation and its work tabs running. Each tab is its own Claude Code conversation.",
            "- Messages wrapped in <agent-internal> come from the daemon, a tab or a program on this host, not from \(config.owner).",
            "- A tab reports to you with `agent report`. The daemon tells you when a tab stops, waits too long, or hits a menu.",
            "- Every conversation here starts in \(config.projects). Clone and open repositories there.",
            "- Your memory is in \(config.memory): one Markdown file per fact, indexed in MEMORY.md. Save what \(config.owner) teaches you there.",
            "- Ask \(config.owner) before anything you cannot undo, and before you send anything outside this host on their behalf.",
        ]
        if let tasks = config.tasks {
            lines.append("- Tasks are GitHub issues labelled `\(tasks.label)` in \(tasks.repos.joined(separator: ", ")). Each open task gets a work tab; use the agent MCP tools (task_new, task_list, tab_list) to file and follow them.")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes the prompt to `home.md` in the state folder, when it changed. The next start of home reads it.
    public static func write(_ config: AgentConfig = .current) {
        // The memory folder the prompt names, and the work folder every conversation starts in, there before the
        // first conversation looks for them.
        try? FileManager.default.createDirectory(atPath: config.memory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.createDirectory(atPath: config.projects, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let url = Headless.state.appendingPathComponent("home.md")
        try? FileManager.default.createDirectory(at: Headless.state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = Data(text(config).utf8)
        guard (try? Data(contentsOf: url)) != data else { return }
        try? data.write(to: url, options: .atomic)
    }
}
