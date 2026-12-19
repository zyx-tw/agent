import Foundation
import AgentKit

/// The tmux commands agent-tab sends to the pane its Claude Code runs in, as argument lists. `Terminal` runs them.
public enum TmuxCommand {
    /// The buffer a pasted piece waits in between loading and pasting it.
    public static let buffer = "agent"

    /// The buffer that holds the `index`th piece of one message.
    public static func buffer(_ index: Int) -> String { "\(buffer)-\(index)" }

    /// The tmux command that reads a piece into `buffer`, from standard input, as bytes.
    public static func load(into buffer: String) -> [String] { ["load-buffer", "-b", buffer, "-"] }

    /// The tmux command that presses Return in `pane`.
    public static func enter(in pane: String) -> [String] {
        ["send-keys", "-t", pane, "Enter"]
    }

    /// The tmux command that presses `key` in `pane`.
    public static func press(_ key: RemoteKey, in pane: String) -> [String] {
        ["send-keys", "-t", pane, key.tmux]
    }

    /// One tmux command that runs `commands` in `pane` only if, at that moment, the pane is in no
    /// mode of tmux's own, still runs `program` in front, and, with `bracketed`, takes bracketed
    /// paste. tmux checks and acts in one step, so nothing can change in between: a check and a
    /// key sent in 2 calls left room for copy mode to take the key, or for the shell to take a
    /// Return after Claude Code left. Otherwise the command fails, so the caller hears that
    /// nothing was sent. Nil for a pane, a program or an argument that cannot be quoted safely.
    public static func guarded(_ commands: [[String]], in pane: String, running program: String, bracketed: Bool = false) -> [String]? {
        guard pane.range(of: "^%[0-9]+\\z", options: .regularExpression) != nil,
              program.range(of: "^[A-Za-z0-9._+-]+\\z", options: .regularExpression) != nil,
              !commands.isEmpty
        else { return nil }
        var parts: [String] = []
        for command in commands {
            // Each argument goes in single quotes, which tmux reads with no escapes inside.
            guard !command.isEmpty, command.allSatisfy({ !$0.contains("'") && !$0.contains("\n") && !$0.contains("\r") }) else { return nil }
            parts.append(command.map { "'\($0)'" }.joined(separator: " "))
        }
        // Also no input turned off (it would take nothing and still succeed), and no synchronized
        // panes (the keys would go to every pane in the window).
        var condition = "#{&&:#{&&:#{==:#{pane_in_mode},0},#{==:#{pane_current_command},\(program)}},"
            + "#{&&:#{==:#{pane_input_off},0},#{==:#{synchronize-panes},0}}}"
        if bracketed { condition = "#{&&:\(condition),#{==:#{bracket_paste_flag},1}}" }
        // A pane id tmux never gives: the command fails, and so the whole call does.
        return ["if-shell", "-F", "-t", pane, condition, parts.joined(separator: " ; "), "select-pane -t %999999999"]
    }
}
