import Foundation
import AgentKit

/// Who is at the other end of agentd's socket: the person, or a program on this host.
///
/// The person reaches the socket from their Mac through `ssh -W`, so the process at the other end is sshd's own
/// session process for this user, whose parent is sshd's process for that connection, run by root. A program on
/// this host (a tab's tool, a script) is none of that: it may name itself `sshd-session`, but it cannot make root
/// its parent. the host cannot ssh into itself (its own key is not authorized and passwords are off), so a session of
/// sshd is always a connection from another machine; agentd warns at start when that stops being so
/// (`SocketPeer.selfAuthorized`).
public enum SocketPeer {
    /// Whether process `pid` is sshd's session process for this user: its parent is an sshd process of root's.
    public static func viaSSH(_ pid: Int32, proc: String = "/proc") -> Bool {
        guard pid > 1, let mine = status(read("\(proc)/\(pid)/status")), mine.ppid > 1,
              let parent = status(read("\(proc)/\(mine.ppid)/status")) else { return false }
        return parent.uid == 0 && parent.name.hasPrefix("sshd")
    }

    /// Whether process `pid` is the chat page that systemd runs for this user: the `agent-web` binary beside this
    /// one, run by this user, in the cgroup of `agent-web.service`. A tab may start that binary too, but never in
    /// that unit's cgroup. The page signs the owner in with a code that only an ssh session can make
    /// (`underSSH`), and passes on only what a signed-in browser sends.
    public static func chatPage(_ pid: Int32, proc: String = "/proc", binary: String? = nil, uid: UInt32 = getuid()) -> Bool {
        guard pid > 1, let mine = status(read("\(proc)/\(pid)/status")), mine.uid == uid else { return false }
        let wanted = binary ?? URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
            .deletingLastPathComponent().appendingPathComponent("agent-web").path
        guard let exe = try? FileManager.default.destinationOfSymbolicLink(atPath: "\(proc)/\(pid)/exe"), exe == wanted,
              let group = read("\(proc)/\(pid)/cgroup") else { return false }
        // The right binary with code loaded into it is not the chat page: no preload, no other libraries.
        let environment = (try? Data(contentsOf: URL(fileURLWithPath: "\(proc)/\(pid)/environ"))) ?? Data()
        let names = environment.split(separator: 0).map { String(decoding: $0.prefix { $0 != UInt8(ascii: "=") }, as: UTF8.self) }
        guard !names.contains(where: { $0.hasPrefix("LD_") }) else { return false }
        // cgroup v2: one line, `0::/user.slice/…/agent-web.service`.
        return group.split(separator: "\n").contains { line in
            line.hasPrefix("0::") && line.split(separator: "/").last == "agent-web.service"
        }
    }

    /// Whether process `pid` runs in an ssh session of this user: it or a process above it is sshd's session
    /// process (`viaSSH`). A tab's processes descend from agentd, never from sshd, and none can move under it.
    public static func underSSH(_ pid: Int32, proc: String = "/proc") -> Bool {
        var current = pid
        for _ in 0..<64 {
            guard current > 1 else { return false }
            if viaSSH(current, proc: proc) { return true }
            guard let next = status(read("\(proc)/\(current)/status"))?.ppid else { return false }
            current = next
        }
        return false
    }

    /// A `/proc/<pid>/status`'s name, parent and real uid.
    static func status(_ text: String?) -> (name: String, ppid: Int32, uid: UInt32)? {
        guard let text else { return nil }
        var name: String?, ppid: Int32?, uid: UInt32?
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "Name": name = parts[1]
            case "PPid": ppid = Int32(parts[1])
            case "Uid": uid = parts[1].split(whereSeparator: { $0 == "\t" || $0 == " " }).first.flatMap { UInt32($0) }
            default: break
            }
        }
        guard let name, let ppid, let uid else { return nil }
        return (name, ppid, uid)
    }

    /// The name a process gives itself, for a log line only: it proves nothing.
    public static func name(_ pid: Int32, proc: String = "/proc") -> String {
        status(read("\(proc)/\(pid)/status"))?.name ?? "?"
    }

    private static func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    /// Whether this user's own public key may log in as this user: then a program here could reach the socket
    /// through sshd and pass for the person.
    public static func selfAuthorized(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let ssh = home.appendingPathComponent(".ssh")
        guard let authorized = try? String(contentsOf: ssh.appendingPathComponent("authorized_keys"), encoding: .utf8),
              let files = try? FileManager.default.contentsOfDirectory(atPath: ssh.path) else { return false }
        let keys = authorized.split(separator: Character("\n")).compactMap { (line: Substring) -> String? in
            line.split(separator: Character(" ")).first(where: { $0.count > 40 }).map(String.init)
        }
        return files.filter { $0.hasSuffix(".pub") }.contains { file in
            guard let pub = try? String(contentsOf: ssh.appendingPathComponent(file), encoding: .utf8),
                  let key = pub.split(separator: Character(" ")).dropFirst().first else { return false }
            return keys.contains(String(key))
        }
    }

    /// Words from a program, as home and every tab take them: agentd's own wrapper (`Transcript.internal`), naming
    /// the sender agentd found.
    public static func wrap(_ words: String, from sender: String) -> String { Transcript.internal(words, from: sender) }

    /// A user message's content with its words wrapped: a string, or the text of its blocks as one wrapped string.
    /// Pictures and every other block go: shown apart from the words, a picture would pass for the person's.
    /// Nil when it has no words.
    public static func wrapContent(_ content: Any?, from sender: String) -> Any? {
        if let plain = content as? String { return wrap(plain, from: sender) }
        guard let blocks = content as? [[String: Any]] else { return nil }
        let words = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        return words.isEmpty ? nil : wrap(words, from: sender)
    }
}
