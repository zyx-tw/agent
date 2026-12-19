// agent-web: the chat page for the agent's owner. It serves the page, signs the owner in with a one-time code made
// in an ssh session on this host, passes messages to agentd over its socket, and sends the agent's words as Web Push.
// systemd runs it as the user service `agent-web.service`; agentd trusts it as the owner only there.
import AgentHost
import AgentKit
import AgentWeb
import Foundation
import Hummingbird

func fail(_ line: String) -> Never {
    FileHandle.standardError.write(Data("agent-web: \(line)\n".utf8))
    exit(1)
}

let environment = ProcessInfo.processInfo.environment
let configFile = environment["AGENT_CONFIG"] ?? (NSHomeDirectory() + "/.config/agent/config.json")
let config: WebConfig
do { config = try WebConfig.read(configFile) } catch { fail("\(error)") }
let control = (config.socket as NSString).deletingLastPathComponent + "/agent-web.sock"

switch CommandLine.arguments.dropFirst().first {
case "code":
    guard let answer = Control.ask(path: control, ["code": true]) else { fail("the chat page does not run: systemctl --user start agent-web") }
    guard let code = answer["code"] as? String else { fail(answer["error"] as? String ?? "no code") }
    print("Sign-in code: \(code)\nType it into the chat page within 10 minutes. It works once.")
    exit(0)
case "sign-out":
    guard let answer = Control.ask(path: control, ["signOut": true]) else { fail("the chat page does not run") }
    guard answer["ok"] as? Bool == true else { fail(answer["error"] as? String ?? "not signed out") }
    print("Signed out every browser. Notifications stay off until you sign in again.")
    exit(0)
case nil, "serve":
    break
default:
    fail("usage: agent-web [serve | code | sign-out]")
}

let store: Store
do { store = try Store(folder: URL(fileURLWithPath: config.state).appendingPathComponent("web")) } catch {
    fail("cannot write \(config.state)/web: \(error)")
}

// Where the page's files are: under share/ once installed, in the repo in a build.
let binary = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath().deletingLastPathComponent()
let found = environment["AGENT_WEB_FILES"] ?? [
    binary.appendingPathComponent("../share/agent/web").standardized.path,
    binary.appendingPathComponent("../../../web").standardized.path,
].first { FileManager.default.fileExists(atPath: $0 + "/index.html") }
guard let files = found else { fail("cannot find the page's files; set AGENT_WEB_FILES") }

// A code only for the owner in an ssh session: a tab's programs descend from agentd, never from sshd.
do {
    try Control.serve(path: control, store: store) { pid, uid in uid == getuid() && SocketPeer.underSSH(pid) }
} catch { fail("cannot listen on \(control)") }

let daemon = Daemon(path: config.socket)
let chat = Chat(daemon: daemon) { text in
    guard let dialog = RemoteDialog(screen: text), !dialog.needsTerminal else { return nil }
    return Chat.Dialog(text: dialog.text, choices: dialog.choices.map { .init(key: $0.key.rawValue, label: $0.label) })
}
let hub = Hub()
let pusher = Pusher(store: store, name: config.name)

// Any line about the home conversation tells open pages to read it again.
daemon.follow({ (try? await chat.home())?["id"].map { ["attach": $0] } }) { _ in
    Task { await hub.tell("change") }
}
// The words a home turn ends with, and the questions it asks, become notifications.
daemon.follow({ ["watch": true] }) { line in
    guard let words = Watch.push(for: line) else { return }
    Task {
        await hub.tell("change")
        await pusher.push(words)
    }
}
// Keeps a stream open through proxies that close a quiet one.
Task {
    while true {
        try? await Task.sleep(for: .seconds(25))
        await hub.tell("ping")
    }
}

let theme: Theme
do { theme = try Theme.read(config.theme ?? files + "/theme.json") } catch { fail("\(error)") }
let settings = Server.Settings(host: config.host, port: config.port, name: config.name, files: files, theme: theme)
let app = Application(
    router: Server.router(settings: settings, store: store, chat: chat, hub: hub),
    configuration: .init(address: .hostname(config.host, port: config.port), serverName: nil))
FileHandle.standardError.write(Data("agent-web: \(config.name) on http://\(config.host):\(config.port)\n".utf8))
try await app.runService()
