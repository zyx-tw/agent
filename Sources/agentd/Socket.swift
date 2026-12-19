// The way in for a client of this host: a Unix socket only this user may open. The owner's own computer reaches it
// with `ssh -W <socket> <host>`, so sshd itself carries the connection and nothing of the client's runs here; when the
// client goes, sshd closes the connection and the daemon lets it go. It carries no token, since ssh already said who
// it is.
#if os(Linux)
import Foundation
import Glibc
import AgentHost
import AgentKit

/// `accept` that marks the connection close-on-exec in the same step, so no program this host starts at that
/// moment, such as Claude Code, inherits it. Glibc has it, and keeps it from Swift.
@_silgen_name("accept4")
private func accept4(_ socket: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ size: UnsafeMutablePointer<socklen_t>?,
                     _ flags: Int32) -> Int32

enum Clients {
    /// The most clients held at once; the next ones are dropped.
    static let crowd = 32
    /// The longest line a client may write: a message with pictures in it.
    static let longest = 48 * 1024 * 1024
    /// How long a client may take to say what it came for, and to read a line, in seconds.
    static let patience = (hello: 5, read: 30)

    /// The socket's path: `paths.socket` in the config; `AGENT_SOCKET` for a check.
    static var path: String {
        if let path = ProcessInfo.processInfo.environment["AGENT_SOCKET"], !path.isEmpty { return path }
        return AgentConfig.current.socket
    }

    /// Who is at the other end of a Unix socket, as the kernel says it (`struct ucred`, which Glibc keeps from Swift).
    private struct Peer {
        var pid: pid_t = 0
        var uid: uid_t = .max
        var gid: gid_t = .max
    }

    private static let held = NSLock()
    nonisolated(unsafe) private static var live = 0

    private static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func wait(_ socket: Int32, _ option: Int32, seconds: Int) {
        var time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, option, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Writes all of `data`, and says whether it went.
    @discardableResult
    private static func write(_ socket: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = send(socket, raw.baseAddress! + sent, raw.count - sent, Int32(MSG_NOSIGNAL))
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    // MARK: The host's side

    /// Listens on the socket, on a thread of its own. The folder and the socket are closed to other users, and a
    /// caller that is another user is dropped all the same.
    @discardableResult
    static func serve() -> Bool {
        let path = path
        let folder = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        // The folder itself, not what a link there points at.
        guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, var address = address(path) else {
            say("socket: \(folder) is not a folder of this user's alone"); return false
        }
        // A socket left by the host that ran before: nothing else is removed, and one that still answers is not.
        if lstat(path, &info) == 0 {
            let probe = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
            let live = probe >= 0 && withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            } == 0
            if probe >= 0 { close(probe) }
            guard !live else { say("socket: \(path) answers already"); return false }
            guard info.st_mode & S_IFMT == S_IFSOCK, unlink(path) == 0 else { say("socket: \(path) is in the way"); return false }
        }
        let socket = Glibc.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue) | Int32(SOCK_CLOEXEC.rawValue), 0)
        guard socket >= 0 else { say("socket: no socket"); return false }
        // Closed from the moment it exists: the mode is set by the mask, not after the bind.
        let before = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        umask(before)
        guard bound == 0, listen(socket, 8) == 0 else { close(socket); say("socket: cannot listen on \(path)"); return false }
        say("socket: listening on \(path)")
        Thread.detachNewThread {
            while true {
                let connection = accept4(socket, nil, nil, Int32(SOCK_CLOEXEC.rawValue))
                if connection < 0 {
                    if [EINTR, ECONNABORTED, EAGAIN, EMFILE, ENFILE, ENOBUFS, ENOMEM].contains(errno) { usleep(100_000); continue }
                    // The socket broke: the host stops, and systemd starts it again with a new one.
                    say("socket: stopped listening: \(String(cString: strerror(errno)))")
                    exit(1)
                }
                var peer = Peer()
                var size = socklen_t(MemoryLayout<Peer>.size)
                held.lock()
                let room = live < crowd
                if room { live += 1 }
                held.unlock()
                guard room, getsockopt(connection, SOL_SOCKET, SO_PEERCRED, &peer, &size) == 0,
                      size == socklen_t(MemoryLayout<Peer>.size), peer.uid == getuid() else {
                    if room { held.lock(); live -= 1; held.unlock() }
                    close(connection)
                    continue
                }
                Thread.detachNewThread {
                    take(connection)
                    held.lock(); live -= 1; held.unlock()
                }
            }
        }
        return true
    }

    /// What a connection has sent, a line at a time. One reader serves a connection from its first line to its
    /// last: what came in the same read as a line waits here for the next call.
    private struct Reader {
        let connection: Int32
        private var held = [UInt8]()
        /// Where the next line starts, and how far the bytes after it were searched for its end.
        private var start = 0
        private var searched = 0

        init(_ connection: Int32) { self.connection = connection }

        /// The next line that is not empty; nil when the connection ended, timed out, or a line ran past `longest`.
        mutating func next() -> Data? {
            var piece = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                // Each byte is searched once, however many reads a long line takes.
                if let end = held[searched...].firstIndex(of: 0x0A) {
                    let line = Data(held[start..<end])
                    start = end + 1
                    searched = start
                    if !line.isEmpty { return line }
                    continue
                }
                searched = held.count
                if start > 0 {
                    held.removeFirst(start)
                    searched -= start
                    start = 0
                }
                guard held.count <= Clients.longest else { return nil }
                let n = recv(connection, &piece, piece.count, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil }
                held.append(contentsOf: piece[0..<n])
            }
        }
    }

    /// The process at the other end of a connection, as the kernel says; 0 when unknown.
    private static func peer(_ connection: Int32) -> Int32 {
        var credentials: (pid: Int32, uid: UInt32, gid: UInt32) = (0, 0, 0)
        var size = socklen_t(MemoryLayout.size(ofValue: credentials))
        return getsockopt(connection, SOL_SOCKET, SO_PEERCRED, &credentials, &size) == 0 ? credentials.pid : 0
    }

    /// Whether the person is at the other end: sshd's session carrying the Mac's `ssh -W` (`SocketPeer.viaSSH`), or
    /// the chat page that systemd runs, which signs the owner in itself (`SocketPeer.chatPage`). For a
    /// check, `AGENT_PERSON_NAME` names a process name that counts as the person too.
    private static func person(_ connection: Int32) -> Bool {
        let pid = peer(connection)
        if SocketPeer.viaSSH(pid) || SocketPeer.chatPage(pid) { return true }
        let env = ProcessInfo.processInfo.environment
        // Checks only: their agentd has a socket of its own (`AGENT_SOCKET`); the service's never honors it.
        if env["AGENT_SOCKET"]?.isEmpty == false, let name = env["AGENT_PERSON_NAME"], !name.isEmpty { return SocketPeer.name(pid) == name }
        return false
    }

    /// One client: it says what it came for on its first line, then the host answers it.
    ///
    /// - `{"watch": true}`: the tabs now, as `agent_tabs`, and again on each change, until the client leaves.
    /// - `{"attach": "<id>"}`: the conversation of an open tab, its lines both ways, until the client leaves or the
    ///   tab closes.
    /// - `{"create": true}`, `{"open": "<id>"}`, `{"close": "<id>"}`, `{"rewind": "<id>", "at": "<record id>"}`,
    ///   `{"move": "<id>", "to": <place>}`:
    ///   one answer, `{"id": …}` or `{"ok": …}`. `create` with `"engine": "codex"` opens a Codex tab.
    /// - `{"home": true}`: the home conversation with its tab open, as a list of that one session; a client asks
    ///   the same with `GET /home`.
    /// - `{"whoami": true}`: the conversation the caller's process runs in, by its id now: `{"id": "<id>" | null,
    ///   "home": <bool>}`.
    /// - `{"history": true}`: the latest conversations with no tab, as `{"sessions": […]}`.
    /// - `{"messages": "<id>"}`: the end of a conversation, read here so only its words cross the network, as
    ///   `{"messages": […], "uuids": […]}`; `uuids` are every record in that stretch, so a live line is not shown twice.
    /// - `{"image": "<id>", "row": "<row>"}`: one picture of it, as `{"data": "<base64>"}`.
    /// - `{"notify_home": "<words>", "from": "<who>"}`: tells the home conversation something as agentd, not as the
    ///   person (the foreman's notices): `{"ok": …}`, false when it did not reach Claude Code (a question waits).
    ///   The turn it begins shows the person nothing but the agent's texts.
    /// - `{"report": "<words>"}`: `agent report` from a work tab, told to home as from the tab the caller runs in:
    ///   `{"ok": …, "queued": …, "tab": "<id>" | null}`.
    /// - `{"notify_home": "<head with {n}>", "from": "<who>", "gather": "<kind>", "items": ["<id>", …]}`: the same
    ///   for items of one kind. While home is busy they gather into one message with each item once, sent when home
    ///   is idle; `{"ok": true, "queued": true}` when gathered.
    /// - `{"models": true}`: each open conversation's wanted model, the one it runs now (a fallback while the
    ///   wanted one is out of credits) and its effort, and the default: `{"tabs": […], "default": {…}}`.
    /// - `{"models": {"model": "<name>", "effort": "<level>", "fallback": "<name>", "default": true}}`: puts every
    ///   open conversation on that model and effort, each key optional; `default` makes a new home conversation
    ///   start with them too, `fallback` names where a conversation goes when its model's credits run out, and
    ///   `retry` how many seconds later its next message tries the wanted model again. `{"ok": {"<id>": true, …}}`.
    /// - `{"screen": "<id>"}`, `{"answer": "<id>", "seen": …, "answers": […]}`, `{"press": "<id>", "key": …}`: the
    ///   question a conversation waits on, and the owner's answer to it.
    /// - `{"send": "<id>", "text": "<words>", "uuid": "<client id>"}`: the owner's message from the chat page,
    ///   `{"ok": …}`. Only the owner may send this way (`person`).
    ///
    /// A watcher also hears `{"type": "agent_home_said", "text": …}` when a home turn ends with words, and
    /// `{"type": "agent_home_asked", "text": …}` when home starts to wait on a question: the chat page pushes them.
    private static func take(_ connection: Int32) {
        defer { close(connection) }
        wait(connection, SO_RCVTIMEO, seconds: patience.hello)
        wait(connection, SO_SNDTIMEO, seconds: patience.read)
        var reader = Reader(connection)
        guard let first = reader.next(), let hello = (try? JSONSerialization.jsonObject(with: first)) as? [String: Any]
        else { return }
        let sessions = Headless.shared
        func answer(_ object: Any) {
            write(connection, ((try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)) + Data([0x0A]))
        }
        if let missing = Gate.missing, !Gate.starts.isDisjoint(with: hello.keys) { return answer(["error": missing]) }
        func encoded(_ list: [RemoteSession]) -> Any {
            (try? JSONEncoder().encode(list)).flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
        }
        if hello["history"] as? Bool == true { return answer(["sessions": encoded(sessions.history())]) }
        if hello["create"] as? Bool == true {
            // With no engine named, or Claude's, the tab is Claude Code's; the answer names any other, so a client knows
            // it was heard.
            let engine = (hello["engine"] as? String).flatMap { $0 == "claude" ? nil : $0 }
            guard engine == nil || engine == Headless.codex else { return answer(["error": "no such engine"]) }
            // Codex tabs are the owner's choice: `"codex": true` in the config.
            guard engine == nil || AgentConfig.current.codex else { return answer(["error": "codex is off in the config"]) }
            guard let id = sessions.create(engine: engine) else { return answer(["error": "not started"]) }
            return answer(engine.map { ["id": id, "engine": $0] } ?? ["id": id])
        }
        if hello["home"] as? Bool == true { return answer(sessions.home().map { encoded([$0]) } ?? ["error": "not started"]) }
        if hello["whoami"] as? Bool == true {
            let pid = peer(connection)
            let mine = pid > 0 ? sessions.conversation(of: pid) : nil
            return answer(["id": (mine?.id as Any?) ?? NSNull(), "home": mine?.home ?? false])
        }
        if let id = hello["open"] as? String { return answer(["ok": sessions.reopen(id)]) }
        if let id = hello["close"] as? String { return answer(["ok": sessions.close(id)]) }
        if let id = hello["move"] as? String, let place = hello["to"] as? Int { return answer(["ok": sessions.move(id, to: place)]) }
        if let id = hello["messages"] as? String {
            guard let file = sessions.transcript(id) else { return answer(["messages": [], "uuids": []]) }
            let data = Transcript.tail(of: file)
            let messages = (try? JSONEncoder().encode(Transcript.messages(jsonl: data, limit: 400)))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? []
            let uuids = Set(String(decoding: data, as: UTF8.self).matches(of: /"uuid":"([0-9a-f-]{36})"/).map { String($0.1) })
            // The id each of them was sent with, where Claude Code keeps it under another: a client finds its own by it.
            let sent = sessions.sentAs().filter { uuids.contains($0.key) }
            return answer(["messages": messages, "uuids": Array(uuids), "sent": sent])
        }
        if let id = hello["image"] as? String, let row = hello["row"] as? String {
            guard let file = sessions.transcript(id),
                  let picture = Transcript.image(jsonl: Transcript.tail(of: file, bytes: 64 * 1024 * 1024), row: row)
            else { return answer(["error": "missing"]) }
            return answer(["data": picture.data.base64EncodedString()])
        }
        if hello["models"] as? Bool == true { return answer(sessions.models()) }
        if let wanted = hello["models"] as? [String: Any] {
            return answer(["ok": sessions.setAll(model: wanted["model"] as? String, effort: wanted["effort"] as? String,
                                                 fallback: wanted["fallback"] as? String,
                                                 retry: (wanted["retry"] as? NSNumber)?.doubleValue,
                                                 asDefault: wanted["default"] as? Bool == true)])
        }
        // A tab is named by agentd, whatever it calls itself; a program of no tab (the triggers) names itself.
        let caller = peer(connection)
        let callerTab = caller > 0 ? sessions.tab(of: caller) : nil
        let tabName = callerTab.map { Headless.tabName($0.name, $0.id) }
        if let words = hello["notify_home"] as? String, let key = hello["gather"] as? String,
           let items = hello["items"] as? [String] {
            // A tab gathers under a key of its own: it cannot join, or rename, what a trigger gathered.
            switch sessions.notifyHome(words, from: tabName ?? hello["from"] as? String ?? "daemon",
                                       gather: callerTab.map { "\(key)@\($0.id)" } ?? key, items: items) {
            case .sent: return answer(["ok": true])
            case .queued: return answer(["ok": true, "queued": true])
            case .failed: return answer(["ok": false])
            }
        }
        if let words = hello["report"] as? String {
            // `agent report` from a work tab: home hears it named by the tab the caller runs in, as the kernel says.
            let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 4000 else { return answer(["ok": false, "error": "1 to 4000 characters"]) }
            let pid = peer(connection)
            let tab = pid > 0 ? sessions.tab(of: pid) : nil
            let from = tab.map { Headless.tabName($0.name, $0.id) } ?? "agent report (a program of no tab)"
            say("report: \(tab.map { "tab=\($0.id)" } ?? "no tab") to home")
            switch sessions.notifyHome(trimmed, from: from) {
            case .sent: return answer(["ok": true, "tab": (tab?.id as Any?) ?? NSNull()])
            case .queued: return answer(["ok": true, "queued": true, "tab": (tab?.id as Any?) ?? NSNull()])
            case .failed: return answer(["ok": false])
            }
        }
        if let words = hello["notify_home"] as? String {
            // Held for later is taken too: home hears it once nothing waits on the person there. A tab is named by
            // agentd, whatever it calls itself.
            let from = tabName ?? hello["from"] as? String ?? "daemon"
            switch sessions.notifyHome(words, from: from) {
            case .sent: return answer(["ok": true])
            case .queued: return answer(["ok": true, "queued": true])
            case .failed: return answer(["ok": false])
            }
        }
        // The question a conversation waits on, and its answer: the same as a client's `GET /screen` and
        // `POST /answer`, for a check on this machine.
        if let id = hello["screen"] as? String {
            return answer(sessions.screen(id).flatMap { try? JSONEncoder().encode($0) }
                .flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? ["error": "missing"])
        }
        if let id = hello["answer"] as? String {
            // An answer to the person's question is the person's: a program here gives none (an attached one cannot
            // either, `Headless.heard`).
            guard person(connection) else {
                say("answer tab=\(id) refused: \(sessions.sender(of: peer(connection))) is not the person")
                return answer(["ok": false])
            }
            guard let seen = hello["seen"] as? String, let words = hello["answers"] as? [String] else { return answer(["ok": false]) }
            return answer(["ok": sessions.answer(RemoteAnswer(seen: seen, answers: words), in: id)])
        }
        if let id = hello["press"] as? String {
            // Declining a form is the person's too: the Mac's Skip on a form for secrets comes this way.
            guard person(connection) else {
                say("press tab=\(id) refused: \(sessions.sender(of: peer(connection))) is not the person")
                return answer(["ok": false])
            }
            guard let key = (hello["key"] as? String).flatMap(RemoteKey.init(rawValue:)) else { return answer(["ok": false]) }
            return answer(["ok": sessions.press(RemotePress(key: key, seen: hello["seen"] as? String, dialog: true), in: id)])
        }
        if let id = hello["send"] as? String {
            // The person's words from the chat page, which signed them in: one message, no stream to hold.
            guard person(connection) else {
                say("send tab=\(id) refused: \(sessions.sender(of: peer(connection))) is not the person")
                return answer(["ok": false])
            }
            guard let text = hello["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.count <= 20000 else { return answer(["ok": false, "error": "1 to 20000 characters"]) }
            let uuid = (hello["uuid"] as? String).flatMap { UUID(uuidString: $0) != nil ? $0.lowercased() : nil }
            return answer(["ok": sessions.send(text, to: id, uuid: uuid)])
        }
        if let id = hello["rewind"] as? String { return answer(["ok": sessions.rewind(id, to: hello["at"] as? String ?? "")]) }
        let out: @Sendable (Data) -> Bool = { write(connection, $0) }
        let shut: @Sendable () -> Void = { shutdown(connection, Int32(SHUT_RDWR)) }
        let client: Headless.Client
        if hello["watch"] as? Bool == true {
            client = sessions.watch(out: out, shut: shut)
        } else if let id = hello["attach"] as? String,
                  let attached = sessions.attach(id, out: out, shut: shut, sender: person(connection) ? nil : sessions.sender(of: peer(connection))) {
            client = attached
        } else {
            return answer(["type": "agent_detached", "reason": "missing"])
        }
        // Followed for as long as it takes.
        wait(connection, SO_RCVTIMEO, seconds: 0)
        // What a client wrote before it was let go is not taken after. A watcher has nothing to say: its lines are
        // read only to learn when it leaves.
        while !client.left, let line = reader.next() {
            if !client.session.isEmpty { sessions.heard(line, from: client) }
        }
        // The client left, or was let go: the conversation goes on without it.
        sessions.detach(client)
        client.drain()
    }
}
#endif
