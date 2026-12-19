// agentd: the daemon that owns every Claude Code conversation on this host and the tabs they sit in. Clients (the
// `agent` command, a chat client over `ssh -W`) only show them, through its Unix socket. systemd runs it as the user
// service `agent.service`; it is never started by hand or by a client.
#if os(Linux)
import Foundation
import Glibc
import AgentHost
import AgentKit

func say(_ line: String) { FileHandle.standardError.write(Data("\(line)\n".utf8)) }

// Every client is served on a thread of its own, and each read of a conversation parses megabytes that are freed at
// its end. glibc keeps what was freed in each thread's arena rather than handing it back, so the daemon grew to
// hundreds of MB with nothing held. What is free goes back every 30 seconds.
@_silgen_name("malloc_trim") func mallocTrim(_ pad: Int) -> Int32
let trimming = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "agent.trim"))
trimming.schedule(deadline: .now() + 30, repeating: 30)
trimming.setEventHandler { _ = mallocTrim(0) }
trimming.resume()

/// Leaves unless this is the one daemon here: called with no arguments, and holding the lock no other agentd holds.
func claim() {
    guard CommandLine.arguments.count == 1 else {
        say("usage: agentd (run by agent.service; clients use its socket)")
        exit(64)
    }
    // One daemon per socket: a second one leaves at once instead of waiting beside the first, or taking the socket.
    // The lock sits beside the socket, so every agentd that would serve it takes the same one; it is held, open, for
    // as long as this process lives.
    let path = Clients.path + ".lock"
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    let file = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard file >= 0 else {
        say("agentd: cannot open \(path)")
        exit(78)
    }
    guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
        say("agentd already runs here (\(path))")
        exit(75)
    }
}

/// Takes the cgroup systemd delegated (`Delegate=yes`): agentd moves itself into `agentd/` inside it, so each Claude
/// Code can have a group of its own beside it. Without a delegated group, process groups are all there is.
func delegate() {
    guard let line = try? String(contentsOfFile: "/proc/self/cgroup", encoding: .utf8)
            .split(separator: "\n").first(where: { $0.hasPrefix("0::") }) else { return }
    let root = "/sys/fs/cgroup" + line.dropFirst(3)
    // Only a service of the agent's own (agent.service, or a check's agent-check-….service): an agentd started by
    // hand never touches the cgroup it was started in.
    let unit = root.split(separator: "/").last.map(String.init) ?? ""
    guard unit.hasPrefix("agent"), unit.hasSuffix(".service"), access(root + "/cgroup.procs", W_OK) == 0 else { return }
    let own = root + "/agentd"
    guard mkdir(own, 0o755) == 0 || errno == EEXIST,
          (try? "\(getpid())".write(toFile: own + "/cgroup.procs", atomically: false, encoding: .utf8)) != nil else {
        return say("cgroup: cannot move into \(own); closing a tab stops its process group only")
    }
    Headless.groups = root
    say("cgroup: each session runs in a group of its own under \(root)")
}

/// Says whether Claude Code is the version this release was tested with. Another version still runs, but its screens
/// may differ from what the tab bridge reads: the log says so at every start.
func checkClaude() {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["claude", "--version"]
    process.environment = ProcessInfo.processInfo.environment.merging(["DISABLE_AUTOUPDATER": "1"]) { $1 }
    let out = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return say("claude: not found on PATH; no conversation can start") }
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    let found = ClaudePin.parse(text)
    if found == ClaudePin.version { say("claude: \(ClaudePin.version), the pinned version") }
    else { say("warning: claude is \(found ?? "unknown"), not the pinned \(ClaudePin.version); the tab bridge may misread its screens") }
}

/// Waits until Claude Code is signed in as the configured account and set up (`SignIn`): no conversation starts
/// before, so no tab sits at a login or setup screen nobody here can answer. Says what is missing once each time
/// it changes, and looks again every 30 seconds.
func waitForSignIn(_ config: AgentConfig) {
    var told: String?
    while true {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["claude", "auth", "status", "--json"]
        process.environment = ProcessInfo.processInfo.environment.merging(["DISABLE_AUTOUPDATER": "1"]) { $1 }
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        var status = Data()
        if (try? process.run()) != nil {
            status = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
        }
        // In the home folder; a check that names Claude Code's folder (`AGENT_CLAUDE_HOME`) keeps it beside that one.
        let given = ProcessInfo.processInfo.environment["AGENT_CLAUDE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
        let home = given.map { ($0 as NSString).deletingLastPathComponent } ?? FileManager.default.homeDirectoryForCurrentUser.path
        let settings = FileManager.default.contents(atPath: home + "/.claude.json")
        guard let missing = SignIn.missing(status: status, settings: settings, folder: config.projects, email: config.email) else {
            if told != nil { say("claude: logged in and set up") }
            return
        }
        if missing != told { say("waiting: \(missing)") }
        Gate.set(missing)
        told = missing
        sleep(30)
    }
}

claim()
let config = AgentConfig.current
say("agent: \(config.name), for \(config.owner); permission mode \(config.permissionMode)")
delegate()
checkClaude()
// The home conversation's system prompt, from the config, unless the owner wrote their own.
HomeVoice.write()
// A program here that could ssh into this host would pass for the owner on the socket (`SocketPeer`).
if SocketPeer.selfAuthorized() { say("warning: this host's own ssh key may log in here; a program could pass for the owner") }
say("quiet since \(Headless.quietSince)")
// tmux may leave before it reads a message: an error to report, not a signal that ends the daemon.
signal(SIGPIPE, SIG_IGN)
// The home conversation's words and questions reach the chat page, which sends them as notifications.
Headless.homeSaid = { Headless.shared.announce(["type": "agent_home_said", "text": $0]) }
Headless.homeAsked = { Headless.shared.announce(["type": "agent_home_asked", "text": $0]) }
// Without its socket the daemon is of no use: it stops, and systemd starts it again. Until the gate opens, a request
// that would start or reach a conversation hears why it cannot yet (`Gate`).
guard Clients.serve() else { exit(1) }
// A user that can become root could turn every gate off: no conversation starts, and a client hears why.
if let refused = Privilege.refusal(uid: getuid(), groups: Privilege.groups(), sudoNoPassword: Privilege.sudoNoPassword(),
                                   allowed: config.privileged) {
    say("refused: \(refused)")
    Gate.set(refused)
    dispatchMain()
}
if config.privileged { say("warning: permissions.privileged is set; the agent may become root on this host") }
DispatchQueue.global().async {
    waitForSignIn(config)
    // The tabs a previous agentd left running are taken over before the gate opens: no second Claude Code may start
    // on one of them.
    Headless.shared.adopt()
    Gate.set(nil)
    // The conversations the last stop cut off go on, each in its own Claude Code.
    Headless.shared.resume()
}
dispatchMain()
#else
print("agentd runs on Linux.")
#endif
