import Foundation

/// What the chat page reads from the config file (`docs/config.md`).
public struct WebConfig: Sendable, Equatable {
    public var name: String
    public var state: String
    public var socket: String
    public var host: String
    public var port: Int
    /// The theme file (`web.theme`); nil keeps the page's own `theme.json`.
    public var theme: String?

    public static let defaultListen = "127.0.0.1:8790"

    /// Reads `file`; nil with the reason when it cannot.
    public static func read(_ file: String, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> WebConfig {
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let name = object["name"] as? String
        else { throw Problem.notConfig(file) }
        let paths = object["paths"] as? [String: Any] ?? [:]
        let web = object["web"] as? [String: Any] ?? [:]
        let listen = web["listen"] as? String ?? defaultListen
        guard let colon = listen.lastIndex(of: ":"), let port = Int(listen[listen.index(after: colon)...]), (1...65535).contains(port)
        else { throw Problem.badListen(listen) }
        let host = String(listen[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return WebConfig(
            name: name,
            state: expand(paths["state"] as? String ?? "~/.local/state/agent", environment),
            socket: expand(paths["socket"] as? String ?? "$XDG_RUNTIME_DIR/agent.sock", environment),
            host: host, port: port,
            theme: (web["theme"] as? String).map { expand($0, environment) })
    }

    /// `~` at the start and `$XDG_RUNTIME_DIR`, nothing else (`docs/config.md`).
    static func expand(_ path: String, _ environment: [String: String]) -> String {
        var path = path
        if path == "~" || path.hasPrefix("~/") { path = (environment["HOME"] ?? NSHomeDirectory()) + path.dropFirst() }
        let runtime = environment["XDG_RUNTIME_DIR"] ?? "/run/user/\(getuid())"
        return path.replacingOccurrences(of: "$XDG_RUNTIME_DIR", with: runtime)
    }

    public enum Problem: Error, CustomStringConvertible {
        case notConfig(String)
        case badListen(String)

        public var description: String {
            switch self {
            case .notConfig(let file): "\(file) is not a config file with a name."
            case .badListen(let listen): "web.listen \"\(listen)\" needs host:port."
            }
        }
    }
}
