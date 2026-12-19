import Foundation

/// A running Claude Code session, as it describes itself in
/// `~/.claude/sessions/<pid>.json`.
public struct Agent: Equatable, Identifiable, Sendable {
    public enum Status: Equatable, Sendable {
        case working
        case idle
        /// Waiting for the person: a question, a dialog, a permission. The
        /// reason is Claude Code's own words, like "input needed".
        case waiting(String?)
        case other(String)

        init(_ raw: String?, waitingFor: String?) {
            switch raw {
            case "busy": self = .working
            case "idle", nil: self = .idle
            case "waiting": self = .waiting(waitingFor)
            case let raw?: self = .other(raw)
            }
        }

        public var label: String {
            switch self {
            case .working: "Working"
            case .idle: "Idle"
            case .waiting(let reason): reason.map(Self.sentence) ?? "Needs you"
            case .other(let raw): Self.sentence(raw)
            }
        }

        public var isWaiting: Bool {
            if case .waiting = self { true } else { false }
        }

        private static func sentence(_ raw: String) -> String {
            raw.prefix(1).uppercased() + raw.dropFirst().replacingOccurrences(of: "_", with: " ")
        }
    }

    public let id: String
    public let pid: Int32
    /// Claude Code's name for it; the island shows the tmux tab title instead
    /// when there is one.
    public var name: String
    public let status: Status
    /// The tmux pane, like `%18`, when the session runs in tmux.
    public let pane: String?
    public let started: Double
    /// The folder it runs in.
    public let cwd: String

    /// The folder the host reads the account in, with a `claude -p` of its own.
    public static let accountFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("agent/account")
    /// Folders where the host runs Claude Code for itself: no one's session is there.
    public static let ownFolders: Set<String> = [accountFolder.path]
    /// When the status last changed, in milliseconds since 1970.
    public let since: Double

    /// Reads one session file; nil when it is not a session.
    public init?(json: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let id = object["sessionId"] as? String,
              let pid = object["pid"] as? Int else { return nil }
        self.id = id
        self.pid = Int32(pid)
        name = object["name"] as? String ?? "Claude Code"
        status = Status(object["status"] as? String, waitingFor: object["waitingFor"] as? String)
        // "0:@18.%18": session, window and pane.
        pane = (object["tmux"] as? String)?.split(separator: ".").last.map(String.init).flatMap {
            $0.hasPrefix("%") ? $0 : nil
        }
        started = object["startedAt"] as? Double ?? 0
        cwd = object["cwd"] as? String ?? ""
        since = object["statusUpdatedAt"] as? Double ?? started
    }

    /// How long the status has held, short: "<1m", "12m", "2h 5m".
    public func elapsed(now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince1970 - since / 1000)) / 60
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    /// The sessions whose process still runs: those waiting for the person
    /// first, then the rest, oldest first.
    public static func load(
        from directory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/sessions"),
        startOf: (Int32) -> Date? = Agent.processStart,
        hidden: Set<String> = Agent.ownFolders
    ) -> [Agent] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap(Agent.init(json:)) }
            // A folder of the host's own, such as the one the account is read in, holds no one's session.
            // The Mac's disk ignores case, and Claude Code writes the folder as the disk spells it.
            .filter { agent in !hidden.contains { $0.lowercased() == agent.cwd.lowercased() } && agent.runs(startedAt: startOf(agent.pid)) }
            .sorted { ($0.status.isWaiting ? 0 : 1, $0.started) < ($1.status.isWaiting ? 0 : 1, $1.started) }
    }

    public static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    /// Whether this session's own process still runs, given when the process with its pid started. A session file
    /// outlives a crash or a restart, and macOS hands its pid to another process: one that started after the session
    /// wrote its file is not it.
    public func runs(startedAt start: Date?) -> Bool {
        guard let start else { return false }
        return started == 0 || start.timeIntervalSince1970 <= started / 1000 + 5
    }

    /// When the process with this pid started, or nil when none runs.
    public static func processStart(_ pid: Int32) -> Date? {
        #if canImport(Darwin)
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        let time = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
        #else
        // Linux: field 22 of /proc/<pid>/stat is the start in clock ticks after boot; /proc/stat says when boot was.
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
              let close = stat.lastIndex(of: ")") else { return nil }
        let fields = stat[stat.index(after: close)...].split(separator: " ")
        // An exited process its parent has not reaped yet (Z) still has a pid and a start: it runs no session.
        guard fields.count > 19, fields[0] != "Z", fields[0] != "X", let ticks = Double(fields[19]),
              let boot = (try? String(contentsOfFile: "/proc/stat", encoding: .utf8))?
                .split(separator: "\n").first(where: { $0.hasPrefix("btime ") })
                .flatMap({ Double($0.dropFirst(6)) }) else { return nil }
        return Date(timeIntervalSince1970: boot + ticks / Double(sysconf(Int32(_SC_CLK_TCK))))
        #endif
    }

    /// What an agent is doing to the Mac, from the stickd command it sent;
    /// nil for commands that only read, which the island does not show.
    public static func action(_ command: String) -> String? {
        switch command {
        case "click": "Clicking"
        case "move": "Moving the cursor"
        case "scroll": "Scrolling"
        case "key": "Pressing keys"
        case "type", "paste": "Typing"
        case "shot": "Looking at the screen"
        case "snap": "Reading the screen"
        case "focus": "Switching windows"
        case "exec", "invoke", "set": "Using an app"
        default: nil
        }
    }
}
