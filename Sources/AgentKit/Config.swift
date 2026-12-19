import Foundation

/// The host's one config file, `~/.config/agent/config.json` (schema `schema/config.v1.schema.json`). It holds names,
/// paths and limits, never a credential. `AGENT_CONFIG` names another file, so a check can point at a stand-in.
public struct AgentConfig: Sendable {
    public var name: String
    public var owner: String
    public var github: String?
    public var email: String?
    public var tasks: Tasks?
    public var state: String
    public var memory: String
    public var projects: String
    public var scratch: String
    public var socket: String
    /// Claude Code's permission mode for every conversation: `default` asks the owner before any tool their own
    /// settings do not allow.
    public var permissionMode: String
    /// Claude Code rules the owner allows without asking, added to the host's own. The gates still ask (`Guard`).
    public var allow: [String] = []
    /// Whether the agent may run as a user that can become root (sudo with no password, the docker group). Never root
    /// itself.
    public var privileged: Bool = false
    /// Whether a tab may run Codex instead of Claude Code.
    public var codex: Bool

    public struct Tasks: Sendable {
        public var repos: [String]
        public var label: String
        public var maxTabs: Int
        public var perHour: Int
    }

    /// The permission modes a host may run with: Claude Code's own names.
    public static let modes: Set<String> = ["default", "acceptEdits", "plan", "bypassPermissions"]

    /// The file's path: `AGENT_CONFIG`, else `~/.config/agent/config.json`.
    public static var path: String {
        if let given = ProcessInfo.processInfo.environment["AGENT_CONFIG"], !given.isEmpty { return given }
        return FileManager.default.homeDirectoryForCurrentUser.path + "/.config/agent/config.json"
    }

    /// A path as the file may write it: `~` for the home folder and `$XDG_RUNTIME_DIR`, nothing else.
    public static func expand(_ path: String, home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                              runtime: String? = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"]) -> String {
        var path = path
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        let runtime = runtime.flatMap { $0.isEmpty ? nil : $0 } ?? "/run/user/\(getuid())"
        return path.replacingOccurrences(of: "$XDG_RUNTIME_DIR", with: runtime)
    }

    /// Reads a config from its JSON. Nil, with the reason, when the file breaks a rule the daemon depends on; the
    /// schema checks the rest.
    public static func parse(_ data: Data, home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                             runtime: String? = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"]) -> Result<AgentConfig, ConfigError> {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return .failure(.init("not a JSON object")) }
        guard object["version"] as? Int == 1 else { return .failure(.init("version must be 1")) }
        guard let name = object["name"] as? String, name.wholeMatch(of: /[A-Za-z][A-Za-z0-9-]{0,31}/) != nil
        else { return .failure(.init("name: 1 letter, then up to 31 letters, digits or -")) }
        guard let owner = object["owner"] as? [String: Any], let ownerName = owner["name"] as? String, !ownerName.isEmpty
        else { return .failure(.init("owner.name is required")) }
        let github = owner["github"] as? String
        let email = (object["account"] as? [String: Any])?["email"] as? String
        var tasks: Tasks?
        if let raw = object["tasks"] as? [String: Any] {
            guard let repos = raw["repos"] as? [String], !repos.isEmpty else { return .failure(.init("tasks.repos is required")) }
            guard github != nil else { return .failure(.init("tasks needs owner.github")) }
            tasks = Tasks(repos: repos, label: raw["label"] as? String ?? "agent", maxTabs: raw["maxTabs"] as? Int ?? 3,
                          perHour: raw["perHour"] as? Int ?? 4)
        }
        let paths = object["paths"] as? [String: Any] ?? [:]
        func path(_ key: String, _ fallback: String) -> String { expand(paths[key] as? String ?? fallback, home: home, runtime: runtime) }
        let permissions = object["permissions"] as? [String: Any] ?? [:]
        let mode = permissions["mode"] as? String ?? "default"
        guard modes.contains(mode) else { return .failure(.init("permissions.mode: one of \(modes.sorted().joined(separator: ", "))")) }
        let allow = permissions["allow"] as? [Any] ?? []
        guard allow.allSatisfy({ ($0 as? String).map { !$0.isEmpty } == true }) else {
            return .failure(.init("permissions.allow: a list of Claude Code permission rules"))
        }
        var config = AgentConfig(name: name, owner: ownerName, github: github, email: email, tasks: tasks,
                                    state: path("state", "~/.local/state/agent"), memory: path("memory", "~/.local/share/agent/memory"),
                                    projects: path("projects", "~/src"), scratch: path("scratch", "~/.cache/agent/scratch"),
                                    socket: path("socket", "$XDG_RUNTIME_DIR/agent.sock"), permissionMode: mode,
                                    codex: object["codex"] as? Bool ?? false)
        config.allow = allow.compactMap { $0 as? String }
        config.privileged = permissions["privileged"] as? Bool ?? false
        return .success(config)
    }

    /// The config this process runs with, read once. A daemon with no valid file cannot know whose it is: it stops.
    public static let current: AgentConfig = {
        guard let data = FileManager.default.contents(atPath: path) else {
            FileHandle.standardError.write(Data("config: \(path) is missing; see docs/config.md\n".utf8))
            exit(78)
        }
        switch parse(data) {
        case .success(let config): return config
        case .failure(let error):
            FileHandle.standardError.write(Data("config: \(path): \(error.reason)\n".utf8))
            exit(78)
        }
    }()
}

public struct ConfigError: Error, Equatable, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

/// The Claude Code version this release is tested with. The daemon starts no conversation under another one, since
/// the tab bridge reads Claude Code's screen and a new version may draw it differently. Change it only together with
/// a green screen canary (`scripts/canary.sh`).
public enum ClaudePin {
    public static let version = "2.1.353"

    /// The version `claude --version` prints, as `2.1.353 (Claude Code)`.
    public static func parse(_ output: String) -> String? {
        output.split(whereSeparator: \.isWhitespace).first.map(String.init).flatMap { $0.wholeMatch(of: /\d+\.\d+\.\d+/) != nil ? $0 : nil }
    }
}
