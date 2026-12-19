import Foundation
import AgentHost
import TabBridge
import AgentKit

#if os(Linux)

// agent-tab: one of agentd's tabs as Claude Code's interactive mode. agentd starts it where it started `claude -p` and
// talks to it the same way, stream-json on its standard input and output; inside, Claude Code runs in a tmux server
// of its own (`-S`), and is typed into, read off its screen and its transcript, and asked through a hook.
//
//   agent-tab --session <id> [--resume] [--permission-mode <mode>] [--model <m>] [--effort <e>] [--plugins <json>]
//            [--voice <file>] --projects <folder of transcripts>
//   agent-tab --engine codex …  (the same tab with Codex in it, `CodexTab.swift`: no tmux)
//   agent-tab hook <socket>     (Claude Code's hook: hands a question to agent-tab and prints its answer)

setvbuf(stdout, nil, _IOFBF, 1 << 16)
let arguments = Array(CommandLine.arguments.dropFirst())

func log(_ text: String) { FileHandle.standardError.write(Data(("agent-tab: " + text + "\n").utf8)) }

// MARK: The hook

/// Hands one hook call to agent-tab at `path` and returns its answer line; nil with no agent-tab there.
func handOn(_ call: Data, to path: String) -> Data? {
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard fd >= 0, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[i] = b } }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    guard connected == 0 else { close(fd); return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var line = call.filter { $0 != 0x0A }
    line.append(0x0A)
    try? handle.write(contentsOf: line)
    var answer = Data()
    while true {
        guard let chunk = handle.nextChunk(), !chunk.isEmpty else { break }
        answer.append(chunk)
        if answer.contains(0x0A) { break }
    }
    if let end = answer.firstIndex(of: 0x0A) { answer = answer[..<end] }
    return answer.isEmpty ? nil : answer
}

/// Claude Code runs this for a question or a permission: it hands the call to agent-tab and prints the answer. With
/// agent-tab gone it prints nothing, and Claude Code asks on its own screen.
func hook(_ path: String) -> Never {
    if let answer = handOn(FileHandle.standardInput.readDataToEndOfFile(), to: path) { FileHandle.standardOutput.write(answer) }
    exit(0)
}

/// Claude Code runs this before every tool call: the host's gate (`Guard`). A call that passes gets no answer, and
/// Claude Code's own rules decide. One that reads a credential is refused. One that sends mail, deletes or changes
/// the agent's setup waits for the owner through agent-tab, and is refused when nobody can be asked. When this
/// program fails or runs out of time, Claude Code refuses the call (`onFailure`).
func guardCall(_ path: String) -> Never {
    func refuse(_ why: String) -> Never {
        print(ClaudeTUI.hookOutput(event: "PreToolUse", response: ["behavior": "deny", "message": why]))
        exit(0)
    }
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard var call = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        refuse("The agent's gate could not read this call.")
    }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let verdict = Guard.judge(tool: call["tool_name"] as? String ?? "", input: call["tool_input"] as? [String: Any] ?? [:],
                              cwd: call["cwd"] as? String, home: home, state: AgentConfig.current.state)
    switch verdict {
    case .pass:
        exit(0)
    case .refuse(let why):
        refuse(why)
    case .confirm(let why):
        call["agent_guard"] = why
        guard let line = try? JSONSerialization.data(withJSONObject: call), let answer = handOn(line, to: path) else {
            refuse("Refused: \(why) The owner could not be asked, so it did not run.")
        }
        FileHandle.standardOutput.write(answer)
        exit(0)
    }
}

if arguments.first == "hook" { hook(arguments.count > 1 ? arguments[1] : "") }
if arguments.first == "guard" { guardCall(arguments.count > 1 ? arguments[1] : "") }

// MARK: Arguments

func value(_ flag: String) -> String? {
    guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}
guard let first = value("--session"), UUID(uuidString: first) != nil, let projects = value("--projects") else {
    log("usage: agent-tab --session <id> [--resume] [--permission-mode <mode>] [--model <m>] [--effort <e>] [--plugins <json>] [--voice <file>] --projects <folder>")
    exit(2)
}
let home = FileManager.default.homeDirectoryForCurrentUser.path
let voice = value("--voice")
/// Claude Code's permission mode, from the config: `default` unless the owner chose another.
let mode = value("--permission-mode").flatMap { AgentConfig.modes.contains($0) ? $0 : nil } ?? "default"
let claude = ProcessInfo.processInfo.environment["AGENT_CLAUDE"].flatMap { $0.isEmpty ? nil : $0 } ?? "claude"
/// The folder every conversation starts in: the config's `paths.projects`. Claude Code trusts the home folder for one
/// session only, so a conversation never starts there. `AGENT_DIR` names another, for a check.
let folder = ProcessInfo.processInfo.environment["AGENT_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? AgentConfig.current.projects
/// Where Claude Code keeps its running sessions (`sessions/<pid>.json`), which name the conversation it is in:
/// `/clear` moves it to another.
let configDir = value("--config") ?? home + "/.claude"
/// The agent's memory folder, from the config, as Claude Code's auto memory folder. `AGENT_MEMORY` for a check.
let memory = ProcessInfo.processInfo.environment["AGENT_MEMORY"].flatMap { $0.isEmpty ? nil : $0 } ?? AgentConfig.current.memory
let place: String = {
    let base = ProcessInfo.processInfo.environment["AGENT_TUI_DIR"].flatMap { $0.isEmpty ? nil : $0 }
        ?? AgentConfig.current.state + "/tui"
    try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return base
}()
let me = getpid()
Terminal.socket = "\(place)/\(me).sock"
let hookSocket = "\(place)/\(me).hook"
let linkSocket = "\(place)/\(me).link"
let pictures = "\(place)/\(me).pictures"

/// What Claude Code is started with; a change of model, effort or plugins starts it again with the new ones.
final class Wanted: @unchecked Sendable {
    var model = value("--model")
    var effort = value("--effort")
    var plugins: [String: Bool]? = value("--plugins").flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Bool] }

    /// What the running Claude Code was started with: a change that asks for the same starts nothing again (
    /// agentd's change of every tab at once ended each tab's background work, so none of them heard its CI).
    var started: (model: String?, effort: String?, plugins: [String: Bool]?) = (nil, nil, nil)
    var changed: Bool { started.model != model || started.effort != effort || started.plugins != plugins }
}
let wanted = Wanted()
/// agentd's note for a work tab, appended to Claude Code's system prompt.
let note = value("--note")
/// agentd's MCP server for this tab, as `--mcp-config` takes it.
let mcp = value("--mcp")

/// The Codex behind this tab when its engine is Codex; nil for Claude Code. Set once, before anything is read.
let codex: CodexTab? = value("--engine") == "codex"
    ? CodexTab(session: first.lowercased(), projects: projects, place: place, pictures: pictures, model: value("--model"), effort: value("--effort"))
    : nil

// MARK: Output

let out = NSLock()
/// The line to agentd: a socket of agent-tab's own (`<me>.link`), not its standard output, so a agentd that restarts finds
/// the tab still running and connects again. Held under `out`.
final class Link: @unchecked Sendable {
    var handle: FileHandle?
    /// What was said while no agentd listened, oldest first, told to the next one that connects.
    var backlog: [Data] = []
    /// Since when nobody listens; nil while somebody does.
    var gone: Date? = Date()
}
let link = Link()
/// The most lines kept for a agentd that is away: a long absence loses the oldest.
let backlogLimit = 20000
func say(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    out.lock(); defer { out.unlock() }
    emit(data + Data([0x0A]))
}
/// Sends one line, or keeps it for the next agentd. Must hold `out`.
func emit(_ line: Data) {
    if let handle = link.handle {
        if (try? handle.write(contentsOf: line)) != nil { return }
        link.handle = nil
        link.gone = Date()
    }
    link.backlog.append(line)
    if link.backlog.count > backlogLimit { link.backlog.removeFirst(link.backlog.count - backlogLimit) }
}

// MARK: State

/// Everything the threads share, under one lock.
final class State: @unchecked Sendable {
    let lock = NSLock()
    var session: String
    var reader: ClaudeTUI.Reader
    var offset: UInt64 = 0
    var pending: Data = Data()
    /// Messages from agentd still to type, oldest first.
    var queue: [[String: Any]] = []
    /// Messages typed, waiting for the transcript to show them taken; with when to give up.
    var typed: [(typed: ClaudeTUI.Typed, until: Date)] = []
    /// Words taken into Claude Code's queue already told as taken: their row later is not told again.
    /// Queued messages told taken already: the id they came with and their words, until their row comes.
    var echoes: [(uuid: String, words: String)] = []
    var pane: String?
    var pid: Int32 = 0
    var program: String?
    var screen: ClaudeTUI.Screen = .starting
    var readyAt: Date?
    /// agentd's `initialize`, answered once the prompt is up.
    var hello: String?
    var restart = false
    /// The restart must happen even with nothing changed (plugins reloaded, an MCP sign-in to pick up).
    var forced = false
    /// When the restart was first asked for: one waits for background work, but not for ever.
    var restartAsked: Date?
    var answers: [String: DispatchSemaphore] = [:]
    var answered: [String: [String: Any]] = [:]
    /// The questions from hooks not answered yet, as said to agentd.
    var asked: [String: [String: Any]] = [:]
    var ending = false
    var images = 0
    init(session: String) {
        self.session = session
        reader = ClaudeTUI.Reader(session: session)
    }
}
let state = State(session: first.lowercased())
var resume = arguments.contains("--resume")

// MARK: tmux

func quoted(_ word: String) -> String { "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Starts Claude Code in this tab's own tmux server, the server's first and only pane.
func startClaude() -> Bool {
    let binary = quoted(CommandLine.arguments[0].hasPrefix("/") ? CommandLine.arguments[0] : (Bundle.main.executablePath ?? CommandLine.arguments[0]))
    let hookCall = binary + " hook " + quoted(hookSocket)
    // Home is the conversation with the voice file; a work tab has a note instead.
    let settings = ClaudeTUI.settings(hook: hookCall, guard: binary + " guard " + quoted(hookSocket), effort: wanted.effort,
                                      plugins: wanted.plugins, memory: memory, home: voice != nil,
                                      allow: AgentConfig.current.allow)
    state.lock.lock()
    let args = ClaudeTUI.arguments(session: state.session, resume: resume, mode: mode, model: wanted.model, settings: settings, voice: voice,
                                   note: note, mcp: mcp)
    wanted.started = (wanted.model, wanted.effort, wanted.plugins)
    state.lock.unlock()
    let command = claude + " " + args.map(quoted).joined(separator: " ")
    // Right after a restart the old server may still be going away on the same socket: a new one is tried again a
    // few times, for at most 3 seconds.
    var started = false
    for _ in 0..<30 {
        started = Terminal.call(["-f", "/dev/null", "new-session", "-d", "-s", "agent", "-x", "200", "-y", "50", "-c", folder, "bash", "-lc", "exec " + command],
                                environment: ClaudeTUI.environment(ProcessInfo.processInfo.environment))
        if started { break }
        usleep(100_000)
    }
    guard started else { return false }
    _ = Terminal.call(["set-option", "-g", "status", "off"])
    _ = Terminal.call(["set-option", "-g", "history-limit", "2000"])
    let shown = Terminal.run(["display", "-p", "-t", "agent", "#{pane_id} #{pane_pid}"]).split(separator: " ")
    guard shown.count == 2, let pid = Int32(shown[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
    state.lock.lock()
    state.pane = String(shown[0])
    state.pid = pid
    state.program = nil
    state.screen = .starting
    state.readyAt = nil
    state.lock.unlock()
    resume = true
    return true
}

/// Ends Claude Code and all it started, then its tmux server. Ending the server alone is not enough: tmux sends
/// its panes SIGHUP, and Claude Code lives on without its terminal, so each restart would leave one more running.
/// Waits until they are gone.
func stopClaude() {
    state.lock.lock(); let pid = state.pid; state.lock.unlock()
    // Read before any of it ends: an orphan is no one's child any more, and could not be found.
    // The server too: it leaves after the socket stops answering, and takes the socket file with it as it goes,
    // so one that left late took the new server's (the tab ended at the next change of model).
    let server = pid_t(Terminal.run(["display", "-p", "#{pid}"]).trimmingCharacters(in: .whitespacesAndNewlines))
    let processes = (pid > 0 ? Proc.tree(pid) : []) + (server.map { [$0] } ?? [])
    for one in processes where one != server { kill(one, SIGTERM) }
    _ = Terminal.call(["kill-server"])
    // Its background work ends with it.
    state.lock.lock(); let gone = state.reader.restarted(); state.lock.unlock()
    if let gone { say(gone) }
    // Asked for 3 seconds, then made to. Only then is the socket file free for the next server.
    let alive = { processes.filter { kill($0, 0) == 0 && !Proc.zombie($0) } }
    for _ in 0..<30 where !alive().isEmpty { usleep(100_000) }
    for one in alive() {
        log("process \(one) of the old Claude Code did not end when asked; killed")
        kill(one, SIGKILL)
    }
    for _ in 0..<30 where server.map({ kill($0, 0) == 0 && !Proc.zombie($0) }) == true { usleep(100_000) }
    unlink(Terminal.socket!)
}

func end(_ code: Int32) -> Never {
    state.lock.lock(); state.ending = true; state.lock.unlock()
    if let codex { codex.stop() } else { stopClaude() }
    for path in [Terminal.socket!, hookSocket, linkSocket] { unlink(path) }
    try? FileManager.default.removeItem(atPath: pictures)
    out.lock(); fflush(stdout); out.unlock()
    exit(code)
}

// MARK: The hook's server

/// Listens for the hook: each call becomes a `can_use_tool` request to agentd, and agentd's answer the hook's.
/// A Unix socket listening at `path`, mode 0600; nil when it cannot be made.
func bindUnix(_ path: String) -> Int32? {
    unlink(path)
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard fd >= 0, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { log("socket path too long: \(path)"); return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { raw in for (i, b) in bytes.enumerated() { raw[i] = b } }
    let bound = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    chmod(path, 0o600)
    guard bound == 0, Foundation.listen(fd, 8) == 0 else { log("socket \(path): \(errno)"); return nil }
    return fd
}

func listen() {
    guard let fd = bindUnix(hookSocket) else { return }
    Thread.detachNewThread {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { if errno == EINTR { continue }; return }
            Thread.detachNewThread { answerHook(client) }
        }
    }
}

func answerHook(_ fd: Int32) {
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var data = Data()
    while !data.contains(0x0A) {
        guard let chunk = handle.nextChunk(), !chunk.isEmpty else { break }
        data.append(chunk)
    }
    guard let call = try? JSONSerialization.jsonObject(with: data.prefix { $0 != 0x0A }) as? [String: Any] else { return }
    let event = call["hook_event_name"] as? String ?? "PreToolUse"
    let id = UUID().uuidString.lowercased()
    let done = DispatchSemaphore(value: 0)
    let rules = ClaudeTUI.askRules(ClaudeTUI.settingsFiles(cwd: call["cwd"] as? String ?? folder, config: configDir, home: home))
    let asked: [String: Any] = ["type": "control_request", "request_id": id, "request": ClaudeTUI.canUseTool(call, askRules: rules)]
    // Kept until answered: a agentd that connects after a restart is told it again, since it knows nothing of it.
    state.lock.lock(); state.answers[id] = done; state.asked[id] = asked; state.lock.unlock()
    say(asked)
    done.wait()
    state.lock.lock()
    let response = state.answered.removeValue(forKey: id) ?? ["behavior": "deny", "message": "agentd went away."]
    state.answers[id] = nil
    state.asked[id] = nil
    state.lock.unlock()
    try? handle.write(contentsOf: Data((ClaudeTUI.hookOutput(event: event, response: response) + "\n").utf8))
}

// MARK: Input from agentd

func answer(_ request: String, _ response: [String: Any]) {
    say(["type": "control_response", "response": ["subtype": "success", "request_id": request, "response": response]])
}

func refuse(_ request: String, _ why: String) {
    say(["type": "control_response", "response": ["subtype": "error", "request_id": request, "error": why]])
}

/// The plugins the person's own settings turn on or off, with this tab's changes over them.
func plugins() -> [String: Bool] {
    let settings = (try? Data(contentsOf: URL(fileURLWithPath: home + "/.claude/settings.json")))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let theirs = settings?["enabledPlugins"] as? [String: Bool] ?? [:]
    return theirs.merging(wanted.plugins ?? [:]) { $1 }
}

// MARK: Models, through Claude Code's headless mode

/// The models last read, and the requests waiting on a read under way.
final class Models: @unchecked Sendable {
    let lock = NSLock()
    var told: (at: Date, list: [[String: Any]])?
    var reading: [String] = []
}
let models = Models()

/// `list_models`: the interactive mode draws its model menu on its own screen, with no way to ask from outside, so a
/// `claude -p` is asked instead: no MCP servers and no turn, so it answers in about a second and
/// costs nothing. One read at a time; a read is kept 10 minutes.
func listModels(_ id: String) {
    models.lock.lock()
    if let told = models.told, Date().timeIntervalSince(told.at) < 600 {
        models.lock.unlock(); return answer(id, ["models": told.list])
    }
    models.reading.append(id)
    let first = models.reading.count == 1
    models.lock.unlock()
    guard first else { return }
    DispatchQueue.global().async {
        let command = claudeCommand(["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
                                     "--strict-mcp-config", "--mcp-config", #"{"mcpServers":{}}"#])
        let read = Terminal.output("/bin/bash", ["-lc", "cd " + quoted(folder) + " && exec timeout 30 " + command],
                                   input: Data(ClaudeTUI.modelsRequest.utf8),
                                   environment: ClaudeTUI.environment(ProcessInfo.processInfo.environment))
        let list = ClaudeTUI.models(read.output)
        models.lock.lock()
        let waiting = models.reading
        models.reading = []
        if let list { models.told = (Date(), list) }
        models.lock.unlock()
        if list == nil { log("claude -p did not list the models") }
        for one in waiting {
            if let list { answer(one, ["models": list]) } else { refuse(one, "Claude Code did not list its models.") }
        }
    }
}

// MARK: MCP, through Claude Code's own `claude mcp` commands

/// The words that run Claude Code, with `words` after them.
func claudeCommand(_ words: [String]) -> String {
    claude + " " + words.map(quoted).joined(separator: " ")
}

/// The servers last read, the requests waiting on a read under way, and the sign-ins waiting on the browser.
final class Servers: @unchecked Sendable {
    let lock = NSLock()
    var told: (at: Date, list: [[String: Any]])?
    var reading: [String] = []
    var logins: [String: (pane: String, pid: Int32)] = [:]
}
let servers = Servers()

/// `mcp_status`: what `claude mcp list` says, run in this tab's folder, as Claude Code's own command
/// checks every server. One read at a time; a read is kept 20 seconds. A read that failed is refused, never told
/// as an empty list.
func mcpStatus(_ id: String) {
    servers.lock.lock()
    if let told = servers.told, Date().timeIntervalSince(told.at) < 20 {
        servers.lock.unlock(); return answer(id, ["mcpServers": told.list])
    }
    servers.reading.append(id)
    let first = servers.reading.count == 1
    servers.lock.unlock()
    guard first else { return }
    DispatchQueue.global().async {
        let read = Terminal.output("/bin/bash", ["-lc", "cd " + quoted(folder) + " && exec timeout 120 " + claudeCommand(["mcp", "list"])],
                                   environment: ClaudeTUI.environment(ProcessInfo.processInfo.environment))
        let list = ClaudeTUI.mcpServers(read.output)
        // An answer with no server in it is known only when Claude Code says it has none: any other is a read that
        // went wrong (a settings file half written, a screen of another shape), told as one, never as an empty list.
        let known = !list.isEmpty || (read.ok && read.output.contains("No MCP servers configured"))
        servers.lock.lock()
        let waiting = servers.reading
        servers.reading = []
        if known { servers.told = (Date(), list) }
        servers.lock.unlock()
        if !known { log("claude mcp list did not answer: exit \(read.ok ? 0 : 1), \(read.output.split(separator: "\n").count) lines, no server read") }
        for one in waiting {
            if known { answer(one, ["mcpServers": list]) } else { refuse(one, "Claude Code's `claude mcp list` did not answer.") }
        }
    }
}

func forget() { servers.lock.lock(); servers.told = nil; servers.lock.unlock() }

/// The screen of a sign-in's pane, its wrapped lines joined.
func shown(_ pane: String) -> String { Terminal.run(["capture-pane", "-p", "-J", "-t", pane]) }

/// `mcp_authenticate`: `claude mcp login <server> --no-browser` in a window of this tab's own tmux server, as Claude
/// Code's own sign-in; the page it names is told, with the port on localhost the browser comes back to.
func mcpLogin(_ id: String, _ name: String) {
    DispatchQueue.global().async {
        servers.lock.lock(); let old = servers.logins.removeValue(forKey: name); servers.lock.unlock()
        if let old { _ = Terminal.call(["kill-pane", "-t", old.pane]) }
        let opened = Terminal.call(["new-window", "-d", "-P", "-F", "#{pane_id} #{pane_pid}", "-t", "agent:", "-c", folder,
                                    "bash", "-lc", "exec " + claudeCommand(["mcp", "login", name, "--no-browser"])])
        let parts = opened.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ")
        guard opened.ok, parts.count == 2, let pid = Int32(parts[1]) else { return refuse(id, "Could not start signing in to \(name).") }
        let pane = String(parts[0])
        // Its last screen stays once it ends: the sign-in says how it went as it leaves, and a pane that closed with
        // it would leave nothing to read (seen in CI, where it ends at once).
        _ = Terminal.call(["set-option", "-p", "-t", pane, "remain-on-exit", "on"])
        let end = Date().addingTimeInterval(45)
        while Date() < end {
            let screen = shown(pane)
            if let link = ClaudeTUI.signIn(screen) {
                servers.lock.lock(); servers.logins[name] = (pane, pid); servers.lock.unlock()
                var told: [String: Any] = ["authUrl": link.url, "callbackExpected": link.port != nil]
                if let port = link.port { told["callbackPort"] = port }
                log("signing in to an MCP server: the page is told")
                return answer(id, told)
            }
            if case .some(let failed) = ClaudeTUI.signedIn(screen) {
                _ = Terminal.call(["kill-pane", "-t", pane])
                forget()
                return failed.map { refuse(id, $0) } ?? answer(id, [:])
            }
            usleep(200_000)
        }
        _ = Terminal.call(["kill-pane", "-t", pane])
        refuse(id, "Claude Code named no page to sign in to \(name) on.")
    }
}

/// `mcp_oauth_callback_url`: where the browser came back to, pasted into the sign-in that waits for it.
func mcpCallback(_ id: String, _ name: String, _ url: String) {
    DispatchQueue.global().async {
        servers.lock.lock(); let login = servers.logins.removeValue(forKey: name); servers.lock.unlock()
        guard let login else { return refuse(id, "No sign-in to \(name) is waiting.") }
        // Told only once the sign-in is over and the servers' last read forgotten: the next read sees it.
        func close() {
            // Claude Code keeps the sign-in as it leaves: it is let go by itself first.
            for _ in 0..<50 where Terminal.run(["display", "-p", "-t", login.pane, "#{pane_dead}"]).hasPrefix("0") { usleep(200_000) }
            _ = Terminal.call(["kill-pane", "-t", login.pane])
            forget()
        }
        guard let program = Terminal.front(in: login.pane, of: login.pid),
              Terminal.paste(url, to: login.pane, running: program), Terminal.enter(in: login.pane, running: program)
        else { close(); return refuse(id, "The sign-in to \(name) is no longer on screen.") }
        let end = Date().addingTimeInterval(45)
        while Date() < end {
            if case .some(let failed) = ClaudeTUI.signedIn(shown(login.pane)) {
                close()
                log("signing in to an MCP server: " + (failed == nil ? "done" : "failed"))
                return failed.map { refuse(id, $0) } ?? answer(id, [:])
            }
            usleep(200_000)
        }
        // What the screen says at the end is the only word on why: it goes with the refusal.
        let last = shown(login.pane).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.suffix(3).joined(separator: " / ")
        close()
        refuse(id, "Signing in to \(name) did not finish." + (last.isEmpty ? "" : " The screen says: " + last))
    }
}

func control(_ id: String, _ request: [String: Any]) {
    switch request["subtype"] as? String {
    case "initialize":
        state.lock.lock()
        if state.readyAt != nil { state.lock.unlock(); answer(id, [:]) } else { state.hello = id; state.lock.unlock() }
    case "interrupt":
        state.lock.lock(); let pane = state.pane, program = state.program; state.lock.unlock()
        guard let pane, let program, Terminal.escape(in: pane, running: program) else { return refuse(id, "Claude Code is not on screen.") }
        answer(id, [:])
    case "set_model":
        let model = request["model"] as? String
        // agentd's fallback for credits sends words right after: that change cannot wait for background work.
        state.lock.lock(); wanted.model = model; state.restart = true
        if request["now"] as? Bool == true { state.forced = true }
        state.lock.unlock()
        answer(id, model.map { ["model": $0] } ?? [:])
    case "apply_flag_settings":
        let settings = request["settings"] as? [String: Any] ?? [:]
        state.lock.lock()
        if let effort = settings["effortLevel"] as? String { wanted.effort = effort }
        if let more = settings["enabledPlugins"] as? [String: Bool] { wanted.plugins = (wanted.plugins ?? [:]).merging(more) { $1 } }
        state.restart = true
        state.lock.unlock()
        answer(id, [:])
    case "reload_plugins":
        state.lock.lock(); state.restart = true; state.forced = true; state.lock.unlock()
        answer(id, [:])
    case "get_settings":
        // `applied` is what the running Claude Code was started with, so a read after a change tells whether it took
        // hold; `wanted` is what the next start uses. A pick waits for the turn and its background work to end.
        state.lock.lock(); let running = wanted.started, model = wanted.model, effort = wanted.effort; state.lock.unlock()
        var applied: [String: Any] = [:], asked: [String: Any] = [:]
        if let model = running.model { applied["model"] = model }
        if let effort = running.effort { applied["effort"] = effort }
        if let model { asked["model"] = model }
        if let effort { asked["effort"] = effort }
        answer(id, ["applied": applied, "wanted": asked, "effective": ["enabledPlugins": plugins()]])
    case "press":
        // A key the person pressed at a screen agentd showed them (`agent_stuck`).
        guard let name = request["key"] as? String, let key = RemoteKey(rawValue: name) else { return refuse(id, "No such key.") }
        state.lock.lock(); let pane = state.pane; state.lock.unlock()
        guard let pane, Terminal.call(TmuxCommand.press(key, in: pane)).ok else { return refuse(id, "Claude Code is not on screen.") }
        answer(id, [:])
    case "list_permission_rules":
        // Read from the settings files, as the hook reads its `ask` rules: the interactive mode answers no such request.
        guard let rules = ClaudeTUI.permissionRules(ClaudeTUI.settingsFiles(cwd: folder, config: configDir, home: home)) else {
            return refuse(id, "A settings file could not be read: every permission request of this tab waits for you.")
        }
        answer(id, ["state": ["rules": rules]])
    case "list_models":
        listModels(id)
    case "mcp_status":
        mcpStatus(id)
    case "mcp_authenticate":
        guard let name = request["serverName"] as? String, !name.isEmpty else { return refuse(id, "No server named.") }
        mcpLogin(id, name)
    case "mcp_oauth_callback_url":
        guard let name = request["serverName"] as? String, let url = request["callbackUrl"] as? String,
              url.hasPrefix("http://localhost") || url.hasPrefix("http://127.0.0.1") else { return refuse(id, "No callback to a sign-in.") }
        mcpCallback(id, name, url)
    case "mcp_reconnect":
        // Claude Code connects its servers when it starts: the same conversation goes on in a new one, which uses
        // a sign-in just made.
        forget()
        state.lock.lock(); state.restart = true; state.forced = true; state.lock.unlock()
        answer(id, [:])
    case "mcp_toggle":
        refuse(id, "Turning a server on or off is not offered from outside Claude Code's interactive mode: use /mcp in the conversation.")
    default:
        // What only `claude -p` answers (background tasks): the interactive mode draws those on its own screen, with
        // no way to ask from outside.
        refuse(id, "Claude Code's interactive mode does not answer \(request["subtype"] as? String ?? "this").")
    }
}

func heard(_ line: Data) {
    guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
    if let codex { return codex.heard(object) }
    switch object["type"] as? String {
    case "control_request":
        guard let id = object["request_id"] as? String, let request = object["request"] as? [String: Any] else { return }
        control(id, request)
    case "control_response":
        guard let response = object["response"] as? [String: Any], let id = response["request_id"] as? String else { return }
        state.lock.lock()
        state.answered[id] = response["response"] as? [String: Any] ?? ["behavior": "deny", "message": response["error"] as? String ?? "Declined."]
        let done = state.answers[id]
        state.lock.unlock()
        done?.signal()
    case "user":
        state.lock.lock(); state.queue.append(object); state.lock.unlock()
    default:
        break
    }
}

/// Seconds a typed message may take to show in the transcript; `AGENT_TUI_CONFIRM` for a check.
let confirmWithin = Double(ProcessInfo.processInfo.environment["AGENT_TUI_CONFIRM"] ?? "") ?? 30

// MARK: Typing

/// Writes a message's pictures to files Claude Code reads when their paths are pasted alone.
func files(of blocks: [[String: Any]]) -> [String] {
    var paths: [String] = []
    try? FileManager.default.createDirectory(atPath: pictures, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    for block in blocks where block["type"] as? String == "image" {
        guard let source = block["source"] as? [String: Any], let base64 = source["data"] as? String,
              let data = Data(base64Encoded: base64) else { continue }
        let ending = (source["media_type"] as? String) == "image/png" ? "png" : "jpg"
        state.lock.lock(); state.images += 1; let n = state.images; state.lock.unlock()
        let path = "\(pictures)/image-\(n).\(ending)"
        guard FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600]) else { continue }
        paths.append(path)
    }
    return paths
}

/// Waits until the screen shows `seen`, up to `seconds`.
func wait(for seen: (String) -> Bool, pane: String, seconds: Double) -> Bool {
    let until = Date().addingTimeInterval(seconds)
    while Date() < until {
        if let text = Terminal.text(of: pane), seen(text) { return true }
        usleep(50_000)
    }
    return false
}

/// Types one message from agentd into the prompt and presses Return. Its words go in parts Claude Code takes as
/// typed; each picture's path is pasted alone first. Every key is guarded: a pane that changed takes none.
func type(_ message: [String: Any]) {
    let uuid = (message["uuid"] as? String) ?? UUID().uuidString.lowercased()
    let content = (message["message"] as? [String: Any])?["content"]
    let blocks = content as? [[String: Any]] ?? []
    let words = (content as? String) ?? blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    state.lock.lock(); let pane = state.pane, program = state.program; state.lock.unlock()
    guard let pane, let program else { return }
    func unconfirmed(_ why: String) {
        log("message \(uuid.prefix(8)) not confirmed: \(why)")
        say(["type": "system", "subtype": "agent_unconfirmed", "uuid": uuid, "session_id": state.session])
    }
    var typedSomething = false
    for (index, path) in files(of: blocks).enumerated() {
        let before = Terminal.text(of: pane) ?? ""
        let marks = before.components(separatedBy: "[Image #").count
        guard Terminal.paste(path + " ", to: pane, running: program) else {
            return typedSomething ? unconfirmed("a picture was not typed") : requeue(message)
        }
        typedSomething = true
        if !wait(for: { $0.components(separatedBy: "[Image #").count > marks }, pane: pane, seconds: 5) {
            log("picture \(index + 1) of \(uuid.prefix(8)) not shown as taken")
        }
    }
    for part in ClaudeTUI.parts(words) {
        guard Terminal.paste(part, to: pane, running: program) else {
            return typedSomething ? unconfirmed("words were cut off") : requeue(message)
        }
        typedSomething = true
        usleep(30_000)
    }
    // The last of the words on screen before Return, so Return sends them all.
    let tail = String(words.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces).suffix(12))
    if !tail.isEmpty, !wait(for: { $0.contains(tail) }, pane: pane, seconds: 3) { log("words of \(uuid.prefix(8)) not seen before Return") }
    guard Terminal.enter(in: pane, running: program) else { return typedSomething ? unconfirmed("Return was not pressed") : requeue(message) }
    let command = blocks.isEmpty && words.hasPrefix("/")
    state.lock.lock()
    state.typed.append((ClaudeTUI.Typed(uuid: uuid, words: words, command: command), Date().addingTimeInterval(confirmWithin)))
    state.lock.unlock()
}

func requeue(_ message: [String: Any]) {
    state.lock.lock(); state.queue.insert(message, at: 0); state.lock.unlock()
}

// MARK: Reading

func transcript() -> String { "\(projects)/\(state.session).jsonl" }

/// The transcript keeps a typed message under an id Claude Code gave it, not the one it was sent with: agentd hears
/// both, so a client that sent it finds it in the conversation by its own id (a client's waiting bubble).
func sentAs(_ sent: String, as row: [String: Any]) -> [[String: Any]] {
    guard !sent.isEmpty, let kept = row["uuid"] as? String, kept != sent else { return [] }
    return [["type": "system", "subtype": "agent_taken", "uuid": sent, "row": kept, "session_id": state.session]]
}

/// New rows of the transcript, told to agentd; a row that shows a typed message taken tells agentd so.
func readTranscript() {
    state.lock.lock()
    let path = transcript()
    let offset = state.offset
    state.lock.unlock()
    guard let handle = FileHandle(forReadingAtPath: path) else { return }
    defer { try? handle.close() }
    try? handle.seek(toOffset: offset)
    let data = handle.readDataToEndOfFile()
    guard !data.isEmpty else { return }
    state.lock.lock()
    state.offset = offset + UInt64(data.count)
    state.pending.append(data)
    var rows: [[String: Any]] = []
    while let end = state.pending.firstIndex(of: 0x0A) {
        let line = state.pending[state.pending.startIndex..<end]
        state.pending = Data(state.pending[state.pending.index(after: end)...])
        if let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { rows.append(row) }
    }
    var lines: [[String: Any]] = []
    for row in rows {
        let taken = state.typed.firstIndex { $0.typed.taken(by: row) }
        var told = state.reader.take(row)
        if let taken {
            let typed = state.typed.remove(at: taken).typed
            if row["type"] as? String == "queue-operation" {
                // Taken into Claude Code's queue: it is agentd's to forget now; its row comes later.
                told.append(["type": "user", "isReplay": true, "uuid": typed.uuid, "session_id": state.session,
                             "message": ["role": "user", "content": typed.words]])
                state.echoes.append((typed.uuid, ClaudeTUI.Typed(uuid: "", words: typed.words, command: false).words))
            } else {
                for i in told.indices where told[i]["type"] as? String == "user" { told[i]["uuid"] = typed.uuid }
                told += sentAs(typed.uuid, as: row)
            }
        } else if row["type"] as? String == "user", let echo = state.echoes.firstIndex(where: {
            ClaudeTUI.Typed(uuid: "", words: $0.words, command: false).taken(by: row)
        }) {
            // A queued message told already, now its turn's first words: not told twice.
            told += sentAs(state.echoes.remove(at: echo).uuid, as: row)
            told.removeAll { $0["type"] as? String == "user" && $0["isReplay"] as? Bool == true }
        } else if let echo = state.echoes.firstIndex(where: {
            ClaudeTUI.Typed(uuid: "", words: $0.words, command: false).absorbed(by: row) != nil
        }), let kept = ClaudeTUI.Typed(uuid: "", words: state.echoes[echo].words, command: false).absorbed(by: row) {
            // A queued message the running turn took: Claude Code writes it there under its own id, never as a turn's
            // first words, so the client that sent it learns that id here, or its bubble would wait at the end.
            told += sentAs(state.echoes.remove(at: echo).uuid, as: ["uuid": kept])
        }
        lines += told
    }
    state.lock.unlock()
    for line in lines { say(line) }
}

/// Follows `/clear`: Claude Code says in its session file which conversation it is in. Returns what that file says it
/// does now; nil while there is none, as before its prompt first shows.
func followSession() -> Agent.Status? {
    state.lock.lock(); let pid = state.pid, current = state.session; state.lock.unlock()
    guard pid > 0, let data = try? Data(contentsOf: URL(fileURLWithPath: "\(configDir)/sessions/\(pid).json")),
          let agent = Agent(json: data) else { return nil }
    guard UUID(uuidString: agent.id) != nil, agent.id.lowercased() != current else { return agent.status }
    let next = agent.id.lowercased()
    readTranscript()
    state.lock.lock()
    state.session = next
    state.reader.session = next
    state.offset = 0
    state.pending = Data()
    state.lock.unlock()
    log("now in conversation \(next.prefix(8))")
    say(["type": "system", "subtype": "init", "session_id": next])
    return agent.status
}

// MARK: Main loop

signal(SIGPIPE, SIG_IGN)
let terms = [SIGTERM, SIGINT, SIGHUP].map { number -> DispatchSourceSignal in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    source.setEventHandler { end(0) }
    source.resume()
    return source
}

// agentd puts this process in a cgroup of its own just after it starts, then writes its first line: nothing is started
// before that line, so the tmux server and Claude Code are in the cgroup too. The line comes over the link, and the
// link outlives agentd: a agentd that starts later connects to it again and goes on with the same Claude Code.
signal(SIGPIPE, SIG_IGN)
let firstHeard = DispatchSemaphore(value: 0)
let mayGoOn = DispatchSemaphore(value: 0)
var firstLine: Data?
/// The first line of the first agentd waits for the start: this takes it, once, and keeps it. Under `out`.
func claimFirst(_ line: Data) -> Bool {
    out.lock(); defer { out.unlock() }
    guard firstLine == nil else { return false }
    firstLine = line
    return true
}
/// Reads what one agentd says, line by line, until it goes. Only the first line of all waits for the start below.
func listenTo(_ handle: FileHandle) {
    var pending = Data()
    var first = true
    while true {
        guard let chunk = handle.nextChunk(), !chunk.isEmpty else { break }
        pending.append(chunk)
        while let end = pending.firstIndex(of: 0x0A) {
            let line = Data(pending[pending.startIndex..<end])
            pending = Data(pending[pending.index(after: end)...])
            if first, claimFirst(line) {
                firstHeard.signal()
                mayGoOn.wait()
                first = false
                continue
            }
            first = false
            heard(line)
        }
    }
    out.lock()
    if link.handle === handle { link.handle = nil; link.gone = Date(); log("agentd went away; the tab goes on without it") }
    out.unlock()
}
/// What a agentd that connects is told first: where the tab is, its background work, and the questions it never heard.
func greeting() -> [Data] {
    if let codex { return codex.greeting() }
    state.lock.lock()
    let working = state.screen == .working || !state.queue.isEmpty || !state.typed.isEmpty
    let object: [String: Any] = ["type": "system", "subtype": "agent_link", "session_id": state.session, "working": working,
                                 "ready": state.readyAt != nil]
    let tasks = state.reader.tasksChanged()
    let questions = state.asked.values.map { $0 }
    state.lock.unlock()
    return ([object, tasks] + questions).compactMap { try? JSONSerialization.data(withJSONObject: $0) }.map { $0 + Data([0x0A]) }
}
func serveLink() -> Bool {
    guard let fd = bindUnix(linkSocket) else { return false }
    Thread.detachNewThread {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { if errno == EINTR { continue }; return }
            let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
            // One agentd at a time: the newest is the one that lives.
            let hello = greeting()
            out.lock()
            let older = link.handle
            link.handle = nil
            let kept = link.backlog
            link.backlog = []
            let lines = firstLine == nil ? [] : hello + kept
            link.handle = handle
            link.gone = nil
            for line in lines { emit(line) }
            out.unlock()
            try? older?.close()
            Thread.detachNewThread { listenTo(handle) }
        }
    }
    return true
}
guard serveLink() else { log("no link to agentd"); exit(1) }
// Away for good: a tab nobody asks for within this long is let go, so a agentd that never comes back leaves nothing.
let detachLimit = Double(ProcessInfo.processInfo.environment["AGENT_DETACH_LIMIT"] ?? "") ?? 900
Thread.detachNewThread {
    while true {
        sleep(5)
        out.lock(); let since = link.handle == nil ? link.gone : nil; out.unlock()
        if let since, Date().timeIntervalSince(since) > detachLimit {
            log("no agentd for \(Int(detachLimit)) seconds; the tab ends")
            end(0)
        }
    }
}
firstHeard.wait()
if let codex {
    do { try codex.start(note: note, mcp: mcp) } catch {
        log("Codex did not start: \((error as? CodexTab.Failed)?.why ?? "\(error)")")
        end(1)
    }
    if let firstLine { heard(firstLine) }
    mayGoOn.signal()
    while true { sleep(3600) }
}
listen()
// The transcript as it is: a resumed conversation's earlier turns are not told again.
if resume, let size = (try? FileManager.default.attributesOfItem(atPath: transcript()))?[.size] as? UInt64 { state.offset = size }
log("conversation \(state.session.prefix(8)), transcripts in \(projects)")
guard startClaude() else { log("Claude Code did not start"); end(1) }
if let firstLine { heard(firstLine) }
mayGoOn.signal()

/// A menu of Claude Code's own in the middle of a conversation: since when it is open, and when Esc was pressed at it.
var menuSince: Date?
var menuDeclined: Date?
/// What a menu that was declined said, until the transcript says why its turn ended.
var menuText = ""
/// Seconds a menu nobody here can answer stays before it goes to the person; `AGENT_MENU_AFTER` shortens it for a check.
let menuAfter = Double(ProcessInfo.processInfo.environment["AGENT_MENU_AFTER"] ?? "") ?? 10

/// The screen's last lines, as the person is shown them.
func lastLines(_ text: String, _ count: Int = 20) -> String {
    text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(count)
        .map { String($0.prefix(160)) }.joined(separator: "\n")
}

var started = Date()
var readySince: Date?
/// Seconds a restart waits for background work at most; `AGENT_RESTART_WAIT` shortens it for a check.
let restartWait = Double(ProcessInfo.processInfo.environment["AGENT_RESTART_WAIT"] ?? "") ?? 1200
/// The log said once that a restart waits on background work.
var restartWaitTold = false
/// The screen last handed to the person while Claude Code showed no prompt (`agent_stuck`), and when.
var stuckText = ""
/// Seconds without a prompt before the screen goes to the person; `AGENT_STUCK_AFTER` shortens it for a check.
let stuckAfter = Double(ProcessInfo.processInfo.environment["AGENT_STUCK_AFTER"] ?? "") ?? 90
var stuckAt = Date.distantPast
while true {
    usleep(150_000)
    state.lock.lock(); let pane = state.pane; let ending = state.ending; state.lock.unlock()
    if ending { continue }
    guard let pane, let text = Terminal.text(of: pane) else {
        // Claude Code left (`/exit`, or it stopped): so does this tab's run.
        log("Claude Code ended")
        readTranscript()
        end(0)
    }
    let status = followSession()
    readTranscript()
    var screen = ClaudeTUI.screen(text)
    state.lock.lock()
    // Claude Code says itself that it waits on an answer: nothing is typed, whatever the screen's words look like.
    let inMenu = status?.isWaiting == true && state.asked.isEmpty
    if inMenu { screen = .dialog }
    let holdsTurn = state.reader.open, refused = state.reader.refused, asking = !state.asked.isEmpty
    if state.program == nil, screen != .starting { state.program = Terminal.front(in: pane, of: state.pid) }
    let was = state.screen
    state.screen = screen
    var hello: String?
    if screen == .ready || screen == .working, state.readyAt == nil {
        state.readyAt = Date()
        hello = state.hello
        state.hello = nil
        log("Claude Code is up")
    }
    // A turn that wrote no end of its own ends when the prompt shows twice in a row.
    readySince = screen == .ready ? (was == .ready ? readySince ?? Date() : Date()) : nil
    var ended: [String: Any]?
    if let since = readySince, Date().timeIntervalSince(since) > 0.3, state.typed.isEmpty, state.queue.isEmpty {
        ended = state.reader.idle()
    }
    // Messages not taken in time: never typed again, since the person may see them answered twice.
    let now = Date()
    let lost = state.typed.filter { $0.until < now }
    state.typed.removeAll { $0.until < now }
    if state.restart, state.restartAsked == nil { state.restartAsked = now }
    var restart = false
    if state.restart && screen == .ready && state.typed.isEmpty {
        let tasks = state.reader.tasks.count
        let waited = now.timeIntervalSince(state.restartAsked ?? now)
        let changed = wanted.changed
        if !changed && !state.forced {
            // Asked for what already runs: nothing to start again.
            state.restart = false; state.restartAsked = nil
        } else if ClaudeTUI.restartDue(changed: changed, forced: state.forced, tasks: tasks, waited: waited, longest: restartWait) {
            restart = true
            state.restart = false; state.forced = false; state.restartAsked = nil
        } else if !restartWaitTold {
            restartWaitTold = true
            log("the restart waits for \(tasks) background task(s) to end")
        }
    }
    if restart { restartWaitTold = false }
    let next = (screen == .ready || screen == .working) && state.program != nil && !restart && !state.queue.isEmpty
        ? state.queue.removeFirst() : nil
    state.lock.unlock()
    if let hello { answer(hello, [:]) }
    if let ended { say(ended) }
    for one in lost {
        log("message \(one.typed.uuid.prefix(8)) typed but not seen in the transcript")
        say(["type": "system", "subtype": "agent_unconfirmed", "uuid": one.typed.uuid, "session_id": state.session])
    }
    if restart {
        // A new model, effort or plugins: the same conversation goes on in a Claude Code started with them.
        log("starting Claude Code again with what was picked")
        stopClaude()
        guard startClaude() else { log("Claude Code did not start again"); end(1) }
        started = Date()
        continue
    }
    if let next { type(next) }
    state.lock.lock(); let up = state.readyAt != nil; state.lock.unlock()
    var handOn = !up && Date().timeIntervalSince(started) > stuckAfter
    if inMenu, let status {
        let now = Date()
        if menuSince == nil { menuSince = now }
        switch ClaudeTUI.menu(status, asked: asking, holdsTurn: holdsTurn, open: now.timeIntervalSince(menuSince ?? now),
                              declined: menuDeclined.map { now.timeIntervalSince($0) }, patience: menuAfter) {
        case .wait: break
        case .decline:
            menuDeclined = now
            menuText = lastLines(text, 8)
            log("a menu of Claude Code's own holds the turn back: declined with Esc")
            state.lock.lock(); let program = state.program; state.lock.unlock()
            if let program { _ = Terminal.escape(in: pane, running: program) }
        case .handOn: handOn = true
        }
    } else {
        menuSince = nil
        // Declined and gone. Claude Code writes why the turn ended, and agentd acts on that; when it wrote nothing,
        // nobody would hear of the menu, so what it said is told.
        if let at = menuDeclined, refused || Date().timeIntervalSince(at) > 3 {
            menuDeclined = nil
            if !refused { say(["type": "system", "subtype": "agent_declined", "text": menuText, "session_id": state.session]) }
        }
    }
    if handOn, Date().timeIntervalSince(stuckAt) > 5 {
        // A screen nobody here knows: the tab stays, and agentd hands the screen on as a question, so the person can
        // answer it with keys (`press`) instead of finding the tab dead.
        let shown = lastLines(text)
        if shown != stuckText {
            stuckText = shown
            stuckAt = Date()
            log("Claude Code waits at a screen nobody here knows (\(up ? "in the conversation" : "at its start")); it goes to the person")
            say(["type": "system", "subtype": "agent_stuck", "text": shown, "session_id": state.session])
        }
    }
    if up, !inMenu, !stuckText.isEmpty {
        stuckText = ""
        say(["type": "system", "subtype": "agent_stuck_clear", "session_id": state.session])
    }
}

#else
// agentd and its tabs run on a Linux host: on a Mac this only builds.
FileHandle.standardError.write(Data("agent-tab runs on Linux only.\n".utf8))
exit(1)
#endif
