import Foundation

/// A session's conversation, read from the file Claude Code keeps at
/// `~/.claude/projects/<project>/<session id>.jsonl`. The format is Claude
/// Code's own and changes between versions, so this reads only what it
/// knows and skips the rest.
/// A change of account agentd made in a conversation: the account it now runs under, and when, in milliseconds
/// since 1970. Kept by agentd so that a reader of the transcript can tell its retried turns and say where it went.
public struct AccountSwitch: Codable, Equatable, Sendable {
    public var session: String
    public var at: Double
    public var account: String
    /// The id agentd gave the words it sent again under the new account: that record alone is the retry, so the
    /// person's own message is never taken for one. Nil for a change with nothing sent again, and for changes
    /// kept before agentd named them.
    public var again: String?

    public init(session: String, at: Double, account: String, again: String? = nil) {
        self.session = session
        self.at = at
        self.account = account
        self.again = again
    }
}

public enum Transcript {
    /// What agentd sends to a conversation that hit its account's limit in the middle of a turn, under the next
    /// account: the turn goes on from there.
    public static let goOn = "Continue from where you left off."

    // MARK: A list of tabs

    /// The last sentence of what Claude wrote, for a row in a list of tabs: the last line with words, without
    /// Markdown's marks, cut at 160 characters. Empty when there are no words.
    public static func lastSentence(_ text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard var line = lines.last(where: { !$0.isEmpty && !$0.hasPrefix("```") && !$0.allSatisfy { "-|:= ".contains($0) } })
        else { return "" }
        // A list's or a heading's lead, then emphasis and code marks anywhere.
        while let first = line.first, "#>-*+".contains(first) {
            line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty {
            line = String(line[line.index(after: dot)...]).trimmingCharacters(in: .whitespaces)
        }
        line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
        return line.count > 160 ? String(line.prefix(160)) + "…" : line
    }

    // MARK: Turns that are not the person's

    /// The tag agentd wraps its own messages to a conversation in (`internal(_:from:)`): the foreman's notices, a
    /// restart's. Like the harness's tags, what it holds is not the person's words.
    public static let internalTag = "agent-internal"

    /// A message from agentd itself, as the conversation reads it. The one wrapper for every such message: any tag in
    /// `text` is broken first, so the words can neither end the wrapper nor open one naming another sender, and the
    /// sender's name cannot leave its attribute.
    public static func `internal`(_ text: String, from: String) -> String {
        let from = String(String.UnicodeScalarView(from.unicodeScalars.map { "\"<>\n\r".unicodeScalars.contains($0) ? " " : $0 }))
            .trimmingCharacters(in: .whitespaces)
        let broken = text.replacingOccurrences(of: "<\(internalTag)", with: "‹\(internalTag)", options: .caseInsensitive)
            .replacingOccurrences(of: "</\(internalTag)", with: "‹/\(internalTag)", options: .caseInsensitive)
        return "<\(internalTag) from=\"\(from.isEmpty ? "agentd" : from)\">\n\(broken)\n</\(internalTag)>"
    }

    /// The words for the person in a text of a quiet turn: all of it; nil when nothing is left.
    public static func forPerson(_ text: String) -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    /// A text's paragraphs, parted by a blank line outside a code fence, empty ones left out.
    static func paragraphs(_ text: String) -> [String] {
        var blocks: [String] = []
        var lines: [Substring] = []
        var fenced = false
        func close() {
            let block = lines.joined(separator: "\n")
            if !block.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(block) }
            lines = []
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") { fenced.toggle() }
            if !fenced, line.trimmingCharacters(in: .whitespaces).isEmpty { close() } else { lines.append(line) }
        }
        close()
        return blocks
    }

    /// The last paragraph of a text: what a quiet turn's notification tells.
    public static func lastParagraph(_ text: String) -> String {
        paragraphs(text).last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// What a turn of the home conversation that ended with `words` tells as a notification; nil for nothing.
    /// A turn the person did not begin (`quiet`) tells only its last paragraph. A reaction is no message: it shows
    /// on the person's bubble. The `toPerson` mark never shows.
    public static func notice(_ words: String, quiet: Bool) -> String? {
        var rest = Reaction.split(words).rest.trimmingCharacters(in: .whitespacesAndNewlines)
        if quiet { rest = lastParagraph(rest) }
        return rest.isEmpty ? nil : told(rest)
    }

    /// Words that came in the person's place but are not theirs: agentd's own messages, from today's and from
    /// before it had a tag, and the harness's notes.
    static func notPerson(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isHarness(text) || text.hasPrefix("Another Claude session sent a message") || text.hasPrefix("[Cross-session")

    }

    /// The text of a message's content: its words, or the words of its blocks; nil when it holds a tool's result.
    private static func text(of content: Any?) -> String? {
        if let plain = content as? String { return plain }
        guard let blocks = content as? [[String: Any]], !blocks.contains(where: { $0["type"] as? String == "tool_result" })
        else { return nil }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    }

    /// A message the person sent while a turn ran, with the id it was sent with and its content. Claude Code keeps
    /// such a message in a queue and, when the running turn takes it, writes it inside that turn as an attachment
    /// (`queued_command`), not as a user record; `source_uuid` is the id the client gave it (a client's own).
    /// Nil for any other record, and for queued words that are not the person's: a task's notice, another
    /// session's message, agentd's own.
    static func queued(_ record: [String: Any]) -> (id: String, content: Any)? {
        guard record["type"] as? String == "attachment", record["isSidechain"] as? Bool != true, record["origin"] == nil,
              let attachment = record["attachment"] as? [String: Any],
              attachment["type"] as? String == "queued_command", attachment["commandMode"] as? String == "prompt",
              attachment["origin"] == nil || (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
              let content = attachment["prompt"], let words = text(of: content), !notPerson(words),
              let id = attachment["source_uuid"] as? String ?? record["uuid"] as? String
        else { return nil }
        return (id, content)
    }

    /// The records of turns the person did not begin, by their place in `records`, and whether the last turn is
    /// one. A turn begins with the record Claude Code marks with its `turnPromptId`; it is the person's when it
    /// came from the client with words that are theirs: `turnOrigin` `sdk` from stream-json, `human` from the
    /// prompt agent-tab types into (Claude Code 2.1.340 on; a pasted `<agent-internal>` is `human` too, and its
    /// words make it agentd's). Every other turn (another session's
    /// message, a task's notice, agentd's own) is quiet, until the person says something in the middle of it.
    /// `goOn`, which agentd sends to go on with a turn under another account, goes on with that turn as it was.
    /// Proven the person's, never assumed: a turn of a kind not known here is quiet.
    ///
    /// Only turns begun at `since` or later (an ISO 8601 time, as Claude Code writes `timestamp`) are quiet: The agent
    /// learned to mark its words for the person then, and what it said before stays as the person saw it.
    private static let personal: Set<String> = ["sdk", "human"]

    static func quiet(_ records: [[String: Any]?], since: String = "") -> (records: Set<Int>, last: Bool) {
        var hidden = Set<Int>()
        var quiet = false
        for (i, record) in records.enumerated() {
            guard let record, record["isSidechain"] as? Bool != true else { continue }
            let type = record["type"] as? String
            if type == "user", record["isCompactSummary"] as? Bool != true, let turn = record["turnPromptId"] as? String,
               (record["promptId"] as? String).map({ $0 == turn }) ?? true,
               let words = text(of: (record["message"] as? [String: Any])?["content"]) {
                if (record["timestamp"] as? String ?? since) < since {
                    quiet = false
                } else if words.trimmingCharacters(in: .whitespacesAndNewlines) != goOn {
                    quiet = !personal.contains(record["turnOrigin"] as? String ?? "") || record["isMeta"] as? Bool == true
                        || notPerson(words)
                }
            } else if quiet, let said = queued(record),
                      !(text(of: said.content) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // The person spoke in the middle of it: the rest is theirs to see.
                quiet = false
            }
            if quiet, type == "user" || type == "assistant" { hidden.insert(i) }
        }
        return (hidden, quiet)
    }

    /// Whether the conversation's last turn is one the person did not begin and has not spoken in.
    public static func endsQuiet(jsonl: Data, since: String = "") -> Bool {
        quiet(jsonl.split(separator: UInt8(ascii: "\n")).map { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] },
              since: since).last
    }

    /// A record of a quiet turn as the person sees it: only the agent's texts; not what began the turn, nor the
    /// agent's tools or thinking.
    private static func shown(quiet record: [String: Any]) -> [String: Any]? {
        guard record["type"] as? String == "assistant", var message = record["message"] as? [String: Any],
              let blocks = message["content"] as? [[String: Any]] else { return nil }
        let kept: [[String: Any]] = blocks.compactMap { block in
            let text = block["text"] as? String ?? ""
            guard block["type"] as? String == "text", forPerson(text) != nil else { return nil }
            return block
        }
        guard !kept.isEmpty else { return nil }
        message["content"] = kept
        var record = record
        record["message"] = message
        return record
    }
    /// The last `limit` rows of the conversation.
    public static func messages(jsonl: Data, limit: Int = 200) -> [RemoteMessage] {
        let records = jsonl.split(separator: UInt8(ascii: "\n")).map {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }
        let gone = withdrawn(records)
        var rows: [RemoteMessage] = []
        for (i, record) in records.enumerated() where !gone.contains(i) {
            guard let record else { continue }
            rows.append(contentsOf: Self.rows(record))
        }
        return Array(Reaction.apply(rows).suffix(limit))
    }

    /// The records a rewind left behind, by their place in `records`. A message the person sends again from the
    /// same point (its `parentUuid`) takes the place of the one sent from there before, and of all written after
    /// that one up to the new one: the branch Claude Code no longer resumes.
    static func withdrawn(_ records: [[String: Any]?]) -> Set<Int> {
        var sent: [String: Int] = [:]
        var gone = Set<Int>()
        for (i, record) in records.enumerated() {
            guard let record, record["type"] as? String == "user", record["isSidechain"] as? Bool != true,
                  record["isMeta"] as? Bool != true, let parent = record["parentUuid"] as? String,
                  let message = record["message"] as? [String: Any] else { continue }
            // The person's words, not a tool's result, which comes back from the same point as its siblings.
            let blocks = message["content"] as? [[String: Any]] ?? []
            guard message["content"] is String || !blocks.contains(where: { $0["type"] as? String == "tool_result" })
            else { continue }
            if let earlier = sent[parent] { gone.formUnion(earlier..<i) }
            sent[parent] = i
        }
        return gone
    }

    /// The conversation with the model that answered last and the tokens it held then, read from the same
    /// lines. `base` is where `jsonl` starts in the file: the answer says where its first row's line starts,
    /// so the rows before it can be asked for next. Rows of one line are kept or dropped together.
    ///
    /// A turn that hit an account's limit and was sent again under the next account (`switches`, as agentd
    /// keeps them) shows once: the error and the words sent again give way to one note, `account:<name>`, where
    /// the account changed; several changes in a row leave only the last.
    ///
    /// With `quiet`, as for the home conversation, the turns the person did not begin show only the agent's texts:
    /// neither what began them, nor the agent's tools. A non-nil `quiet` is the time from which this holds
    /// (`quiet(_:since:)`).
    /// `sentAs` names, by the id a transcript keeps a person's message under, the id it was sent with: its rows
    /// carry that one, so the client that sent it holds it by its own id.
    public static func history(jsonl: Data, base: UInt64 = 0, limit: Int = 200, switches: [AccountSwitch] = [],
                               quiet: String? = nil, sentAs: [String: String] = [:]) -> RemoteHistory {
        var lines: [(offset: UInt64, rows: [RemoteMessage])] = []
        var model: String?
        var context: Int?
        var records: [(offset: UInt64, record: [String: Any]?)] = []
        var from = jsonl.startIndex
        while from < jsonl.endIndex {
            let end = jsonl[from...].firstIndex(of: UInt8(ascii: "\n")) ?? jsonl.endIndex
            let line = jsonl[from..<end]
            records.append((base + UInt64(from - jsonl.startIndex), try? JSONSerialization.jsonObject(with: line) as? [String: Any]))
            from = end < jsonl.endIndex ? jsonl.index(after: end) : end
        }
        let gone = withdrawn(records.map(\.record))
        let retried = retries(records.map(\.record), switches)
        let hushed = quiet.map { Self.quiet(records.map(\.record), since: $0).records } ?? []
        for (i, (offset, record)) in records.enumerated() {
            guard var record else { continue }
            if record["type"] as? String == "user", let kept = (record["uuid"] as? String)?.lowercased(), let sent = sentAs[kept] {
                record["uuid"] = sent
            }
            // A message the running turn took is kept under Claude Code's id too, in its attachment.
            if var attachment = record["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command",
               let kept = (attachment["source_uuid"] as? String)?.lowercased(), let sent = sentAs[kept] {
                attachment["source_uuid"] = sent
                record["attachment"] = attachment
            }
            var rows = gone.contains(i) ? [] : Self.rows(record)
            if hushed.contains(i) { rows = shown(quiet: record).map(Self.rows) ?? [] }
            if retried.hidden.contains(i) {
                rows = []
                if let account = retried.notes[i] {
                    // One change right after another: only where it went last is worth a line.
                    if let last = lines.last?.rows.last, last.role == .note, last.text.hasPrefix("account") {
                        lines[lines.count - 1].rows.removeLast()
                        if lines[lines.count - 1].rows.isEmpty { lines.removeLast() }
                    }
                    let id = (record["uuid"] as? String ?? "\(offset)") + ".account"
                    rows = [RemoteMessage(id: id, role: .note, text: account.isEmpty ? "account" : "account:\(account)")]
                }
            }
            if !rows.isEmpty { lines.append((offset, rows)) }
            guard record["type"] as? String == "assistant", record["isSidechain"] as? Bool != true,
                  let message = record["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any] else { continue }
            let held = ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                .reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
            // A made-up answer, such as an API error, names no real model.
            guard held > 0, let name = message["model"] as? String, name != "<synthetic>" else { continue }
            model = name
            context = held
        }
        // The last lines that hold `limit` rows, whole.
        var kept = lines.endIndex
        var count = 0
        while kept > lines.startIndex, count < limit {
            kept -= 1
            count += lines[kept].rows.count
        }
        let start = kept == lines.startIndex ? base : lines[kept].offset
        return RemoteHistory(messages: Reaction.apply(lines[kept...].flatMap(\.rows)), model: model, context: context,
                             start: Int(start))
    }

    /// The turns agentd sent again under another account, by their place in `records`. A change agentd named
    /// (`AccountSwitch.again`) hides exactly the record with that id and the error Claude Code wrote just before
    /// it; the note of where it went takes the retry's place. A change with nothing sent again turns the error
    /// that caused it into the note. The person's own words are never hidden: a message they sent after an error
    /// is theirs, whatever change of account came near it.
    ///
    /// Older changes, kept before agentd named its retries, count only when the words after the error are the
    /// words before it, or agentd's own `goOn`, within a minute.
    static func retries(_ records: [[String: Any]?], _ switches: [AccountSwitch]) -> (hidden: Set<Int>, notes: [Int: String]) {
        var hidden = Set<Int>()
        var notes: [Int: String] = [:]
        let named = Dictionary(switches.compactMap { one in one.again.map { ($0.lowercased(), one) } }, uniquingKeysWith: { $1 })
        var lastError: Int?
        var said: String?
        for (i, record) in records.enumerated() {
            guard let record, record["isSidechain"] as? Bool != true else { continue }
            if let uuid = (record["uuid"] as? String)?.lowercased(), let change = named[uuid] {
                hidden.insert(i)
                notes[i] = change.account
                if let error = lastError { hidden.insert(error); notes[error] = nil }
                lastError = nil
                continue
            }
            if let words = words(record) { said = words; lastError = nil; continue }
            guard record["type"] as? String == "assistant" else { continue }
            guard record["isApiErrorMessage"] as? Bool == true,
                  record["apiErrorStatus"] as? Int == 429 || record["apiErrorType"] as? String == "rate_limit_error"
                      || record["error"] as? String == "rate_limit"
            else { lastError = nil; continue }
            lastError = i
            guard let failed = time(record) else { continue }
            // The next row of the conversation, whatever Claude Code wrote between (its own bookkeeping).
            let next = records.indices.dropFirst(i + 1).first { j in
                guard let other = records[j], other["isSidechain"] as? Bool != true else { return false }
                return other["type"] as? String == "assistant" || words(other) != nil
            }
            // A named retry comes next: the loop takes it there.
            if let next, let uuid = (records[next]?["uuid"] as? String)?.lowercased(), named[uuid] != nil { continue }
            let after = next.flatMap { records[$0] }
            // agentd's change of account at this error, kept before it named its retries.
            let near = switches.last { $0.again == nil && $0.at >= failed - 1_000 && $0.at <= failed + 10_000 }
            // Older turns: the same words again, or agentd's own `goOn`, within a minute, or at any time after a
            // change of account made at the error.
            if let next, retried(said, after, after: failed, changed: near != nil) {
                hidden.insert(i)
                hidden.insert(next)
                notes[next] = near?.account ?? switches.last { $0.at >= failed - 10_000 && $0.at <= (time(after) ?? failed) + 10_000 }?.account ?? ""
                continue
            }
            // A change with nothing sent again: the error gives way to the note of where it went.
            if let near {
                hidden.insert(i)
                notes[i] = near.account
            }
        }
        return (hidden, notes)
    }

    /// True when `record` holds the words said before an error at `failed` again, or agentd's own `goOn`, within a
    /// minute or after a change of account made at the error: what agentd sent again before it named its retries.
    private static func retried(_ said: String?, _ record: [String: Any]?, after failed: Double, changed: Bool) -> Bool {
        guard let record, let again = words(record), let sent = time(record) else { return false }
        return (again == said || again == goOn) && (changed || sent - failed < 60_000)
    }

    /// The person's own words in a record, or nil when it holds none: a tool's result, a note of the harness.
    private static func words(_ record: [String: Any]) -> String? {
        guard record["type"] as? String == "user", record["isMeta"] as? Bool != true,
              let message = record["message"] as? [String: Any] else { return nil }
        let text: String
        if let plain = message["content"] as? String {
            text = plain
        } else if let blocks = message["content"] as? [[String: Any]],
                  !blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
        } else {
            return nil
        }
        return isHarness(text) ? nil : text
    }

    /// When a record was written, in milliseconds since 1970.
    private static func time(_ record: [String: Any]?) -> Double? {
        guard let stamp = record?["timestamp"] as? String else { return nil }
        // Made once: a formatter is slow to make, and every row of a conversation asks.
        if let date = fractional.date(from: stamp) ?? whole.date(from: stamp) { return date.timeIntervalSince1970 * 1000 }
        return nil
    }

    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let reader = ISO8601DateFormatter()
        reader.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return reader
    }()
    nonisolated(unsafe) private static let whole: ISO8601DateFormatter = {
        let reader = ISO8601DateFormatter()
        reader.formatOptions = [.withInternetDateTime]
        return reader
    }()

    /// Adds `row` at the end of a transcript that is there and holds something; false when it is not, or not yet.
    /// Claude Code writes to the same file: appended by the system, so neither writes over the other.
    public static func append(_ row: Data, to path: String) -> Bool {
        let file = open(path, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard file >= 0 else { return false }
        defer { close(file) }
        guard lseek(file, 0, SEEK_END) > 0 else { return false }
        return row.withUnsafeBytes { write(file, $0.baseAddress, $0.count) } == row.count
    }

    /// The end of the file, from the first whole line in its last `bytes`.
    public static func tail(of file: URL, bytes: Int = 4 * 1024 * 1024) -> Data {
        chunk(of: file, bytes: bytes).data
    }

    /// The widest window a read grows to: a message with pictures is one line of many megabytes.
    public static let widest = 64 * 1024 * 1024

    /// The whole lines in the `bytes` before `end` (the end of the file when nil), and where the first starts.
    /// A window that falls inside one line longer than itself grows until it holds that line, up to `widest`.
    public static func chunk(of file: URL, before end: UInt64? = nil, bytes: Int = 4 * 1024 * 1024) -> (data: Data, base: UInt64) {
        var bytes = bytes
        while true {
            let read = window(of: file, before: end, bytes: bytes)
            guard read.data.isEmpty, read.base > 0, bytes < widest else { return read }
            bytes = min(bytes * 4, widest)
        }
    }

    /// Several transcripts read as one, oldest first, as the home conversation's earlier ones are: a place runs
    /// on from the end of one file into the next. A read stays inside one file, so a page ends where a file
    /// begins, and the next page reads back into the file before it.
    public static func chunk(of files: [URL], before end: UInt64? = nil,
                             bytes: Int = 4 * 1024 * 1024) -> (data: Data, base: UInt64) {
        var starts: [UInt64] = []
        var total: UInt64 = 0
        for file in files {
            starts.append(total)
            total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { UInt64($0) } ?? 0
        }
        guard let last = files.indices.last else { return (Data(), 0) }
        // The last file still grows: with no place named, read its end.
        guard let end else {
            let read = chunk(of: files[last], bytes: bytes)
            return (read.data, starts[last] + read.base)
        }
        guard let i = starts.indices.last(where: { starts[$0] < end }) else { return (Data(), 0) }
        let read = chunk(of: files[i], before: end - starts[i], bytes: bytes)
        return (read.data, starts[i] + read.base)
    }

    private static func window(of file: URL, before end: UInt64?, bytes: Int) -> (data: Data, base: UInt64) {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return (Data(), 0) }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let stop = min(end ?? size, size)
        let start = stop > UInt64(bytes) ? stop - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.read(upToCount: Int(stop - start))) ?? Data()
        guard start > 0 else { return (data, 0) }
        // A window that starts right after a newline starts on a whole line.
        try? handle.seek(toOffset: start - 1)
        if (try? handle.read(upToCount: 1)) == Data([UInt8(ascii: "\n")]) { return (data, start) }
        // Otherwise its first line is cut: the lines after it are whole. A window inside one line longer
        // than itself holds none, and says it starts at its own start, so the next read goes further back.
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")), data.index(after: newline) < data.endIndex
        else { return (Data(), start) }
        let first = data.index(after: newline)
        return (data[first...], start + UInt64(first - data.startIndex))
    }

    /// The session's file under `projects`, whichever project it belongs to.
    public static func file(session: String, projects: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects")) -> URL? {
        // Resolved first: on Linux, listing a folder through a link to it lists nothing.
        let folders = (try? FileManager.default.contentsOfDirectory(at: projects.resolvingSymlinksInPath(),
                                                                    includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appendingPathComponent("\(session).jsonl") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The rows of one record, each with the time it was written.
    private static func rows(_ record: [String: Any]) -> [RemoteMessage] {
        let at = time(record)
        return written(record).map { row in
            var row = row
            row.at = at
            return row
        }
    }

    private static func written(_ record: [String: Any]) -> [RemoteMessage] {
        var record = record
        // A message sent in the middle of a turn is the person's message where the turn took it, under its own id.
        if let said = queued(record) {
            record["type"] = "user"
            record["uuid"] = said.id
            record["message"] = ["role": "user", "content": said.content]
        }
        guard let type = record["type"] as? String, type == "user" || type == "assistant",
              record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
              let id = record["uuid"] as? String,
              let message = record["message"] as? [String: Any]
        else { return [] }
        // The summary Claude Code writes when it compacts is its own note, not the person's words.
        if record["isCompactSummary"] as? Bool == true { return [RemoteMessage(id: id, role: .note, text: "compact")] }
        // Words Claude Code writes itself in Claude's place (`"model": "<synthetic>"`), as the "No response
        // requested." that closes a turn cut off by a restart: no one said them. An API error it writes so stays.
        if type == "assistant", message["model"] as? String == "<synthetic>", record["isApiErrorMessage"] as? Bool != true {
            return []
        }
        let role: RemoteMessage.Role = type == "user" ? .user : .assistant
        if let text = message["content"] as? String {
            if role == .user, let typed = command(text, id: id) { return [typed] }
            return said(text, role: role, id: id).map { [$0] } ?? []
        }
        guard let blocks = message["content"] as? [[String: Any]] else { return [] }
        return blocks.enumerated().flatMap { index, block -> [RemoteMessage] in
            let id = "\(id).\(index)"
            switch block["type"] as? String {
            case "text" where role == .assistant: return spoken(block["text"] as? String ?? "", id: id)
            case "text": return said(block["text"] as? String ?? "", role: role, id: id).map { [$0] } ?? []
            case "image": return role == .user ? [RemoteMessage(id: id, role: .user, text: "", image: true)] : []
            case "tool_result" where role == .user:
                // A form the person answered stays as cards on the agent's side: what was asked, and the answer.
                return answered(record).map { [RemoteMessage(id: id, role: .assistant, text: $0)] } ?? []
            case "tool_use" where role == .assistant:
                // The pictures Claude sent the person show as pictures.
                let sent = pictures(block).map { RemoteMessage(id: "\(id).\($0.offset)", role: .assistant, text: "", image: true) }
                return sent.isEmpty ? [RemoteMessage(id: id, role: .tool, text: tool(block))] : sent
            default: return []
            }
        }
    }

    /// A form the person answered, as one `agent` block of type `answers`: one row per question (its header, the
    /// answer) and the time, which the Mac and the iPhone draw as one card under the agent's words, the time in the
    /// device's own zone and clock; nil for any other tool's result.
    static func answered(_ record: [String: Any]) -> String? {
        let at = time(record)
        guard let result = record["toolUseResult"] as? [String: Any],
              let questions = result["questions"] as? [[String: Any]],
              let answers = result["answers"] as? [String: String], !answers.isEmpty else { return nil }
        let rows = questions.compactMap { question -> (String, String)? in
            guard let asked = question["question"] as? String, let answer = answers[asked] else { return nil }
            let header = (question["header"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? asked
            return (header, RemoteForm.shown(answer))
        }
        return rows.isEmpty ? nil : Self.answers(rows, at: at, icon: "check")
    }

    /// One `answers` block, fenced as `agent`: `items` of `title` and `answer`, `at` in milliseconds since 1970.
    static func answers(_ rows: [(String, String)], at: Double?, icon: String) -> String {
        var fields: [String: Any] = [
            "type": "answers", "icon": icon,
            "items": rows.map { ["title": $0.0, "answer": $0.1] },
        ]
        fields["at"] = at.map { Int64($0) }
        let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return "```agent\n" + String(decoding: data, as: UTF8.self) + "\n```"
    }

    /// A markdown picture in Claude's words: `![what](where)`.
    static let pictureLink = #"!\[[^\]\n]*\]\(<?([^)\s>]+)>?\)"#

    /// Where each markdown picture in `text` points, in order.
    public static func pictureLinks(_ text: String) -> [String] {
        guard let pattern = try? NSRegularExpression(pattern: pictureLink) else { return [] }
        let all = NSRange(text.startIndex..., in: text)
        return pattern.matches(in: text, range: all).compactMap { Range($0.range(at: 1), in: text).map { String(text[$0]) } }
    }

    /// Claude's words, with each markdown picture in them as a picture of its own between the words around it.
    /// A picture on the web carries its address as its text, for a client to fetch; one on this host carries
    /// none, and is fetched from agentd by its row (`<uuid>.<block>.<place>`).
    private static func spoken(_ text: String, id: String) -> [RemoteMessage] {
        guard let pattern = try? NSRegularExpression(pattern: pictureLink),
              case let found = pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)), !found.isEmpty
        else { return said(text, role: .assistant, id: id).map { [$0] } ?? [] }
        var rows: [RemoteMessage] = []
        var from = text.startIndex
        for (place, match) in found.prefix(999).enumerated() {
            guard let whole = Range(match.range, in: text), let link = Range(match.range(at: 1), in: text) else { continue }
            // Only the owner's own site and this host's files become pictures; any other address stays words, so
            // nothing Claude was told to write sends a request anywhere by being shown.
            guard web(String(text[link])) || local(String(text[link])) else { continue }
            if let words = said(String(text[from..<whole.lowerBound]), role: .assistant, id: place == 0 ? id : "\(id).w\(place)") {
                rows.append(words)
            }
            let address = String(text[link])
            rows.append(RemoteMessage(id: "\(id).\(place)", role: .assistant, text: web(address) ? address : "", image: true))
            from = whole.upperBound
        }
        if let words = said(String(text[from...]), role: .assistant, id: "\(id).w\(found.count)") { rows.append(words) }
        return rows
    }

    /// The sites a client fetches a picture from by itself: the owner's own.
    public static let pictureHosts: Set<String> = []

    /// A picture a client fetches itself: over https, from one of `pictureHosts`.
    public static func web(_ address: String) -> Bool {
        guard let url = URL(string: address), url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return pictureHosts.contains(host)
    }

    /// A picture named by its path on this host.
    static func local(_ address: String) -> Bool {
        address.hasPrefix("/") || address.hasPrefix("~/") || address.lowercased().hasPrefix("file://")
    }

    /// What a notification says for Claude's words: a markdown picture is told, never its address.
    public static func told(_ text: String) -> String {
        let count = pictureLinks(text).filter { web($0) || local($0) }.count
        guard count > 0 else { return text }
        let rest = text.replacingOccurrences(of: pictureLink, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pictures = count == 1 ? "a picture" : "\(count) pictures"
        return rest.isEmpty ? "Sent \(pictures)" : "Sent \(pictures): \(rest)"
    }

    /// The folders a picture Claude names by its path may come from, resolved: its scratch space and the
    /// temporary folders. Anything else on the host, however it is named, is never read for a client.
    public static var pictureRoots: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let roots = [AgentConfig.current.scratch, "/tmp"]
        return roots.compactMap(resolved)
    }

    /// A path with every link in it followed, or nil when it does not exist.
    static func resolved(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// The real path of a picture Claude named in its words, when it is a picture inside `roots`; nil otherwise.
    static func allowed(_ address: String, roots: [String]) -> String? {
        var path = address
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? "" }
        if path.hasPrefix("~/") { path = FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst(1) }
        guard path.hasPrefix("/"), formats[URL(fileURLWithPath: path).pathExtension.lowercased()] != nil,
              let resolved = resolved(path) else { return nil }
        // The resolved path, so a link inside a root that points out of it is out too; its name must still be a picture's.
        guard formats[URL(fileURLWithPath: resolved).pathExtension.lowercased()] != nil,
              roots.contains(where: { resolved.hasPrefix($0 + "/") }) else { return nil }
        return resolved
    }

    /// The picture formats a phone shows.
    private static let formats = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif",
                                  "webp": "image/webp", "heic": "image/heic"]

    /// The picture files a `SendUserFile` call sent, with their place among its files.
    private static func pictures(_ block: [String: Any]) -> [(offset: Int, path: String)] {
        guard block["name"] as? String == "SendUserFile",
              let files = (block["input"] as? [String: Any])?["files"] as? [String] else { return [] }
        return files.enumerated().filter { formats[URL(fileURLWithPath: $0.element).pathExtension.lowercased()] != nil }
            .map { ($0.offset, $0.element) }
    }

    /// The most a picture may weigh.
    public static let heaviest = 12 * 1024 * 1024

    /// The picture a row shows, with its type: one the person pasted, kept
    /// in the transcript itself, or a file Claude sent them. The file's
    /// path comes from the transcript, never from whoever asks.
    public static func image(jsonl: Data, row: String, roots: [String] = pictureRoots) -> (type: String, data: Data)? {
        let parts = row.split(separator: ".").map(String.init)
        guard parts.count >= 2, let index = Int(parts[1]) else { return nil }
        let needle = Data(parts[0].utf8)
        for line in jsonl.split(separator: UInt8(ascii: "\n")) where line.range(of: needle) != nil {
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  record["uuid"] as? String == parts[0],
                  let type = record["type"] as? String, type == "user" || type == "assistant",
                  record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
                  let blocks = (record["message"] as? [String: Any])?["content"] as? [[String: Any]],
                  blocks.indices.contains(index) else { continue }
            let block = blocks[index]
            if parts.count == 2, type == "user", block["type"] as? String == "image", let source = block["source"] as? [String: Any],
               let type = source["media_type"] as? String, formats.values.contains(type),
               let data = (source["data"] as? String).flatMap({ Data(base64Encoded: $0) }), data.count <= heaviest {
                return (type, data)
            }
            if parts.count == 3, type == "assistant", block["type"] as? String == "tool_use",
               let place = Int(parts[2]), let file = pictures(block).first(where: { $0.offset == place }) {
                guard let format = formats[URL(fileURLWithPath: file.path).pathExtension.lowercased()],
                      let data = regular(file.path) else { return nil }
                return (format, data)
            }
            // A markdown picture in Claude's words that names a file on this host: only inside `roots`.
            if parts.count == 3, type == "assistant", block["type"] as? String == "text", let place = Int(parts[2]),
               let address = pictureLinks(block["text"] as? String ?? "").dropFirst(place).first, !web(address) {
                guard let path = allowed(address, roots: roots),
                      let format = formats[URL(fileURLWithPath: path).pathExtension.lowercased()],
                      let data = regular(path) else { return nil }
                return (format, data)
            }
            return nil
        }
        return nil
    }

    /// A regular file's bytes, read from the one handle that was checked,
    /// so a link swapped in after the check is never followed.
    private static func regular(_ path: String) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= heaviest else { return nil }
        return try? handle.readToEnd()
    }

    /// The tags the harness opens its own notes with, in the person's turn: the whole tag name,
    /// so a person's own `<system-reminders>` or `<bash-inputs>` is still theirs.
    static let harness = "^<(system-reminder|command-name|command-message|command-args|local-command-(stdout|stderr|caveat)"
        + "|task-notification|cross-session-message|bash-input|bash-stdout|bash-stderr|user-prompt-submit-hook|agent-internal)[\\s>]"

    /// Whether a turn in the person's place is the harness talking: a task's notice, a reminder, a command's echo.
    public static func isHarness(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).range(of: harness, options: .regularExpression) != nil
    }

    /// What a person or Claude said. Text that opens with one of the
    /// harness's tags is the harness talking, not the person.
    /// The line Claude Code records when the person stops a turn.
    public static func interrupted(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[Request interrupted by user")
    }

    private static func said(_ text: String, role: RemoteMessage.Role, id: String) -> RemoteMessage? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !(role == .user && text.range(of: harness, options: .regularExpression) != nil) else { return nil }
        // Claude Code writes where the person stopped a turn as their words; it is a mark, not something said.
        if role == .user, interrupted(text) { return RemoteMessage(id: id, role: .note, text: "interrupted") }
        if role == .user {
            // What the person pasted is theirs; the marks the harness wraps it in are not.
            text = text.replacingOccurrences(of: "</?pasted_content[^>\\n]*>\\n?", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
        }
        return RemoteMessage(id: id, role: role, text: text)
    }

    /// A command the person ran from the prompt, or what it printed: a
    /// `!` shell line, a `/` command, and the output of either.
    private static func command(_ text: String, id: String) -> RemoteMessage? {
        func inside(_ tag: String) -> String? {
            guard let open = text.range(of: "<\(tag)>"),
                  let close = text.range(of: "</\(tag)>", range: open.upperBound..<text.endIndex) else { return nil }
            return String(text[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<bash-input>"), let line = inside("bash-input"), !line.isEmpty {
            return RemoteMessage(id: id, role: .user, text: "!\(line)")
        }
        if text.hasPrefix("<bash-stdout>") {
            let printed = [inside("bash-stdout"), inside("bash-stderr")].compactMap { $0 }.filter { !$0.isEmpty }
            return printed.isEmpty ? nil : RemoteMessage(id: id, role: .assistant, text: fenced(printed.joined(separator: "\n")))
        }
        if text.hasPrefix("<command-name>"), let name = inside("command-name"), !name.isEmpty {
            let arguments = inside("command-args") ?? ""
            return RemoteMessage(id: id, role: .user, text: arguments.isEmpty ? name : "\(name) \(arguments)")
        }
        if text.hasPrefix("<local-command-stdout>"), let printed = inside("local-command-stdout"), !printed.isEmpty {
            return RemoteMessage(id: id, role: .assistant, text: fenced(printed))
        }
        return nil
    }

    /// Terminal output as a code block, without its color codes, cut to a length a phone shows.
    private static func fenced(_ output: String) -> String {
        let plain = output.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "```", with: "ˋˋˋ")
        return "```\n\(plain.prefix(4000))\n```"
    }

    /// The tool's name and the first line of what it was for.
    private static func tool(_ block: [String: Any]) -> String {
        let name = block["name"] as? String ?? "Tool"
        let input = block["input"] as? [String: Any] ?? [:]
        // Its description, else what it read or searched: never a raw command.
        let about = ["description", "file_path", "pattern", "query", "url", "skill"]
            .lazy.compactMap { input[$0] as? String }.first
        guard let line = about?.split(whereSeparator: \.isNewline).first else { return name }
        return "\(name): \(line.prefix(120))"
    }
}
