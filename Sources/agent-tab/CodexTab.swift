import Foundation
import TabBridge
import AgentHost
import AgentKit

#if os(Linux)

/// A tab whose engine is Codex (`--engine codex`): `codex app-server` on its standard streams where Claude Code has a
/// tmux server and a screen. The link to agentd, the transcript's place and the lines are a Claude Code tab's own. The
/// tab keeps one id for its whole life; the Codex thread behind it is kept beside the sockets, in `<tab>.thread`.
final class CodexTab: @unchecked Sendable {
    private let lock = NSLock()
    private let session: String
    private let rows: String
    private let threadFile: String
    private let pictures: String
    private var reader: Codex.Reader
    private var ready = false
    /// A message is on its way to Codex, its turn not begun yet.
    private var handing = 0
    private var model: String?
    private var effort: String?
    /// The last row's id, which the next names as its parent, and the messages taken already: one comes once.
    private var last: String?
    private var taken: Set<String> = []
    private var images = 0

    private let process = Process()
    private let input = Pipe()
    private let writing = NSLock()
    private var number = 0
    private var waiting: [Int: (done: DispatchSemaphore, answer: [String: Any]?)] = [:]
    /// Messages go to Codex in the order they came; a request from agentd never waits behind one.
    private let messages = DispatchQueue(label: "agent.tab.codex.messages")
    private let requests = DispatchQueue(label: "agent.tab.codex.requests", attributes: .concurrent)

    struct Failed: Error { let why: String }

    init(session: String, projects: String, place: String, pictures: String, model: String?, effort: String?) {
        self.session = session
        self.pictures = pictures
        self.model = model
        self.effort = effort
        rows = "\(projects)/\(session).jsonl"
        threadFile = "\(place)/\(session).thread"
        reader = Codex.Reader(session: session)
        try? FileManager.default.createDirectory(atPath: projects, withIntermediateDirectories: true)
        for line in ((try? Data(contentsOf: URL(fileURLWithPath: rows))) ?? Data()).split(separator: 0x0A) {
            guard let row = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = row["uuid"] as? String else { continue }
            last = id
            if row["typed"] as? Bool == true { taken.insert(id) }
        }
    }

    // MARK: Starting

    /// Starts Codex and its thread, new or resumed. It throws, and the tab ends, when the sandbox is not the one asked
    /// for: no turn ever runs under another.
    func start(note: String?, mcp: String?) throws {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser.path
        let given = ProcessInfo.processInfo.environment
        let shims = home + "/.local/share/agent/codex"
        for folder in [shims, home + "/.cache/codex-tab"] { try files.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        for (name, words) in [("ssh", Codex.ssh), ("scp", Codex.scp)] where (try? String(contentsOfFile: "\(shims)/\(name)", encoding: .utf8)) != words {
            try words.write(toFile: "\(shims)/\(name)", atomically: true, encoding: .utf8)
        }
        for name in ["ssh", "scp"] { chmod("\(shims)/\(name)", 0o755) }
        let paths = Codex.paths(home: home, uid: getuid(), exists: { files.fileExists(atPath: $0) },
                                real: { path in realpath(path, nil).map { defer { free($0) }; return String(cString: $0) } ?? path })
        let program = given["AGENT_CODEX"].flatMap { $0.isEmpty ? nil : $0 } ?? "codex"
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [program] + Codex.arguments(paths: paths, mcp: mcp, tab: session, environment: given)
        process.environment = Codex.environment(given, home: home, shims: shims)
        process.currentDirectoryURL = files.homeDirectoryForCurrentUser
        process.standardInput = input
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        listen(to: output.fileHandleForReading)

        _ = try call("initialize", ["clientInfo": ["name": "agent", "title": "agent", "version": "1"]])
        send(["method": "initialized"])
        // The profile's keys are still beta in Codex: a version that reads them another way must not run a turn.
        let hidden = Codex.hidden(home: home).filter { files.fileExists(atPath: $0) }
        let probe = try call("command/exec", ["command": Codex.probe(hidden), "cwd": "/tmp", "timeoutMs": 20000])
        guard probe["exitCode"] as? Int == 0 else { throw Failed(why: "the sandbox does not hide the credential stores") }

        let src = home + "/src"
        var ask: [String: Any] = ["cwd": files.fileExists(atPath: src) ? src : home, "approvalPolicy": "never",
                                  "developerInstructions": [note, Codex.rules].compactMap { $0 }.joined(separator: "\n\n")]
        if let model { ask["model"] = model }
        let kept = (try? String(contentsOfFile: threadFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let kept, !kept.isEmpty { ask["threadId"] = kept; ask["excludeTurns"] = true }
        let got = try call(ask["threadId"] == nil ? "thread/start" : "thread/resume", ask)
        guard let thread = (got["thread"] as? [String: Any])?["id"] as? String else { throw Failed(why: "Codex gave no thread") }
        let profile = (got["activePermissionProfile"] as? [String: Any])?["id"] as? String
        guard profile == Codex.profile else { throw Failed(why: "Codex runs under the profile \(profile ?? "none"), not \(Codex.profile)") }
        lock.lock()
        reader.thread = thread
        model = got["model"] as? String ?? model
        ready = true
        lock.unlock()
        log("conversation \(session.prefix(8)) is Codex thread \(thread.prefix(8)), \(kept == nil ? "new" : "resumed")")
    }

    /// Ends Codex and all it started.
    func stop() {
        guard process.processIdentifier > 0 else { return }
        let all = Proc.tree(process.processIdentifier)
        for one in all { kill(one, SIGTERM) }
        let alive = { all.filter { kill($0, 0) == 0 && !Proc.zombie($0) } }
        for _ in 0..<30 where !alive().isEmpty { usleep(100_000) }
        for one in alive() { kill(one, SIGKILL) }
    }

    // MARK: Codex's side

    private func send(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(0x0A)
        writing.lock(); defer { writing.unlock() }
        try? input.fileHandleForWriting.write(contentsOf: data)
    }

    /// Asks Codex and waits for its answer. Never called on the thread that reads it.
    private func call(_ method: String, _ params: [String: Any], within seconds: Double = 60) throws -> [String: Any] {
        let done = DispatchSemaphore(value: 0)
        lock.lock(); number += 1; let id = number; waiting[id] = (done, nil); lock.unlock()
        send(["id": id, "method": method, "params": params])
        _ = done.wait(timeout: .now() + seconds)
        lock.lock(); let answer = waiting.removeValue(forKey: id)?.answer; lock.unlock()
        guard let answer else { throw Failed(why: "\(method): no answer") }
        if let error = answer["error"] as? [String: Any] { throw Failed(why: "\(method): \(error["message"] as? String ?? "refused")") }
        return answer["result"] as? [String: Any] ?? [:]
    }

    private func listen(to output: FileHandle) {
        Thread.detachNewThread { [self] in
            var pending = Data()
            while let chunk = output.nextChunk(), !chunk.isEmpty {
                pending.append(chunk)
                while let end = pending.firstIndex(of: 0x0A) {
                    let line = Data(pending[pending.startIndex..<end])
                    pending = Data(pending[pending.index(after: end)...])
                    if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { take(object) }
                }
            }
            // Stopped by this tab's own end: that end says how it went.
            state.lock.lock(); let ending = state.ending; state.lock.unlock()
            if ending { return }
            log("codex app-server ended")
            end(1)
        }
    }

    private func take(_ object: [String: Any]) {
        guard let method = object["method"] as? String else {
            guard let id = object["id"] as? Int else { return }
            lock.lock(); waiting[id]?.answer = object; let done = waiting[id]?.done; lock.unlock()
            done?.signal()
            return
        }
        if let id = object["id"] {
            log("declined \(method)")
            return send(["id": id, "result": Codex.refusal(of: method)])
        }
        lock.lock()
        let all = reader.take(method, object["params"] as? [String: Any] ?? [:])
        let thread = reader.thread
        lock.unlock()
        for said in all {
            switch said {
            case .row(let kind, let content, let more): row(kind, content, more: more)
            case .line(let line): say(line)
            case .began: try? thread.write(toFile: threadFile, atomically: true, encoding: .utf8)
            case .quota: requests.async { self.outOfQuota() }
            }
        }
    }

    /// The turn ran into Codex's limit: when it lifts is asked, then the tab says so, once, and agentd hears it as a
    /// line of its own, never as a Claude account's limit.
    private func outOfQuota() {
        let answer = (try? call("account/rateLimits/read", [:], within: 20)) ?? [:]
        let resets = RemoteLimit.codexLifts(json(answer)) ?? Date().addingTimeInterval(3600)
        let words = Codex.quotaWords(until: Self.clock.string(from: resets))
        log("out of quota until \(Int(resets.timeIntervalSince1970))")
        row("assistant", [["type": "text", "text": words]], more: ["isApiErrorMessage": true, "error": "codex_quota"])
        say(["type": "system", "subtype": "agent_quota", "resets": resets.timeIntervalSince1970, "session_id": session])
        say(Codex.Reader.result(words, failed: true, session: session))
    }

    private static let clock: DateFormatter = {
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = TimeZone(identifier: "Asia/Taipei")
        clock.dateFormat = "MM-dd HH:mm"
        return clock
    }()

    private func json(_ object: [String: Any]) -> JSON? {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { try? JSONDecoder().decode(JSON.self, from: $0) }
    }

    // MARK: The transcript

    /// Writes one row and tells agentd the same. One append a row: agent-tasks appends the tab's name to this file.
    private func row(_ kind: String, _ content: Any, id: String = UUID().uuidString.lowercased(), more: [String: Any] = [:]) {
        lock.lock(); defer { lock.unlock() }
        var message: [String: Any] = ["role": kind, "content": content]
        if kind == "assistant" { message.merge(["id": "msg_" + id.prefix(8), "type": "message", "model": model ?? "codex"]) { $1 } }
        var record: [String: Any] = ["parentUuid": last ?? NSNull(), "isSidechain": false, "type": kind, "message": message, "uuid": id,
                                     "timestamp": Self.stamp.string(from: Date()), "sessionId": session, "cwd": folder, "engine": "codex"]
        record.merge(more) { $1 }
        last = id
        guard let data = try? JSONSerialization.data(withJSONObject: record) else { return }
        let fd = open(rows, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        if fd >= 0 {
            let line = data + Data([0x0A])
            _ = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            close(fd)
        } else { log("the transcript cannot be written: \(errno)") }
        var line: [String: Any] = ["type": kind, "message": message, "uuid": id, "session_id": session, "parent_tool_use_id": NSNull()]
        for key in ["isApiErrorMessage", "error"] { if let value = more[key] { line[key] = value } }
        if more["typed"] != nil { line["isReplay"] = true }
        say(line)
    }

    private static let stamp: ISO8601DateFormatter = {
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return stamp
    }()

    // MARK: agentd's side

    func greeting() -> [Data] {
        lock.lock(); let working = reader.turn != nil || handing > 0, up = ready; lock.unlock()
        let object: [String: Any] = ["type": "system", "subtype": "agent_link", "session_id": session, "working": working, "ready": up]
        return (try? JSONSerialization.data(withJSONObject: object)).map { [$0 + Data([0x0A])] } ?? []
    }

    func heard(_ object: [String: Any]) {
        switch object["type"] as? String {
        case "control_request":
            guard let id = object["request_id"] as? String, let request = object["request"] as? [String: Any] else { return }
            requests.async { self.control(id, request) }
        case "user":
            lock.lock(); handing += 1; lock.unlock()
            messages.async {
                self.hand(object)
                self.lock.lock(); self.handing -= 1; self.lock.unlock()
            }
        default:
            break
        }
    }

    private func control(_ id: String, _ request: [String: Any]) {
        switch request["subtype"] as? String {
        case "initialize":
            answer(id, [:])
        case "interrupt":
            lock.lock(); let turn = reader.turn, thread = reader.thread; lock.unlock()
            guard let turn else { return answer(id, [:]) }
            do { _ = try call("turn/interrupt", ["threadId": thread, "turnId": turn]); answer(id, [:]) } catch { refuse(id, why(error)) }
        case "get_settings":
            lock.lock()
            var applied: [String: Any] = [:]
            if let model { applied["model"] = model }
            if let effort { applied["effort"] = effort }
            lock.unlock()
            answer(id, ["applied": applied, "wanted": applied, "effective": ["enabledPlugins": [String: Bool]()]])
        case "list_models":
            do { answer(id, ["models": Codex.models(try call("model/list", [:]))]) } catch { refuse(id, why(error)) }
        case "set_model":
            // The next turn runs on it. Only a model Codex lists: a Claude model's name means nothing here.
            guard let name = request["model"] as? String, let list = try? Codex.models(call("model/list", [:])),
                  list.contains(where: { $0["value"] as? String == name }) else { return refuse(id, "Codex has no such model.") }
            lock.lock(); model = name; lock.unlock()
            answer(id, ["model": name])
        case "apply_flag_settings":
            guard let level = (request["settings"] as? [String: Any])?["effortLevel"] as? String else { return refuse(id, "A Codex tab takes only an effort.") }
            lock.lock(); effort = level; lock.unlock()
            answer(id, [:])
        case "get_usage":
            guard let got = try? call("account/rateLimits/read", [:], within: 20) else { return refuse(id, "Codex did not tell its usage.") }
            var limits: [String: Any] = [:]
            for limit in RemoteLimit.codex(json(got)) {
                var one: [String: Any] = ["utilization": limit.percent]
                if let resets = limit.resets { one["resets_at"] = Self.stamp.string(from: resets) }
                limits[limit.group == "session" ? "five_hour" : "seven_day"] = one
            }
            answer(id, ["rate_limits": limits])
        default:
            refuse(id, "A Codex tab does not answer \(request["subtype"] as? String ?? "this").")
        }
    }

    /// Hands one message over: into the turn under way, else as a new turn.
    private func hand(_ object: [String: Any]) {
        let content = (object["message"] as? [String: Any])?["content"]
        let id = (object["uuid"] as? String)?.lowercased() ?? UUID().uuidString.lowercased()
        lock.lock(); let new = taken.insert(id).inserted; lock.unlock()
        // Sent again by a agentd that restarted: it was taken, and is only told so.
        guard new else { return say(["type": "user", "message": ["role": "user", "content": content ?? ""], "uuid": id, "session_id": session, "isReplay": true]) }
        let given = Codex.input(content) { self.keep($0, as: $1) }
        row("user", content ?? "", id: id, more: ["typed": true])
        lock.lock()
        let turn = reader.turn, thread = reader.thread
        var ask: [String: Any] = ["threadId": thread, "input": given]
        if let model { ask["model"] = model }
        if let effort { ask["effort"] = effort }
        lock.unlock()
        if let turn {
            // The turn may have ended meanwhile: then the words begin the next one.
            if (try? call("turn/steer", ["threadId": thread, "input": given, "expectedTurnId": turn])) != nil { return }
            log("the turn took no more words; they begin a new one")
        }
        do {
            let got = try call("turn/start", ask)
            if let begun = (got["turn"] as? [String: Any])?["id"] as? String { lock.lock(); reader.started(begun); lock.unlock() }
        } catch {
            let words = "Codex: " + why(error)
            row("assistant", [["type": "text", "text": words]], more: ["isApiErrorMessage": true, "error": "codex_error"])
            say(Codex.Reader.result(words, failed: true, session: session))
        }
    }

    private func why(_ error: Error) -> String { (error as? Failed)?.why ?? "\(error)" }

    private func keep(_ data: Data, as ending: String) -> String? {
        lock.lock(); images += 1; let n = images; lock.unlock()
        try? FileManager.default.createDirectory(atPath: pictures, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = "\(pictures)/\(n).\(ending)"
        return (try? data.write(to: URL(fileURLWithPath: path))) == nil ? nil : path
    }
}

#endif
