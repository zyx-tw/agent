import Foundation
import Hummingbird
import HummingbirdTesting
import Testing
@testable import AgentWeb
#if canImport(Glibc)
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A daemon that answers the chat page's questions from a script, on a socket in a temporary folder.
final class FakeDaemon: @unchecked Sendable {
    let path: String
    let lock = NSLock()
    var asked: [[String: Any]] = []
    var answer: ([String: Any]) -> Any

    init(answer: @escaping ([String: Any]) -> Any) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fd-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("s").path
        self.answer = answer
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            for (i, byte) in path.utf8.enumerated() { raw[i] = byte }
        }
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        listen(fd, 8)
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { return }
                var reader = LineReader(fd: client)
                if let line = reader.next(), let hello = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
                    lock.lock()
                    asked.append(hello)
                    let reply = self.answer(hello)
                    lock.unlock()
                    let data = try! JSONSerialization.data(withJSONObject: reply)
                    _ = Daemon.send(client, data + Data([10]))
                }
                close(client)
            }
        }
    }

    var questions: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return asked
    }
}

struct Fixture {
    let store: Store
    let daemon: FakeDaemon
    let app: Application<RouterResponder<BasicRequestContext>>

    init(waiting: Bool = false, pane: [String: Any] = [:]) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")
        store = try Store(folder: folder)
        daemon = try FakeDaemon { hello in
            if hello["home"] != nil {
                return [["id": "6f1d1a9e-0000-4000-8000-000000000001", "name": "Mochi", "working": false, "waiting": waiting]]
            }
            if hello["messages"] != nil {
                return ["messages": [
                    ["id": "a", "role": "user", "text": "hi", "at": 1.0],
                    ["id": "d", "role": "user", "text": "again"],
                    ["id": "b", "role": "tool", "text": "Bash: ls"],
                    ["id": "c", "role": "assistant", "text": "Hello **Alex**"],
                ], "sent": ["d": "2b3c0000-0000-4000-8000-00000000000d"]]
            }
            if hello["screen"] != nil { return pane }
            return ["ok": true]
        }
        let chat = Chat(daemon: Daemon(path: daemon.path)) { text in
            text.contains("1. Yes") ? .init(text: "Run ls?", choices: [.init(key: "one", label: "Yes"), .init(key: "two", label: "No")]) : nil
        }
        let files = folder.appendingPathComponent("public")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try Data("<!doctype html><title>chat</title>".utf8).write(to: files.appendingPathComponent("index.html"))
        let router = Server.router(
            settings: .init(host: "127.0.0.1", port: 0, name: "Mochi", files: files.path, theme: Theme(font: "system", light: ["background": "oklch(0.99 0 0)"], dark: [:])), store: store,
            chat: chat, hub: Hub())
        app = Application(router: router)
    }
}

let origin: HTTPFields = [.origin: "https://chat.example.com", .init("X-Forwarded-Host")!: "chat.example.com", .contentType: "application/json"]

func body(_ object: [String: Any]) -> ByteBuffer {
    ByteBuffer(bytes: try! JSONSerialization.data(withJSONObject: object))
}

func object(_ response: TestResponse) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: Data(response.body.readableBytesView)) as? [String: Any]) ?? [:]
}

func signedIn(_ client: some TestClientProtocol, _ store: Store) async throws -> HTTPFields {
    let code = await store.newCode()
    let response = try await client.execute(uri: "/api/sign-in", method: .post, headers: origin, body: body(["code": code]))
    #expect(response.status == .ok)
    let cookie = response.headers[.setCookie]!
    #expect(cookie.contains("HttpOnly") && cookie.contains("Secure") && cookie.contains("SameSite=Strict"))
    var headers = origin
    headers[.cookie] = String(cookie.split(separator: ";")[0])
    return headers
}

@Suite struct ServerTests {
    @Test func thePageIsOpenTheChatIsNot() async throws {
        let f = try Fixture()
        try await f.app.test(.router) { client in
            let page = try await client.execute(uri: "/", method: .get)
            #expect(page.status == .ok)
            #expect(page.headers[.init("Content-Security-Policy")!]?.contains("default-src 'self'") == true)
            let manifest = object(try await client.execute(uri: "/manifest.webmanifest", method: .get))
            #expect(manifest["name"] as? String == "Mochi")
            #expect(manifest["background_color"] as? String == "oklch(0.99 0 0)")
            #expect(page.headers[.init("Content-Security-Policy")!]?.contains("ui.zyx.tw") == false)
            let theme = try await client.execute(uri: "/theme.css", method: .get)
            #expect(theme.headers[.contentType] == "text/css; charset=utf-8")
            #expect(String(buffer: theme.body).contains("--background: oklch(0.99 0 0);"))
            #expect(try await client.execute(uri: "/api/chat", method: .get).status == .unauthorized)
            #expect(try await client.execute(uri: "/api/events", method: .get).status == .unauthorized)
            #expect(try await client.execute(uri: "/api/messages", method: .post, headers: origin,
                                             body: body(["text": "x", "id": UUID().uuidString])).status == .unauthorized)
        }
        #expect(f.daemon.questions.isEmpty)
    }

    @Test func aCodeWorksOnceAndFiveWrongOnesEndIt() async throws {
        let f = try Fixture()
        try await f.app.test(.router) { client in
            let code = await f.store.newCode()
            for _ in 0..<5 {
                let wrong = try await client.execute(uri: "/api/sign-in", method: .post, headers: origin, body: body(["code": "AAAA-AAAA"]))
                #expect(wrong.status == .unauthorized)
            }
            let late = try await client.execute(uri: "/api/sign-in", method: .post, headers: origin, body: body(["code": code]))
            #expect(late.status == .unauthorized)

            let fresh = await f.store.newCode()
            let typed = fresh.lowercased().replacingOccurrences(of: "-", with: " ")
            #expect(try await client.execute(uri: "/api/sign-in", method: .post, headers: origin, body: body(["code": typed])).status == .ok)
            #expect(try await client.execute(uri: "/api/sign-in", method: .post, headers: origin, body: body(["code": fresh])).status == .unauthorized)
        }
    }

    @Test func anotherSiteCannotPost() async throws {
        let f = try Fixture()
        try await f.app.test(.router) { client in
            var headers = try await signedIn(client, f.store)
            headers[.origin] = "https://evil.example.net"
            let sent = try await client.execute(uri: "/api/messages", method: .post, headers: headers,
                                                body: body(["text": "rm -rf ~", "id": UUID().uuidString]))
            #expect(sent.status == .forbidden)
            headers[.origin] = nil
            #expect(try await client.execute(uri: "/api/sign-out", method: .post, headers: headers).status == .forbidden)
        }
        #expect(!f.daemon.questions.contains { $0["send"] != nil })
    }

    @Test func theOwnerReadsAndSends() async throws {
        let f = try Fixture()
        try await f.app.test(.router) { client in
            let headers = try await signedIn(client, f.store)
            let chat = object(try await client.execute(uri: "/api/chat", method: .get, headers: headers))
            let rows = chat["messages"] as! [[String: Any]]
            #expect(rows.map { $0["role"] as! String } == ["owner", "owner", "agent"])
            // The owner's rows carry the id the page sent them with; the agent's carry none.
            #expect(rows.map { $0["sent"] as? String } == ["a", "2b3c0000-0000-4000-8000-00000000000d", nil])
            #expect(chat["name"] as? String == "Mochi")
            #expect(chat["card"] == nil)

            let id = UUID().uuidString
            let sent = try await client.execute(uri: "/api/messages", method: .post, headers: headers, body: body(["text": "  hi  ", "id": id]))
            #expect(sent.status == .ok)
            let send = f.daemon.questions.first { $0["send"] != nil }!
            #expect(send["send"] as? String == "6f1d1a9e-0000-4000-8000-000000000001")
            #expect(send["text"] as? String == "hi")
            #expect(send["uuid"] as? String == id.lowercased())

            let empty = try await client.execute(uri: "/api/messages", method: .post, headers: headers, body: body(["text": " ", "id": id]))
            #expect(empty.status == .badRequest)

            #expect(try await client.execute(uri: "/api/sign-out", method: .post, headers: headers).status == .ok)
            #expect(try await client.execute(uri: "/api/chat", method: .get, headers: headers).status == .unauthorized)
        }
    }

    @Test func readingRenewsTheCookie() async throws {
        let f = try Fixture()
        try await f.app.test(.router) { client in
            let headers = try await signedIn(client, f.store)
            let read = try await client.execute(uri: "/api/chat", method: .get, headers: headers)
            let cookie = read.headers[.setCookie] ?? ""
            #expect(cookie.hasPrefix("session=") && cookie.contains("Max-Age=2592000") && cookie.contains("HttpOnly"))
            #expect(cookie.split(separator: ";").first == headers[.cookie].map { Substring($0) })
        }
    }

    @Test func aQuestionBecomesACard() async throws {
        let pane: [String: Any] = ["waiting": true, "mark": "m1", "text": "…", "form": ["questions": [
            ["question": "Which color?", "header": "Color", "multiSelect": false,
             "options": [["label": "Red", "description": "warm"], ["label": "Blue"]]],
        ]]]
        let f = try Fixture(waiting: true, pane: pane)
        try await f.app.test(.router) { client in
            let headers = try await signedIn(client, f.store)
            let card = object(try await client.execute(uri: "/api/chat", method: .get, headers: headers))["card"] as! [String: Any]
            #expect(card["kind"] as? String == "question")
            #expect(card["seen"] as? String == "m1")
            let question = (card["questions"] as! [[String: Any]])[0]
            #expect((question["options"] as! [[String: Any]]).map { $0["label"] as! String } == ["Red", "Blue"])

            let answered = try await client.execute(uri: "/api/answer", method: .post, headers: headers,
                                                    body: body(["seen": "m1", "answers": ["Blue"]]))
            #expect(answered.status == .ok)
            let answer = f.daemon.questions.first { $0["answer"] != nil }!
            #expect(answer["answers"] as? [String] == ["Blue"])
            #expect(answer["seen"] as? String == "m1")
        }
    }

    @Test func aPermissionBecomesAChoiceCard() async throws {
        let f = try Fixture(waiting: true, pane: ["waiting": true, "mark": "m2", "text": "Run ls?\n❯ 1. Yes\n  2. No"])
        try await f.app.test(.router) { client in
            let headers = try await signedIn(client, f.store)
            let card = object(try await client.execute(uri: "/api/chat", method: .get, headers: headers))["card"] as! [String: Any]
            #expect(card["kind"] as? String == "choice")
            #expect((card["choices"] as! [[String: Any]]).map { $0["key"] as! String } == ["one", "two"])
            let bad = try await client.execute(uri: "/api/press", method: .post, headers: headers, body: body(["seen": "m2", "key": "enter"]))
            #expect(bad.status == .badRequest)
            let pressed = try await client.execute(uri: "/api/press", method: .post, headers: headers, body: body(["seen": "m2", "key": "two"]))
            #expect(pressed.status == .ok)
        }
    }

    @Test func aSecretFormStaysOnTheHost() async throws {
        let f = try Fixture(waiting: true, pane: ["waiting": true, "mark": "m3", "text": "", "form": ["secret": "GitHub token", "fields": ["token"]]])
        try await f.app.test(.router) { client in
            let headers = try await signedIn(client, f.store)
            let card = object(try await client.execute(uri: "/api/chat", method: .get, headers: headers))["card"] as! [String: Any]
            #expect(card["kind"] as? String == "terminal")
        }
    }

    @Test func pushTakesOnlyARealSubscription() async throws {
        let f = try Fixture()
        try await f.app.test(.router) { client in
            let headers = try await signedIn(client, f.store)
            let key = object(try await client.execute(uri: "/api/push", method: .get, headers: headers))["key"] as! String
            #expect(Base64URL.decode(key)?.count == 65)
            let good: [String: Any] = ["endpoint": "https://web.push.apple.com/abc", "keys": [
                "p256dh": "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4",
                "auth": "BTBZMqHH6r4Tts7J_aSIgg"]]
            #expect(try await client.execute(uri: "/api/push", method: .post, headers: headers, body: body(good)).status == .ok)
            var bad = good
            bad["endpoint"] = "http://169.254.169.254/latest"
            #expect(try await client.execute(uri: "/api/push", method: .post, headers: headers, body: body(bad)).status == .badRequest)
        }
        #expect(await f.store.subscriptions.count == 1)
        #expect(await f.store.origin == "https://chat.example.com")
    }
}

@Suite struct PartsTests {
    @Test func pushDropsAGoneBrowser() async throws {
        let store = try Store(folder: FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)"))
        let keys = WebPush.Subscription.Keys(
            p256dh: "BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4", auth: "BTBZMqHH6r4Tts7J_aSIgg")
        try await store.subscribe(.init(endpoint: "https://a.example/1", keys: keys), origin: "https://chat.example.com")
        try await store.subscribe(.init(endpoint: "https://b.example/2", keys: keys), origin: "https://chat.example.com")
        let seen = Seen()
        let pusher = Pusher(store: store, name: "Mochi") { request in
            await seen.add(request)
            return request.url!.host == "a.example" ? 201 : 410
        }
        #expect(await pusher.push("Done **now**") == 1)
        #expect(await store.subscriptions.map(\.endpoint) == ["https://a.example/1"])
        let request = await seen.requests[0]
        #expect(request.value(forHTTPHeaderField: "Content-Encoding") == "aes128gcm")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("vapid t=") == true)
    }

    @Test func storeKeepsItsKeyAndFilesPrivate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")
        let a = try Store(folder: folder)
        let b = try Store(folder: folder)
        #expect(a.pushKey.rawRepresentation == b.pushKey.rawRepresentation)
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("push-key").path)[.posixPermissions] as! Int
        #expect(mode == 0o600)
    }

    @Test func aSessionEndsAfter30QuietDays() async throws {
        let clock = Clock()
        let store = try Store(folder: FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")) { clock.now }
        let code = await store.newCode()
        let token = try await store.signIn(code: code)!
        #expect(await store.owner(token))
        clock.now += 29 * 24 * 3600
        #expect(await store.owner(token))
        clock.now += 29 * 24 * 3600
        #expect(await store.owner(token))
        clock.now += 31 * 24 * 3600
        #expect(await !store.owner(token))
        #expect(await !store.owner("guess"))
    }

    @Test func aCodeExpires() async throws {
        let clock = Clock()
        let store = try Store(folder: FileManager.default.temporaryDirectory.appendingPathComponent("web-\(UUID().uuidString)")) { clock.now }
        let code = await store.newCode()
        clock.now += 11 * 60
        #expect(try await store.signIn(code: code) == nil)
    }

    @Test func watchPushesTurnsAndQuestions() {
        #expect(Watch.push(for: ["type": "agent_home_said", "text": "All done."]) == "All done.")
        #expect(Watch.push(for: ["type": "agent_home_asked", "text": "Which color?"]) == "Which color?")
        #expect(Watch.push(for: ["type": "agent_home_said", "text": "  "]) == nil)
        #expect(Watch.push(for: ["type": "agent_tabs", "tabs": []]) == nil)
    }

    @Test func excerptIsPlain() {
        #expect(Chat.excerpt("**Done.** See [the PR](https://x/1).\n```\ncode\n```") == "Done. See the PR.")
        #expect(Chat.excerpt(String(repeating: "a", count: 300)).count == 180)
    }

    @Test func configReadsDefaultsAndPaths() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("c-\(UUID().uuidString).json")
        try Data(#"{"version":1,"name":"Mochi","owner":{"name":"Alex"}}"#.utf8).write(to: file)
        let config = try WebConfig.read(file.path, environment: ["HOME": "/home/alex", "XDG_RUNTIME_DIR": "/run/user/1000"])
        #expect(config == WebConfig(name: "Mochi", state: "/home/alex/.local/state/agent", socket: "/run/user/1000/agent.sock",
                                    host: "127.0.0.1", port: 8790))
        try Data(#"{"version":1,"name":"Mochi","owner":{"name":"Alex"},"web":{"listen":"[::]:9000"}}"#.utf8).write(to: file)
        let wide = try WebConfig.read(file.path, environment: ["HOME": "/home/alex", "XDG_RUNTIME_DIR": "/run/user/1000"])
        #expect(wide.host == "::" && wide.port == 9000)
        try Data(#"{"version":1,"name":"Mochi","owner":{"name":"Alex"},"web":{"theme":"~/look.json"}}"#.utf8).write(to: file)
        let themed = try WebConfig.read(file.path, environment: ["HOME": "/home/alex", "XDG_RUNTIME_DIR": "/run/user/1000"])
        #expect(themed.theme == "/home/alex/look.json")
    }

    @Test func pageThemeBecomesTokens() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../web/theme.json").standardized
        let theme = try Theme.read(file.path)
        #expect(theme.font == "system" && !theme.webFont)
        #expect(Set(theme.light.keys) == Set(Theme.colors) && Set(theme.dark.keys) == Set(Theme.colors))
        #expect(theme.css.contains("--background: oklch(0.993 0.001 90);"))
        #expect(theme.css.contains("@media (prefers-color-scheme: dark)"))
        #expect(!theme.css.contains("@import"))
        let web = try Theme.parse(Data(##"{"font":"maple-mono","colors":{"light":{"primary":"#123456"}}}"##.utf8))
        #expect(web.webFont && web.css.hasPrefix("@import") && web.css.contains("color-scheme: light;"))
    }

    @Test func themeTakesOnlyColors() {
        for bad in [#"{"colors":{"light":{"background":"red; } body { x: y"}}}"#, #"{"colors":{"light":{"accent":"red"}}}"#,
                    #"{"font":"comic"}"#, #"{"logo":"x.png"}"#, #"{"colors":{"sepia":{}}}"#, "[]"] {
            #expect(throws: Theme.Problem.self) { try Theme.parse(Data(bad.utf8)) }
        }
    }
}

actor Seen {
    var requests: [URLRequest] = []
    func add(_ request: URLRequest) { requests.append(request) }
}

final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}
