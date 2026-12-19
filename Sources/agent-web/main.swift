// agent-web: the chat page for the agent's owner. It serves the page, signs the owner in with a one-time code from
// this host, passes messages to the daemon over its socket, and sends the agent's words as Web Push.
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

let store: Store
do { store = try Store(folder: URL(fileURLWithPath: config.state).appendingPathComponent("web")) } catch {
    fail("cannot write \(config.state)/web: \(error)")
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "code":
    // Shown once: the owner types it into the page on the phone.
    do {
        let code = try await store.newCode()
        print("Sign-in code: \(code)\nType it into the chat page within 10 minutes. It works once.")
    } catch { fail("\(error)") }
    exit(0)
case "sign-out":
    do { try await store.signOutAll() } catch { fail("\(error)") }
    print("Signed out every browser. Notifications are off until you sign in again.")
    exit(0)
case nil, "serve":
    break
default:
    fail("usage: agent-web [serve | code | sign-out]")
}

// Where the page's files are: beside the binary in a build, under share/ once installed.
let binary = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
let files = environment["AGENT_WEB_FILES"] ?? [
    binary.appendingPathComponent("../share/agent/web").standardized.path,
    binary.appendingPathComponent("../../../web").standardized.path,
].first { FileManager.default.fileExists(atPath: $0 + "/index.html") } ?? fail("cannot find the page's files; set AGENT_WEB_FILES")

let daemon = Daemon(path: config.socket)
let chat = Chat(daemon: daemon) { text in
    guard let dialog = RemoteDialog(screen: text), !dialog.needsTerminal else { return nil }
    return Chat.Dialog(text: dialog.text, choices: dialog.choices.map { .init(key: $0.key.rawValue, label: $0.label) })
}
let hub = Hub()
let pusher = Pusher(store: store, name: config.name)
let watch = Watch()

// Any line about the main conversation tells open pages to read it again.
daemon.follow({ (try? await chat.home())?["id"].map { ["attach": $0] } }) { _ in
    Task { await hub.tell("change") }
}
daemon.follow({
    guard let id = (try? await chat.home())?["id"] as? String else { return nil }
    watch.follow(home: id)
    return ["watch": true]
}) { line in
    guard let words = watch.push(for: line, name: config.name) else { return }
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

let settings = Server.Settings(host: config.host, port: config.port, name: config.name, files: files)
let app = Application(
    router: Server.router(settings: settings, store: store, chat: chat, hub: hub),
    configuration: .init(address: .hostname(config.host, port: config.port), serverName: nil))
FileHandle.standardError.write(Data("agent-web: \(config.name) on http://\(config.host):\(config.port)\n".utf8))
try await app.runService()
