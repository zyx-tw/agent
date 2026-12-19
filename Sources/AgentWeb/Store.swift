import Crypto
import Foundation

/// What the chat page keeps on the host, in one folder only its owner can read: the sign-in code, the browsers that
/// signed in, their push subscriptions and the host's push key. Nothing here is a Claude credential.
public actor Store {
    /// How long a sign-in code works.
    public static let codeLife: TimeInterval = 10 * 60
    /// Wrong codes before the code stops working.
    public static let codeTries = 5
    /// A browser that has not opened the page for this long signs in again.
    public static let idle: TimeInterval = 30 * 24 * 3600

    struct Code: Codable {
        var hash: String
        var expires: Date
        var tries: Int
    }

    struct Session: Codable {
        var created: Date
        var seen: Date
    }

    struct Saved: Codable {
        var sessions: [String: Session] = [:]
        var subscriptions: [WebPush.Subscription] = []
        /// The page's own address, which every push names as its sender.
        var origin: String?
    }

    let folder: URL
    let now: @Sendable () -> Date
    private var saved = Saved()

    /// The push key: made on first use, then kept.
    public nonisolated let pushKey: P256.Signing.PrivateKey

    public init(folder: URL, now: @escaping @Sendable () -> Date = Date.init) throws {
        self.folder = folder
        self.now = now
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let keyFile = folder.appendingPathComponent("push-key")
        if let raw = try? Data(contentsOf: keyFile), let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            pushKey = key
        } else {
            pushKey = P256.Signing.PrivateKey()
            try Self.write(pushKey.rawRepresentation, to: keyFile)
        }
        if let data = try? Data(contentsOf: folder.appendingPathComponent("state.json")),
           let state = try? Self.decoder.decode(Saved.self, from: data) {
            saved = state
        }
    }

    // MARK: Sign-in

    /// A new sign-in code, shown once to the owner on the host. It replaces any code made before.
    public func newCode() throws -> String {
        let letters = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
        var generator = SystemRandomNumberGenerator()
        let raw = String((0..<8).map { _ in letters.randomElement(using: &generator)! })
        let code = Code(hash: Self.hash(raw), expires: now().addingTimeInterval(Self.codeLife), tries: 0)
        try Self.write(try Self.encoder.encode(code), to: folder.appendingPathComponent("code.json"))
        return raw.prefix(4) + "-" + raw.suffix(4)
    }

    /// A session token for a browser that typed the right code, or nil. A right code works once; a wrong one counts.
    public func signIn(code typed: String) throws -> String? {
        let file = folder.appendingPathComponent("code.json")
        guard let data = try? Data(contentsOf: file), var code = try? Self.decoder.decode(Code.self, from: data) else { return nil }
        guard code.expires > now(), code.tries < Self.codeTries else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        let cleaned = typed.uppercased().filter { $0.isLetter || $0.isNumber }
        guard Self.same(Self.hash(cleaned), code.hash) else {
            code.tries += 1
            try Self.write(try Self.encoder.encode(code), to: file)
            return nil
        }
        try? FileManager.default.removeItem(at: file)
        let token = Base64URL.encode(WebPush.random(32))
        saved.sessions[Self.hash(token)] = Session(created: now(), seen: now())
        try save()
        return token
    }

    /// Whether `token` belongs to a browser that signed in and opened the page in the last 30 days.
    public func owner(_ token: String?) -> Bool {
        guard let token, !token.isEmpty else { return false }
        let key = Self.hash(token)
        guard var session = saved.sessions[key] else { return false }
        guard now().timeIntervalSince(session.seen) < Self.idle else {
            saved.sessions[key] = nil
            try? save()
            return false
        }
        // Written at most once an hour: every request reads this.
        if now().timeIntervalSince(session.seen) > 3600 {
            session.seen = now()
            saved.sessions[key] = session
            try? save()
        }
        return true
    }

    public func signOut(_ token: String) throws {
        saved.sessions[Self.hash(token)] = nil
        try save()
    }

    /// Signs out every browser and drops every push subscription.
    public func signOutAll() throws {
        saved = Saved()
        try save()
    }

    public var sessionCount: Int { saved.sessions.count }

    // MARK: Push

    public var subscriptions: [WebPush.Subscription] { saved.subscriptions }

    public var origin: String? { saved.origin }

    public func subscribe(_ subscription: WebPush.Subscription, origin: String) throws {
        if origin.hasPrefix("https://") { saved.origin = origin }
        saved.subscriptions.removeAll { $0.endpoint == subscription.endpoint }
        saved.subscriptions.append(subscription)
        // A few browsers at most: one owner.
        if saved.subscriptions.count > 10 { saved.subscriptions.removeFirst(saved.subscriptions.count - 10) }
        try save()
    }

    public func unsubscribe(endpoint: String) throws {
        saved.subscriptions.removeAll { $0.endpoint == endpoint }
        try save()
    }

    // MARK: Files

    private func save() throws {
        try Self.write(try Self.encoder.encode(saved), to: folder.appendingPathComponent("state.json"))
    }

    /// Written whole, readable by the owner only.
    static func write(_ data: Data, to url: URL) throws {
        let temp = url.appendingPathExtension("new")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Compares in the same time whatever the text.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
