import Foundation
import Hummingbird
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The chat page's HTTP server: the page itself, the owner's sign-in, the conversation, and Web Push. It listens on
/// the loopback address by default; HTTPS comes from a proxy in front (`tailscale serve`, Caddy or the host's domain).
public enum Server {
    public struct Settings: Sendable {
        public var host: String
        public var port: Int
        public var name: String
        public var files: String
        public var theme: Theme

        public init(host: String, port: Int, name: String, files: String, theme: Theme) {
            self.host = host
            self.port = port
            self.name = name
            self.files = files
            self.theme = theme
        }
    }

    public static let cookie = "session"

    public static func router(settings: Settings, store: Store, chat: Chat, hub: Hub) -> Router<BasicRequestContext> {
        let router = Router(context: BasicRequestContext.self)
        router.add(middleware: Guard(webFont: settings.theme.webFont))
        router.add(middleware: FileMiddleware(settings.files, cacheControl: .init([
            (MediaType(from: "application/javascript")!, [.noCache]),
            (MediaType(from: "text/html")!, [.noCache]),
            (MediaType(from: "text/css")!, [.noCache]),
        ]), searchForIndexHtml: true))

        // The Home Screen icon carries the agent's name.
        router.get("manifest.webmanifest") { _, _ -> Response in
            let manifest: [String: Any] = [
                "name": settings.name, "short_name": settings.name, "start_url": "/", "scope": "/", "display": "standalone",
                "background_color": settings.theme.light["background"] ?? "#fdfdfc",
                "theme_color": settings.theme.light["background"] ?? "#fdfdfc",
                "icons": [
                    ["src": "/icon-192.png", "sizes": "192x192", "type": "image/png"],
                    ["src": "/icon-512.png", "sizes": "512x512", "type": "image/png"],
                ],
            ]
            var response = reply(200, manifest)
            response.headers[.contentType] = "application/manifest+json"
            return response
        }

        // The theme's colors and font, as the tokens the page's components read.
        router.get("theme.css") { _, _ -> Response in
            var response = Response(status: .ok, body: .init(byteBuffer: .init(string: settings.theme.css)))
            response.headers[.contentType] = "text/css; charset=utf-8"
            response.headers[.cacheControl] = "no-cache"
            return response
        }

        let api = router.group("api")

        api.post("sign-in") { request, _ -> Response in
            let body = try await json(request)
            guard let code = body["code"] as? String, code.count <= 32,
                  let token = try await store.signIn(code: code) else { return reply(401, ["error": "That code is wrong or has expired."]) }
            var response = reply(200, ["name": settings.name])
            response.headers[.setCookie] = session(token)
            return response
        }

        api.post("sign-out") { request, _ -> Response in
            if let token = request.cookies[cookie]?.value { try await store.signOut(token) }
            var response = reply(200, [:])
            response.headers[.setCookie] = "\(cookie)=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Strict"
            return response
        }

        api.get("chat") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            do {
                var state = try await chat.state()
                state["name"] = settings.name
                var response = reply(200, state)
                // Each visit renews the cookie, so a Home Screen app in use stays signed in; the server's idle
                // limit still ends a session left alone.
                if let token = request.cookies[cookie]?.value { response.headers[.setCookie] = session(token) }
                return response
            } catch {
                return reply(503, ["error": "\(settings.name) is not running."])
            }
        }

        api.get("events") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            let stream = await hub.join()
            return Response(
                status: .ok,
                headers: [.contentType: "text/event-stream", .cacheControl: "no-store"],
                body: ResponseBody { writer in
                    try await writer.write(ByteBuffer(string: "retry: 3000\ndata: change\n\n"))
                    for await event in stream {
                        try await writer.write(ByteBuffer(string: "data: \(event)\n\n"))
                    }
                    try await writer.finish(nil)
                })
        }

        api.post("messages") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            let body = try await json(request)
            guard let text = body["text"] as? String, let id = body["id"] as? String, UUID(uuidString: id) != nil else {
                return reply(400, ["error": "A message needs text and an id."])
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 20000 else { return reply(400, ["error": "1 to 20000 characters."]) }
            let sent = (try? await chat.send(trimmed, id: id.lowercased())) ?? false
            await hub.tell("change")
            return sent ? reply(200, ["ok": true]) : reply(503, ["error": "\(settings.name) did not take it. Try again."])
        }

        api.post("answer") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            let body = try await json(request)
            guard let seen = body["seen"] as? String, let answers = body["answers"] as? [String], !answers.isEmpty,
                  answers.count <= 8, answers.allSatisfy({ !$0.isEmpty && $0.count <= 2000 }) else {
                return reply(400, ["error": "Answer each question."])
            }
            let done = (try? await chat.answer(answers, seen: seen)) ?? false
            await hub.tell("change")
            return done ? reply(200, ["ok": true]) : reply(409, ["error": "The question changed. Look again."])
        }

        api.post("press") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            let body = try await json(request)
            let keys = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "escape"]
            guard let seen = body["seen"] as? String, let key = body["key"] as? String, keys.contains(key) else {
                return reply(400, ["error": "Pick a choice."])
            }
            let done = (try? await chat.press(key, seen: seen)) ?? false
            await hub.tell("change")
            return done ? reply(200, ["ok": true]) : reply(409, ["error": "The question changed. Look again."])
        }

        api.get("push") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            return reply(200, ["key": Base64URL.encode(store.pushKey.publicKey.x963Representation)])
        }

        api.post("push") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            let body = try await json(request)
            guard let data = try? JSONSerialization.data(withJSONObject: body),
                  let subscription = try? JSONDecoder().decode(WebPush.Subscription.self, from: data), subscription.valid else {
                return reply(400, ["error": "Not a push subscription."])
            }
            try await store.subscribe(subscription, origin: request.headers[.origin] ?? "")
            return reply(200, ["ok": true])
        }

        api.delete("push") { request, _ -> Response in
            guard await owner(request, store) else { return reply(401, ["error": "Login first."]) }
            let body = try await json(request)
            if let endpoint = body["endpoint"] as? String { try await store.unsubscribe(endpoint: endpoint) }
            return reply(200, ["ok": true])
        }

        return router
    }

    /// The session cookie: set by the server and HttpOnly, so Safari's 7-day cap on cookies that scripts write
    /// does not apply.
    static func session(_ token: String) -> String {
        "\(cookie)=\(token); Path=/; Max-Age=\(Int(Store.idle)); HttpOnly; Secure; SameSite=Strict"
    }

    static func owner(_ request: Request, _ store: Store) async -> Bool {
        await store.owner(request.cookies[cookie]?.value)
    }

    static func json(_ request: Request) async throws -> [String: Any] {
        let buffer = try await request.body.collect(upTo: 64 * 1024)
        let data = Data(buffer.readableBytesView)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static func reply(_ code: Int, _ object: [String: Any]) -> Response {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return Response(
            status: .init(code: code),
            headers: [.contentType: "application/json", .cacheControl: "no-store"],
            body: ResponseBody(byteBuffer: ByteBuffer(bytes: data)))
    }
}

/// Every answer: headers that keep the page in its own origin. Every change: only from the page's own origin.
struct Guard: RouterMiddleware {
    typealias Context = BasicRequestContext
    /// The theme's font comes from ui.zyx.tw.
    var webFont = false

    func handle(_ request: Request, context: Context, next: (Request, Context) async throws -> Response) async throws -> Response {
        if request.method != .get, request.method != .head, !Self.sameOrigin(request) {
            return Server.reply(403, ["error": "Only the chat page may do this."])
        }
        var response = try await next(request, context)
        let fonts = webFont ? " https://ui.zyx.tw" : ""
        response.headers[.init("Content-Security-Policy")!] =
            "default-src 'self'; img-src 'self' data:; style-src 'self'\(fonts); font-src 'self'\(fonts); script-src 'self'; "
            + "connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
        response.headers[.init("X-Content-Type-Options")!] = "nosniff"
        response.headers[.init("Referrer-Policy")!] = "no-referrer"
        return response
    }

    /// The `Origin` a browser sends names the host the request went to: the one the proxy forwards, else `Host`.
    static func sameOrigin(_ request: Request) -> Bool {
        guard let origin = request.headers[.origin], let url = URL(string: origin), let scheme = url.scheme,
              url.host != nil, url.path.isEmpty else { return false }
        let named = origin.dropFirst(scheme.count + 3)
        let target = request.headers[.init("X-Forwarded-Host")!] ?? request.head.authority ?? ""
        return !target.isEmpty && named.lowercased() == target.lowercased()
    }
}

/// The page's open event streams. A change in the conversation tells each to read it again.
public actor Hub {
    private var streams: [UUID: AsyncStream<String>.Continuation] = [:]

    public init() {}

    public func join() -> AsyncStream<String> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(4))
        streams[id] = continuation
        continuation.onTermination = { _ in Task { await self.leave(id) } }
        return stream
    }

    func leave(_ id: UUID) {
        streams[id] = nil
    }

    public func tell(_ event: String) {
        for continuation in streams.values { continuation.yield(event) }
    }

    public var count: Int { streams.count }
}
