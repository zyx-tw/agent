import Foundation

/// A message the person sent that the conversation does not hold yet. agentd takes it at once and marks the turn as
/// working, but Claude Code writes it to the transcript a moment later (0.1 to 1.3 seconds, measured): until then
/// a client shows it itself, so the person's words always come before the agent's doing bubble.
public struct Pending: Equatable, Identifiable, Sendable {
    public enum State: Equatable, Sendable {
        case sending
        /// agentd took it: it waits for the transcript.
        case sent
        case failed
    }

    /// Made on a client and sent with the message: agentd hands it to Claude Code as the message's `uuid`, and
    /// the conversation's row for it carries the same id. A send tried again carries it again, so agentd takes it
    /// once however many times it arrives.
    public let id: String
    public let text: String
    /// How many pictures it carries, each shown as a bubble above the words.
    public let pictures: Int
    public var state: State
    /// When it was sent, in milliseconds since 1970: the time its rows show by until the conversation holds them.
    public let at: Double
    /// Its send time is not known: kept on disk by a build before the time was kept. Its words alone find its row.
    public let timeless: Bool

    /// `at` is when it was first sent: one kept on disk comes back with its own time, so it keeps its place among the others.
    public init(id: String = UUID().uuidString.lowercased(), text: String, pictures: Int, state: State = .sending,
                at: Double? = nil) {
        self.id = id
        self.text = text
        self.pictures = pictures
        self.state = state
        self.at = at ?? Date().timeIntervalSince1970 * 1000
        timeless = false
    }

    /// One kept on disk with no send time (`timeless`), shown at the end until its words are found.
    public init(id: String, text: String, untimed state: State) {
        self.id = id
        self.text = text
        pictures = 0
        self.state = state
        at = Date().timeIntervalSince1970 * 1000
        timeless = true
    }

    /// The rows it shows as: its pictures, then its words, all the person's.
    public var rows: [RemoteMessage] {
        (0..<pictures).map { RemoteMessage(id: "\(id).p\($0)", role: .user, text: "", image: true, at: at) }
            + (text.isEmpty ? [] : [RemoteMessage(id: id, role: .user, text: text, at: at)])
    }

    /// True when a row of the conversation is this message, or one of its blocks (`<id>.<n>`).
    public func owns(_ row: RemoteMessage) -> Bool {
        row.role == .user && (row.id.lowercased() == id || row.id.lowercased().hasPrefix(id + "."))
    }

    /// True when a row of the person's carries its words, written no earlier than it was sent (with room for the
    /// two clocks), though under another id: a message the running turn took, which Claude Code keeps under its
    /// own id (`queued_command`), from a agentd that does not tell a client that id yet. Words only: a picture
    /// row says nothing of whose it is.
    func echoed(by row: RemoteMessage) -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, row.role == .user, row.image != true,
              timeless || (row.at.map { $0 >= at - Self.skew } ?? false)
        else { return false }
        return row.text.trimmingCharacters(in: .whitespacesAndNewlines) == words
    }

    /// How far a client's clock and the host's may differ, in milliseconds.
    static let skew: Double = 5_000

    /// The conversation with the ones it does not hold yet after it, in the order they were sent. The conversation's
    /// order is the host's alone: a message takes its place in it once the host's row for it is there, and is never put
    /// among the host's rows by this device's clock. The Mac's outbox shows the same way (`Session.shown`).
    public static func placed(_ pending: [Pending], in messages: [RemoteMessage]) -> [RemoteMessage] {
        messages + pending.sorted { $0.at < $1.at }.flatMap(\.rows)
    }

    /// The conversation's picture rows that hold its pictures, in order, once it holds them, so a client shows the
    /// picture it sent with no fetch.
    public func held(in messages: [RemoteMessage]) -> [String] {
        Array(messages.filter { owns($0) && $0.image == true }.map(\.id).prefix(pictures))
    }

    /// The ones the conversation does not hold yet: a message stays on screen until a row with its own id is
    /// there, so nothing else the conversation gains (a retry under another account, another client's message)
    /// stands for it, and nothing makes it vanish. A failed one stays until it is sent again or dropped, or the
    /// conversation shows it went after all (a send whose answer was lost on the way back). A slash
    /// command leaves no row of its own: it goes once agentd took it.
    public static func waiting(_ pending: [Pending], in messages: [RemoteMessage]) -> [Pending] {
        pending.filter { one in
            if one.state == .sent, one.text.hasPrefix("/"), one.pictures == 0 { return false }
            if messages.contains(where: one.owns) { return false }
            // Words only, taken by the running turn: the row with its words is it, unless another one waiting
            // has that row by its own id.
            return one.pictures > 0 || !messages.contains { row in
                one.echoed(by: row) && !pending.contains { $0.id != one.id && $0.owns(row) }
            }
        }
    }

    /// How long agentd may take to show a message it took in the conversation before a client calls it failed.
    public static let overdue: Double = 120_000

    /// The ones agentd took long ago that the conversation still does not hold by their id, as of `now`
    /// (milliseconds since 1970): they leave the outbox. agentd takes an id once, so sending one again never brings
    /// its row; the words are in the conversation under the id Claude Code gave them (a message taken before
    /// agentd kept both ids, or one taken into a running turn). None waits forever.
    public static func overdue(_ pending: [Pending], in messages: [RemoteMessage], now: Double) -> [Pending] {
        waiting(pending, in: messages).filter { $0.state == .sent && now - $0.at > overdue }
    }
}
