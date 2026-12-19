import Foundation
import Testing
@testable import AgentKit

@Test func anAnswerFitsOnlyItsForm() {
    let form = RemoteForm(questions: [
        .init(question: "哪個？", options: [.init(label: "A"), .init(label: "B")]),
        .init(question: "幾個？", options: [.init(label: "1"), .init(label: "2")], multiSelect: true),
    ])
    #expect(RemoteAnswer(seen: "m", answers: ["A", RemoteForm.joined(["1", "2"])]).fits(form))
    #expect(RemoteAnswer(seen: "m", answers: ["要 C", "1"]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["A"]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["A", "  "]).fits(form))
    #expect(!RemoteAnswer(seen: "m", answers: ["A", String(repeating: "字", count: RemoteAnswer.longest + 1)]).fits(form))
    #expect(RemoteForm.joined(["1", "2"]) == "1, 2")
}

@Test func anAnsweredFormStaysAsACardOnTheAgentsSide() {
    let lines = [
        #"{"type":"assistant","uuid":"a","message":{"role":"assistant","content":[{"type":"tool_use","id":"t1","name":"AskUserQuestion","input":{"questions":[{"question":"放哪個版本？","header":"版本","multiSelect":false,"options":[{"label":"新版","description":""},{"label":"對照","description":""}]}]}}]}}"#,
        #"{"type":"user","uuid":"b","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Your questions have been answered"}]},"timestamp":"2026-12-07T08:05:00.000Z","toolUseResult":{"questions":[{"question":"放哪個版本？","header":"版本","multiSelect":false,"options":[]}],"answers":{"放哪個版本？":"新版"}}}"#,
        #"{"type":"user","uuid":"c","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"ok"}]},"toolUseResult":{"stdout":"ok"}}"#,
    ]
    let messages = Transcript.messages(jsonl: Data(lines.joined(separator: "\n").utf8))
    #expect(messages.filter { $0.role != .tool } == [RemoteMessage(id: "b.0", role: .assistant, text: """
        ```agent
        {"at":1796630700000,"icon":"check","items":[{"answer":"新版","title":"版本"}],"type":"answers"}
        ```
        """, at: 1796630700000)])
}

/// Four questions answered in one form are one block, a row per question in the form's order, with
/// "(Recommended)" taken out of the answers.
@Test func aFourQuestionFormIsOneBlock() throws {
    let questions = [("主站", "現在切 (Recommended)"), ("快取", "不用量了 (Recommended)"), ("深色模式", "現在做"), ("外掛", "先不用 (recommended)")]
    let result: [String: Any] = [
        "questions": questions.enumerated().map { ["question": "q\($0.offset)?", "header": $0.element.0, "options": []] },
        "answers": Dictionary(uniqueKeysWithValues: questions.enumerated().map { ("q\($0.offset)?", $0.element.1) }),
    ]
    let record: [String: Any] = [
        "type": "user", "uuid": "f", "timestamp": "2026-12-10T16:43:00.000Z", "toolUseResult": result,
        "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t4", "content": "answered"]]],
    ]
    let line = try JSONSerialization.data(withJSONObject: record)
    let messages = Transcript.messages(jsonl: line)
    #expect(messages.count == 1)
    let text = try #require(messages.first?.text)
    #expect(text.components(separatedBy: "```agent").count == 2)
    #expect(text.contains(#""items":[{"answer":"現在切","title":"主站"},{"answer":"不用量了","title":"快取"},{"answer":"現在做","title":"深色模式"},{"answer":"先不用","title":"外掛"}]"#))
    #expect(!text.contains("Recommended") && !text.contains("recommended"))
}

@Test func recommendedLeavesOptionTitles() {
    #expect(RemoteForm.Option(label: "Now (Recommended)").title == "Now")
    #expect(RemoteForm.Option(label: "Later").title == "Later")
    #expect(RemoteForm.shown("A (Recommended), B") == "A, B")
}

@Test func askUserQuestionsInputIsTheFormBothClientsAnswer() throws {
    let input = try JSONSerialization.jsonObject(with: Data(#"{"questions":[{"question":"哪個？","header":"版本","multiSelect":false,"options":[{"label":"A","description":"新的"},{"label":"B"}]},{"question":"幾個？","multiSelect":true,"options":[{"label":"1"},{"label":"2"}]}]}"#.utf8)) as! [String: Any]
    let form = try #require(RemoteForm(asking: input["questions"] as! [[String: Any]]))
    #expect(form.questions.map(\.question) == ["哪個？", "幾個？"])
    #expect(form.questions[0].options == [.init(label: "A", description: "新的"), .init(label: "B")])
    #expect(form.questions[1].multiSelect)
    #expect(RemoteForm(asking: []) == nil)
    // The options in their order, then words of the person's own; each answer by its question's text.
    #expect(RemoteForm.answer(form.questions[1], picked: ["2", "1"], own: "  三 ") == "1, 2, 三")
    #expect(RemoteForm.answer(form.questions[0], picked: [], own: "") == "")
    #expect(form.answered(["A", " 1, 2 "]) == ["哪個？": "A", "幾個？": "1, 2"])
}

@Test func aStreamJSONValueReadsAsJSONSerializationDoes() throws {
    let json = try JSONDecoder().decode(JSON.self, from: Data(#"{"questions":[{"question":"q","multiSelect":true,"options":[{"label":"A"}]}]}"#.utf8))
    let questions = try #require(json["questions"]?.any as? [[String: Any]])
    #expect(RemoteForm(asking: questions)?.questions.first?.multiSelect == true)
}
