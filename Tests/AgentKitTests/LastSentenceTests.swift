import Testing
@testable import AgentKit

struct LastSentenceTests {
    @Test func theLastLineWithWordsWithoutMarkdown() {
        #expect(Transcript.lastSentence("Done.\n\n- **PR #12** merged\n") == "PR #12 merged")
        #expect(Transcript.lastSentence("Steps:\n1. Run `swift test`") == "Run swift test")
        #expect(Transcript.lastSentence("## 結果\n下一步：正在接 webhook。") == "下一步：正在接 webhook。")
    }

    @Test func fencesAndRulesAreNoSentence() {
        #expect(Transcript.lastSentence("Here:\n```\nls\n```") == "ls")
        #expect(Transcript.lastSentence("| a | b |\n|---|---|") == "| a | b |")
        #expect(Transcript.lastSentence("  \n") == "")
    }

    @Test func aLongLineIsCut() {
        let long = String(repeating: "字", count: 200)
        #expect(Transcript.lastSentence(long).count == 161)
    }
}
