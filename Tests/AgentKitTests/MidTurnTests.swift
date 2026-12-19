import Foundation
import Testing
@testable import AgentKit

// A client: "好啊 box 加入…" was sent while home worked. agent-tab typed it, Claude Code queued it and wrote it
// inside the running turn as a `queued_command` under its own id. A client's bubble never found its row: it sat at
// the end, under the agent's later replies, for 2 more turns, and showed twice once the conversation held the words.

private func jsonl(_ lines: [String]) -> Data { Data(lines.joined(separator: "\n").utf8) }

private func typed(_ uuid: String, _ text: String, _ time: String) -> String {
    #"{"type":"user","uuid":"\#(uuid)","promptId":"\#(uuid)","turnPromptId":"\#(uuid)","turnOrigin":"human","timestamp":"\#(time)","message":{"role":"user","content":"\#(text)"}}"#
}

private func said(_ uuid: String, _ text: String, _ time: String) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","timestamp":"\#(time)","message":{"role":"assistant","content":[{"type":"text","text":"\#(text)"}]}}"#
}

private func tool(_ uuid: String, _ time: String) -> String {
    #"{"type":"assistant","uuid":"\#(uuid)","timestamp":"\#(time)","message":{"role":"assistant","content":[{"type":"tool_use","id":"x","name":"Bash","input":{"command":"ls"}}]}}"#
}

/// The record Claude Code 2.1.340 writes when the running turn takes a queued message, as in the home transcript.
private func absorbed(_ kept: String, _ text: String, _ time: String) -> String {
    #"{"parentUuid":"3ab2c303","isSidechain":false,"attachment":{"type":"queued_command","prompt":"\#(text)","source_uuid":"\#(kept)","delivery_id":"a3f94fdf","commandMode":"prompt","origin":{"kind":"human"},"timestamp":"\#(time)","humanTurn":true},"type":"attachment","uuid":"ec40b20f","timestamp":"\#(time)"}"#
}

private let phone = "5b0c2f9e-31c4-4f7a-9d4e-2a7f0c6b8e11"
private let kept = "da761ecb-01ac-4f6e-aa4f-0634493179e6"
private let words = "好啊 box 加入 但不要叫 box 應該叫什麼？"
private let sent = Date(timeIntervalSince1970: 1_796_898_672).timeIntervalSince1970 * 1000  // 10:31:12Z

/// The conversation as it went: a turn running, the message taken inside it, then 2 more turns.
private let lines = [
    typed("t1", "box 要不要加入 lab", "2026-12-10T10:30:00Z"), tool("a1", "2026-12-10T10:30:30Z"),
    absorbed(kept, words, "2026-12-10T10:31:12.119Z"),
    said("a2", "那更適合用「地點加 lab」", "2026-12-10T10:31:30Z"),
    typed("t2", "之後可能會有多台這種", "2026-12-10T10:31:32Z"), said("a3", "zone 叫 lab-1", "2026-12-10T10:32:00Z"),
    typed("t3", "可是 1 2 3 4 號 跟 box 現在都在機房欸", "2026-12-10T10:36:59Z"), said("a4", "我建議叫 lab1", "2026-12-10T10:37:30Z"),
]

private let order = ["box 要不要加入 lab", "Bash", words, "那更適合用「地點加 lab」", "之後可能會有多台這種", "zone 叫 lab-1",
                     "可是 1 2 3 4 號 跟 box 現在都在機房欸", "我建議叫 lab1"]

@Test func aMessageSentMidTurnIsHeldByItsOwnIdWhereTheTurnTookIt() {
    // agent-tab tells agentd the id Claude Code kept it under; the row carries a client's.
    let rows = Transcript.history(jsonl: jsonl(lines), sentAs: [kept: phone]).messages
    #expect(rows.map(\.text) == order)
    #expect(rows[2].id == phone)
    let one = Pending(id: phone, text: words, pictures: 0, state: .sent, at: sent)
    #expect(Pending.waiting([one], in: rows).isEmpty)
    #expect(Pending.placed(Pending.waiting([one], in: rows), in: rows).map(\.text) == order)
}

@Test func aMessageSentMidTurnShowsOnceFromAHostThatDoesNotTellItsId() {
    // agentd as deployed: the row is under Claude Code's id. Its words, written after the send, stand for it.
    let rows = Transcript.history(jsonl: jsonl(lines)).messages
    #expect(rows[2].id == kept)
    // Sent, failed, or brought back from disk after a relaunch: shown once, where it was sent.
    for state in [Pending.State.sent, .failed] {
        let one = Pending(id: phone, text: words, pictures: 0, state: state, at: sent)
        let shown = Pending.placed(Pending.waiting([one], in: rows), in: rows)
        #expect(shown.map(\.text) == order)
    }
    // The same words sent again after that row are another message: the older row does not take it.
    let again = Pending(id: "again", text: words, pictures: 0, state: .sent, at: sent + 60_000)
    #expect(Pending.waiting([again], in: rows) == [again])
}

@Test func aMessageOnItsWayIsLastUntilTheConversationHoldsIt() {
    // one order, the host's. The agent's words that come while the message waits are above it; once the host has its
    // row, it is where the host has it.
    let one = Pending(id: phone, text: words, pictures: 0, state: .sent, at: sent)
    for count in [2, 0] {
        let rows = Transcript.history(jsonl: jsonl(Array(lines.prefix(2)) + Array(lines.suffix(5).prefix(5 - count)))).messages
        let shown = Pending.placed(Pending.waiting([one], in: rows), in: rows)
        #expect(shown.map(\.id) == rows.map(\.id) + [phone])
    }
    let held = Transcript.history(jsonl: jsonl(lines), sentAs: [kept: phone]).messages
    #expect(Pending.placed(Pending.waiting([one], in: held), in: held).map(\.text) == order)
}

@Test func severalOnTheirWayKeepTheOrderTheyWereSentIn() {
    // The later one first in the list, and both older by this device's clock than the host's rows.
    let first = Pending(id: "p1", text: "一", pictures: 1, at: 1), second = Pending(id: "p2", text: "二", pictures: 0, at: 2)
    let rows = Transcript.history(jsonl: jsonl(lines)).messages
    #expect(Pending.placed([second, first], in: rows).suffix(3).map(\.id) == ["p1.p0", "p1", "p2"])
}

@Test func aMessageKeptOnDiskWithNoTimeIsFoundByItsWords() {
    // An outbox written by build 288 or before kept no send time: after the update, the bubble stuck at the end
    // goes once its words are in the conversation.
    let rows = Transcript.history(jsonl: jsonl(lines)).messages
    let old = Pending(id: phone, text: words, untimed: .failed)
    #expect(Pending.waiting([old], in: rows).isEmpty)
    #expect(Pending.placed(Pending.waiting([old], in: rows), in: rows).map(\.text) == order)
}
