import Foundation
import Testing
@testable import AgentKit

struct ReactionTests {
    private let block = "```agent\n{\"type\": \"react\", \"emoji\": \"🫡\"}\n```"

    @Test func aBlockAloneIsAReactionAndNoWords() {
        let (emoji, rest) = Reaction.split(block)
        #expect(emoji == "🫡")
        #expect(rest == "")
    }

    @Test func wordsAroundTheBlockStay() {
        let (emoji, rest) = Reaction.split("好，我去查。\n\n" + block)
        #expect(emoji == "🫡")
        #expect(rest == "好，我去查。")
    }

    @Test func anotherEmojiOrBlockIsNotAReaction() {
        let other = "```agent\n{\"type\": \"react\", \"emoji\": \"😂\"}\n```"
        #expect(Reaction.split(other).emoji == nil)
        #expect(Reaction.split(other).rest == other)
        let card = "```agent\n{\"type\": \"stat\", \"label\": \"a\"}\n```"
        #expect(Reaction.split(card).emoji == nil)
    }

    @Test func theReactionGoesOnThePersonsLastMessage() {
        let messages = [
            RemoteMessage(id: "1", role: .user, text: "早"),
            RemoteMessage(id: "2", role: .user, text: "幫我看一下 CI"),
            RemoteMessage(id: "3", role: .tool, text: "Bash: gh pr checks"),
            RemoteMessage(id: "4", role: .assistant, text: block),
            RemoteMessage(id: "5", role: .assistant, text: "全綠了。"),
        ]
        let shown = Reaction.apply(messages)
        #expect(shown.map(\.id) == ["1", "2", "3", "5"])
        #expect(shown[1].reaction == "🫡")
        #expect(shown[0].reaction == nil)
    }

    @Test func theHistoryCarriesIt() throws {
        let lines = [
            #"{"type":"user","uuid":"u1","message":{"role":"user","content":"收到了嗎"}}"#,
            #"{"type":"assistant","uuid":"a1","message":{"role":"assistant","content":[{"type":"text","text":"```agent\n{\"type\": \"react\", \"emoji\": \"👀\"}\n```"}]}}"#,
        ]
        let history = Transcript.history(jsonl: Data(lines.joined(separator: "\n").utf8))
        #expect(history.messages.count == 1)
        #expect(history.messages.first?.reaction == "👀")
    }
}
