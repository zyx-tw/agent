import Foundation
import AgentKit

/// The tmux server of agent-tab's own (`-S`) that runs one tab's Claude Code.
public enum Terminal {
    public static let tmux = ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    /// The tmux server to talk to: the default one, or one of its own (`-S`), as `agent-tab` runs each Claude Code
    /// in a server nobody else types into. Set once, before any call.
    nonisolated(unsafe) public static var socket: String?
    /// Pastes one piece into `pane` and presses nothing, guarded: only while the pane is in no mode of its
    /// own and still runs `program`. False when it was not typed.
    public static func paste(_ piece: String, to pane: String, running program: String) -> Bool {
        let buffer = TmuxCommand.buffer(0)
        let commands = [["paste-buffer", "-p", "-r", "-d", "-b", buffer, "-t", pane]]
        guard let command = TmuxCommand.guarded(commands, in: pane, running: program, bracketed: reportsBracketedPaste(pane)),
              call(TmuxCommand.load(into: buffer), input: Data(piece.utf8)).ok else { return false }
        guard call(command).ok else { _ = call(["delete-buffer", "-b", buffer]); return false }
        return true
    }

    /// Presses Return in `pane`, guarded as `paste`.
    public static func enter(in pane: String, running program: String) -> Bool {
        guard let command = TmuxCommand.guarded([TmuxCommand.enter(in: pane)], in: pane, running: program) else { return false }
        return call(command).ok
    }

    /// Presses Escape in `pane`, guarded as `paste`: Claude Code stops its turn.
    public static func escape(in pane: String, running program: String) -> Bool {
        guard let command = TmuxCommand.guarded([["send-keys", "-t", pane, "Escape"]], in: pane, running: program) else { return false }
        return call(command).ok
    }

    /// What `pane` shows, as plain text, or nil when tmux would not say.
    public static func text(of pane: String) -> String? {
        let shown = call(["capture-pane", "-p", "-t", pane])
        return shown.ok ? shown.output : nil
    }

    /// The program in front in `pane` as tmux names it, which the guards compare: only while the pane's own process is
    /// still `pid`. A script's name and its interpreter's may differ, so this is tmux's word, not `/proc`'s.
    public static func front(in pane: String, of pid: Int32) -> String? {
        let shown = call(["display", "-p", "-t", pane, "#{pane_pid}\t#{pane_current_command}"])
        let parts = shown.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\t")
        guard shown.ok, parts.count == 2, Int32(parts[0]) == pid, !parts[1].isEmpty else { return nil }
        return String(parts[1])
    }

    /// Whether this tmux says if a pane takes bracketed paste: `bracket_paste_flag` came in tmux 3.7,
    /// and an older one prints nothing for it. Then the flag is not checked; `paste-buffer -p` still brackets the paste when the program asks for it.
    private static func reportsBracketedPaste(_ pane: String) -> Bool {
        let shown = call(["display", "-p", "-t", pane, "#{bracket_paste_flag}"])
        return shown.ok && !shown.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func run(_ arguments: [String]) -> String {
        call(arguments).output
    }

    /// Runs tmux, with `input` on its standard input, and says whether it
    /// succeeded.
    public static func call(_ arguments: [String], input: Data? = nil) -> (ok: Bool, output: String) {
        guard let tmux else { return (false, "") }
        #if os(Linux)
        // Foundation's Process on Linux can miss a short-lived child's end and wait for ever (seen in `agent-tab`, whose
        // tmux client ends at once): the child is started and waited for here, with nothing in between.
        return spawn(tmux, (socket.map { ["-S", $0] } ?? []) + arguments, input: input)
        #else
        let process = Process()
        let output = Pipe()
        let stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: tmux)
        process.arguments = (socket.map { ["-S", $0] } ?? []) + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        guard (try? process.run()) != nil else { return (false, "") }
        if let input {
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self))
        #endif
    }

    #if os(Linux)
    /// Runs `path` with `arguments`, `input` on its standard input, and waits for it: its output, and whether it
    /// succeeded.
    /// Runs tmux with `arguments` in `environment` rather than this process's own, and waits for it: as `agent-tab`
    /// starts its server, so the server and what it runs see only that environment.
    public static func call(_ arguments: [String], environment: [String: String]) -> Bool {
        guard let tmux else { return false }
        return spawn(tmux, (socket.map { ["-S", $0] } ?? []) + arguments, input: nil, environment: environment).ok
    }

    /// Runs the program at `path` in `environment`, and waits for it: its standard output, and whether it succeeded.
    /// Its errors go nowhere.
    public static func output(_ path: String, _ arguments: [String], environment: [String: String]) -> (ok: Bool, output: String) {
        spawn(path, arguments, input: nil, environment: environment)
    }

    /// As `output`, with `input` written to its standard input, which is then closed.
    public static func output(_ path: String, _ arguments: [String], input: Data, environment: [String: String]) -> (ok: Bool, output: String) {
        spawn(path, arguments, input: input, environment: environment)
    }

    private static func spawn(_ path: String, _ arguments: [String], input: Data?, environment: [String: String]? = nil) -> (ok: Bool, output: String) {
        var out: [Int32] = [0, 0], inp: [Int32] = [0, 0]
        guard pipe(&out) == 0 else { return (false, "") }
        guard pipe(&inp) == 0 else { close(out[0]); close(out[1]); return (false, "") }
        // Only the child's own copies stay open in it: the tmux server it may start keeps none of these.
        for fd in out + inp { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inp[0], 0)
        posix_spawn_file_actions_adddup2(&actions, out[1], 1)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        defer { for arg in argv { free(arg) } }
        var pid: pid_t = 0
        let envp: [UnsafeMutablePointer<CChar>?]? = environment.map { $0.map { strdup("\($0.key)=\($0.value)") } + [nil] }
        defer { for entry in envp ?? [] { free(entry) } }
        let started = envp.map { posix_spawn(&pid, path, &actions, nil, argv, $0) } ?? posix_spawn(&pid, path, &actions, nil, argv, environ)
        close(inp[0]); close(out[1])
        guard started == 0 else { close(inp[1]); close(out[0]); return (false, "") }
        if let input {
            input.withUnsafeBytes { raw in
                var at = 0
                while at < raw.count {
                    let wrote = write(inp[1], raw.baseAddress! + at, raw.count - at)
                    if wrote < 0 { if errno == EINTR { continue }; break }
                    at += wrote
                }
            }
        }
        close(inp[1])
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let got = read(out[0], &buffer, buffer.count)
            if got < 0 { if errno == EINTR { continue }; break }
            if got == 0 { break }
            data.append(buffer, count: got)
        }
        close(out[0])
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 { if errno != EINTR { return (false, String(decoding: data, as: UTF8.self)) } }
        let exited = (status & 0x7f) == 0
        return (exited && ((status >> 8) & 0xff) == 0, String(decoding: data, as: UTF8.self))
    }
    #endif
}
