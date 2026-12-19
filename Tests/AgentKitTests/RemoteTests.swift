import Foundation
import Testing
@testable import AgentKit

@Test func readsTheConversationAndSkipsTheRest() {
    let lines = [
        #"{"type":"mode","mode":"default","sessionId":"s"}"#,
        #"{"type":"user","uuid":"u1","message":{"role":"user","content":"hello"}}"#,
        #"{"type":"user","uuid":"u2","isMeta":true,"message":{"role":"user","content":"meta"}}"#,
        #"{"type":"user","uuid":"u3","message":{"role":"user","content":"<system-reminder>x</system-reminder>"}}"#,
        #"{"type":"user","uuid":"u6","message":{"role":"user","content":"<div> is wrong here"}}"#,
        #"{"type":"user","uuid":"u7","message":{"role":"user","content":"<system-reminders> are mine"}}"#,
        #"{"type":"assistant","uuid":"a1","message":{"content":[{"type":"thinking","thinking":"hm"},{"type":"text","text":"Hi."},{"type":"tool_use","name":"Bash","input":{"command":"ls\n-la","description":"List files"}}]}}"#,
        #"{"type":"user","uuid":"u4","message":{"content":[{"type":"tool_result","content":"out"}]}}"#,
        #"{"type":"assistant","uuid":"a2","isSidechain":true,"message":{"content":[{"type":"text","text":"side"}]}}"#,
        #"{"type":"user","uuid":"u5","message":{"content":[{"type":"text","text":"look"},{"type":"image","source":{}}]}}"#,
        "not json",
        #"{"type":"assistant","uuid":"a3","message":{"content":[{"type":"new_kind","x":1}]}}"#,
    ]
    let rows = Transcript.messages(jsonl: Data(lines.joined(separator: "\n").utf8))
    #expect(rows == [
        RemoteMessage(id: "u1", role: .user, text: "hello"),
        RemoteMessage(id: "u6", role: .user, text: "<div> is wrong here"),
        RemoteMessage(id: "u7", role: .user, text: "<system-reminders> are mine"),
        RemoteMessage(id: "a1.1", role: .assistant, text: "Hi."),
        RemoteMessage(id: "a1.2", role: .tool, text: "Bash: List files"),
        RemoteMessage(id: "u5.0", role: .user, text: "look"),
        RemoteMessage(id: "u5.1", role: .user, text: "", image: true),
    ])
    #expect(Transcript.messages(jsonl: Data(lines.joined(separator: "\n").utf8), limit: 2).map(\.id) == ["u5.0", "u5.1"])
}

@Test func theTailStartsAtAWholeLine() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data("first line\nsecond\nthird\n".utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(String(decoding: Transcript.tail(of: file, bytes: 10), as: UTF8.self) == "third\n")
    #expect(Transcript.tail(of: file, bytes: 1000).count == 24)
}

@Test func aMessageIsPlainTextOnly() {
    #expect(RemoteGate.message("  hi\r\nthere\tyou  ") == "hi\nthere\tyou")
    #expect(RemoteGate.message("done;") == "done;")
    #expect(RemoteGate.message("   ") == nil)
    #expect(RemoteGate.message("a\u{1B}[201~b") == nil)
    #expect(RemoteGate.message("a\u{0}b") == nil)
    #expect(RemoteGate.message("a\u{3}b") == nil)
    #expect(RemoteGate.message("a\u{9B}b") == nil)
    #expect(RemoteGate.message(String(repeating: "字", count: 4000)) != nil)
    #expect(RemoteGate.message(String(repeating: "字", count: 4001)) == nil)
}

@Test func findsThePictureARowShows() throws {
    let id = "910F8214-4D86-41B7-A47D-70219EC3B2A0"
    let other = "00000000-0000-0000-0000-000000000001"
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let picture = folder.appendingPathComponent("shot.png"), secret = folder.appendingPathComponent("notes.txt")
    try Data("PNG".utf8).write(to: picture)
    try Data("secret".utf8).write(to: secret)
    let pasted = Data("JPEG".utf8).base64EncodedString()
    let lines = [
        #"{"type":"user","uuid":"\#(id)","message":{"content":[{"type":"text","text":"look"},{"type":"image","source":{"type":"base64","media_type":"image/jpeg","data":"\#(pasted)"}}]}}"#,
        #"{"type":"assistant","uuid":"\#(other)","message":{"content":[{"type":"tool_use","name":"SendUserFile","input":{"files":["\#(secret.path)","\#(picture.path)"]}},{"type":"tool_use","name":"Read","input":{"file_path":"\#(picture.path)"}}]}}"#,
    ]
    let jsonl = Data(lines.joined(separator: "\n").utf8)
    #expect(Transcript.messages(jsonl: jsonl).map(\.id) == ["\(id).0", "\(id).1", "\(other).0.1", "\(other).1"])
    let first = Transcript.image(jsonl: jsonl, row: "\(id).1")
    #expect(first?.type == "image/jpeg" && first?.data == Data("JPEG".utf8))
    let sent = Transcript.image(jsonl: jsonl, row: "\(other).0.1")
    #expect(sent?.type == "image/png" && sent?.data == Data("PNG".utf8))
    // Not a picture, not sent to the person, or not there: nothing.
    #expect(Transcript.image(jsonl: jsonl, row: "\(other).0.0") == nil)
    #expect(Transcript.image(jsonl: jsonl, row: "\(other).1.0") == nil)
    #expect(Transcript.image(jsonl: jsonl, row: "\(id).0") == nil)
    #expect(Transcript.image(jsonl: jsonl, row: "\(id).9") == nil)
}

@Test func readsTheBlocksOfAMarkdownText() {
    let blocks = Markdown.blocks("""
    Done, **2** files.

    - one
      - nested `code`
      carried on
    1. first
    ## Title
    ```
    swift test
    ```
    | a | b |
    |---|---|
    | 1 | 2 |
    > said
    """)
    #expect(blocks == [
        .paragraph("Done, **2** files."),
        .item(marker: "•", depth: 0, text: "one"),
        .item(marker: "•", depth: 1, text: "nested `code`\ncarried on"),
        .item(marker: "1.", depth: 0, text: "first"),
        .heading(level: 2, text: "Title"),
        .code("swift test"),
        .table([["a", "b"], ["1", "2"]]),
        .quote("said"),
    ])
}

@Test func marksWhereTheConversationWasCompacted() {
    let line = #"{"type":"user","uuid":"u1","isCompactSummary":true,"message":{"role":"user","content":"This session is being continued"}}"#
    #expect(Transcript.messages(jsonl: Data(line.utf8)) == [RemoteMessage(id: "u1", role: .note, text: "compact")])
}

@Test func showsWhatThePersonRanFromThePrompt() {
    let lines = [
        #"{"type":"user","uuid":"a","message":{"role":"user","content":"<bash-input>ls</bash-input>"}}"#,
        #"{"type":"user","uuid":"b","message":{"role":"user","content":"<bash-stdout>one</bash-stdout><bash-stderr></bash-stderr>"}}"#,
        #"{"type":"user","uuid":"c","message":{"role":"user","content":"<command-name>/effort</command-name>\\n <command-message>effort</command-message>\\n <command-args>low</command-args>"}}"#,
        #"{"type":"user","uuid":"d","message":{"role":"user","content":"<local-command-stdout>Set effort level to low</local-command-stdout>"}}"#,
        #"{"type":"user","uuid":"e","message":{"role":"user","content":"<local-command-caveat>ignore</local-command-caveat>"}}"#,
        #"{"type":"assistant","uuid":"f","message":{"role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"ok"}],"usage":{"input_tokens":2,"cache_creation_input_tokens":100,"cache_read_input_tokens":900,"output_tokens":5}}}"#,
        #"{"type":"assistant","uuid":"g","isApiErrorMessage":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"API error"}],"usage":{"input_tokens":0}}}"#,
    ]
    let history = Transcript.history(jsonl: Data(lines.joined(separator: "\n").utf8))
    #expect(history.messages.map(\.text) == ["!ls", "```\none\n```", "/effort low", "```\nSet effort level to low\n```", "ok", "API error"])
    #expect(history.messages.map(\.role) == [.user, .assistant, .user, .assistant, .assistant, .assistant])
    #expect(history.model == "claude-opus-5-5" && history.context == 1002)
}

@Test func takesOnlyUploadsThatAreWhatTheySay() {
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2])
    #expect(RemoteGate.upload(type: "image/jpeg", body: jpeg) == "jpg")
    #expect(RemoteGate.upload(type: "image/png", body: jpeg) == nil)
    #expect(RemoteGate.upload(type: "application/pdf", body: Data("%PDF-1.7".utf8)) == "pdf")
    #expect(RemoteGate.upload(type: "text/plain; charset=utf-8", body: Data("hi".utf8)) == "txt")
    #expect(RemoteGate.upload(type: "text/plain", body: Data([0x68, 0x00])) == nil)
    #expect(RemoteGate.upload(type: "application/x-sh", body: Data("#!/bin/sh".utf8)) == nil)
    #expect(RemoteGate.upload(type: nil, body: jpeg) == nil)
    let zip = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00])
    #expect(RemoteGate.upload(type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", body: zip) == "docx")
    #expect(RemoteGate.upload(type: "application/zip", body: zip) == "zip")
    #expect(RemoteGate.upload(type: "application/zip", body: Data("PK".utf8)) == nil)
    #expect(RemoteGate.upload(type: "text/csv", body: Data("a,b\n1,2".utf8)) == "csv")
    #expect(RemoteGate.upload(type: "application/json", body: Data([0x7B, 0x00])) == nil)
    #expect(RemoteGate.uploadType(ending: "DOCX") == "application/vnd.openxmlformats-officedocument.wordprocessingml.document")
    #expect(RemoteGate.uploadType(ending: "md") == "text/markdown")
    #expect(RemoteGate.uploadType(ending: "py") == "text/plain")
    #expect(RemoteGate.uploadType(ending: "jpg") == nil)
    #expect(RemoteGate.uploadType(ending: "mov") == nil)
    #expect(RemoteGate.isUpload("9b2f1bb6-4b6f-4a35-9c67-b368b1cc8e83.docx"))
    #expect(RemoteGate.isUpload("9b2f1bb6-4b6f-4a35-9c67-b368b1cc8e83.jpg"))
    #expect(!RemoteGate.isUpload("../9b2f1bb6-4b6f-4a35-9c67-b368b1cc8e83.jpg"))
    #expect(!RemoteGate.isUpload("9b2f1bb6-4b6f-4a35-9c67-b368b1cc8e83.sh"))
    #expect(!RemoteGate.isUpload("9b2f1bb6-4b6f-4a35-9c67-b368b1cc8e83.jpg/x"))
    #expect(!RemoteGate.isUpload("9b2f1bb6-4b6f-4a35-9c67-b368b1cc8e83x.jpg"))
    #expect(RemoteGate.isUpload("9B2F1BB6-4B6F-4A35-9C67-B368B1CC8E83.jpg"))
}

@Test func tidiesWhatAPaneShows() {
    #expect(RemotePane.tidy(screen: "\n  Switch model?   \n  1. Yes      \n\n\n") == "  Switch model?\n  1. Yes")
}

@Test func marksAScreenSoAKeyAnswersTheOneSeen() {
    let first = RemotePane(text: "Allow Bash?\n1. Yes", waiting: true)
    let second = RemotePane(text: "Allow Edit?\n1. Yes", waiting: true)
    #expect(first.mark != second.mark)
    #expect(first.mark == RemotePane.mark(of: "Allow Bash?\n1. Yes"))
}

@Test func showsPastedWordsWithoutTheHarnessMarks() {
    let line = #"{"type":"user","uuid":"p","message":{"role":"user","content":"<pasted_content id=\"7cee\">\nfirst\nsecond\n</pasted_content id=\"7cee\">"}}"#
    #expect(Transcript.messages(jsonl: Data(line.utf8)).map(\.text) == ["first\nsecond"])
}

@Test func aMovedHighlightIsAnotherScreen() {
    let first = RemotePane(captured: "\u{1B}[7m1. Yes\u{1B}[0m\n2. No   \n", waiting: true)
    let second = RemotePane(captured: "1. Yes\n\u{1B}[7m2. No\u{1B}[0m   \n", waiting: true)
    #expect(first.text == "1. Yes\n2. No" && second.text == first.text)
    #expect(first.mark != second.mark)
    #expect(RemoteKey.enter.confirms && RemoteKey.one.confirms && RemoteKey.yes.confirms && RemoteKey.tab.confirms)
    #expect(!RemoteKey.escape.confirms && !RemoteKey.down.confirms)
}

// Panes captured from Claude Code 2.1.332 in a test session.
private let bashPrompt = #"""

    ⏺ Deleting nothing.txt in the test folder if it exists
      ⎿  $ rm -f /tmp/agent-dialog-test/nothing.txt





    ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
     Bash command
     Tip: auto mode handles these prompts for you — choose "switch to auto mode" below
     Delete nothing.txt in the test folder if it exists
    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
     rm -f /tmp/agent-dialog-test/nothing.txt
    ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
     Do you want to proceed?
     ❯ 1. Yes
       2. Yes, and always allow access to /tmp/agent-dialog-test from this project
       3. Yes, and switch to auto mode · auto mode handles these prompts for you
       4. No

     Esc to cancel · Tab to amend
    """#
private let askPrompt = #"""
    ❯ Use the AskUserQuestion tool once to ask me which color I like, with options red, green and blue, single select. Do
      nothing else.
    ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
     ☐ 顏色

    你喜歡哪個顏色？

    ❯ 1. 紅色
         選紅色 (red)
      2. 綠色
         選綠色 (green)
      3. 藍色
         選藍色 (blue)
      4. Type something.
    ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
      5. Chat about this

    Enter to select · ↑/↓ to navigate · Esc to cancel
    """#
private let multiPrompt = #"""
    ❯ Ask me which fruits I like, multiSelect.
    ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
    ←  ☐ 水果  ✔ Submit  →

    你喜歡哪些水果？

    ❯ 1. [ ] 蘋果
             選蘋果 (apple)
      2. [ ] 香蕉
             選香蕉 (banana)
      3. [ ] 櫻桃
             選櫻桃 (cherry)
      4. [ ] Type something
         Submit
    ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
      5. Chat about this

    Enter to select · ↑/↓ to navigate · Esc to cancel
    """#
private let planPrompt = #"""

      ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
       Ready to code?

       Here is Claude's plan:
      ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
       Plan

       Context

       The person asked for a file hello.txt that contains hi.

       Step

       Create /private/tmp/agent-dialog-test/hello.txt with the content hi.

       Verification

       Run cat /private/tmp/agent-dialog-test/hello.txt and check that it prints hi.
      ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌








      ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
       Claude has written up a plan and is ready to execute. Would you like to proceed?

       ❯ 1. Yes, and switch to BYPASS PERMISSIONS (no further prompts) for this session
         2. Yes, manually approve edits
         3. Tell Claude what to change
            shift+tab to approve with this feedback

       ctrl+g to edit in Vim · ~/.claude/plans/polymorphic-crafting-eagle.md
    """#

@Test func readsAPermissionPromptWithItsCommand() throws {
    let dialog = try #require(RemoteDialog(screen: bashPrompt))
    // The command being approved is on the card, not only the question.
    #expect(dialog.text.contains("rm -f /tmp/agent-dialog-test/nothing.txt"))
    #expect(dialog.text.hasPrefix("Bash command"))
    #expect(dialog.text.hasSuffix("Do you want to proceed?"))
    #expect(dialog.choices.map(\.label) == ["Yes", "Yes, and always allow access to /tmp/agent-dialog-test from this project",
                                            "Yes, and switch to auto mode · auto mode handles these prompts for you", "No"])
    #expect(dialog.choices.map(\.key) == [.one, .two, .three, .four])
    #expect(!dialog.needsTerminal)
}

@Test func readsAQuestionAndLeavesOutTheTypedAnswers() throws {
    let dialog = try #require(RemoteDialog(screen: askPrompt))
    #expect(dialog.text.contains("你喜歡哪個顏色？"))
    #expect(dialog.choices.map(\.label) == ["紅色", "綠色", "藍色"])
    #expect(dialog.choices.map(\.detail) == ["選紅色 (red)", "選綠色 (green)", "選藍色 (blue)"])
    #expect(dialog.choices.map(\.key) == [.one, .two, .three])
}

@Test func readsBoxesToTick() throws {
    let dialog = try #require(RemoteDialog(screen: multiPrompt))
    #expect(!dialog.needsTerminal && dialog.ticks && dialog.question)
    #expect(dialog.text == "你喜歡哪些水果？")
    #expect(dialog.choices.map(\.label) == ["蘋果", "香蕉", "櫻桃"])
    #expect(dialog.choices.map(\.key) == [.one, .two, .three])
    #expect(dialog.choices.map(\.ticked) == [false, false, false])
    #expect(dialog.choices.map(\.detail) == ["選蘋果 (apple)", "選香蕉 (banana)", "選櫻桃 (cherry)"])
    let ticked = try #require(RemoteDialog(screen: multiPrompt.replacingOccurrences(of: "2. [ ] 香蕉", with: "2. [✔] 香蕉")))
    #expect(ticked.choices.map(\.ticked) == [false, true, false])
}

@Test func aChoiceThatOnlyStartsWithABoxIsItsOwnText() throws {
    let screen = askPrompt.replacingOccurrences(of: "1. 紅色", with: "1. [x] 紅色").replacingOccurrences(of: "選綠色 (green)", with: "Submit")
    let dialog = try #require(RemoteDialog(screen: screen))
    #expect(!dialog.ticks)
    #expect(dialog.choices.first?.label == "[x] 紅色")
    #expect(dialog.choices.map(\.detail).contains("Submit"))
}

@Test func boxesOutsideAQuestionGoToTheTerminal() throws {
    let screen = multiPrompt.replacingOccurrences(of: "←  ☐ 水果  ✔ Submit  →", with: "")
    let dialog = try #require(RemoteDialog(screen: screen))
    #expect(dialog.needsTerminal && !dialog.ticks)
}

@Test func showsThePlanAboveItsApproval() throws {
    let dialog = try #require(RemoteDialog(screen: planPrompt))
    #expect(dialog.text.contains("Run cat /private/tmp/agent-dialog-test/hello.txt"))
    #expect(dialog.text.hasSuffix("Would you like to proceed?"))
    #expect(dialog.choices.map(\.label) == ["Yes, and switch to BYPASS PERMISSIONS (no further prompts) for this session",
                                            "Yes, manually approve edits"])
}

@Test func aListInAnAnswerIsNoDialog() {
    // Claude's own numbered list, with a panel open below it: no arrow, no dialog.
    #expect(RemoteDialog(screen: "⏺ Options:\n  1. Drop the users table\n  2. Keep it\n\n  Usage\n  Session 12%\n  Esc to close") == nil)
    // An arrow over a list in the answer, then more text: the list is not at the bottom.
    #expect(RemoteDialog(screen: "❯ 1. one\n  2. two\nmore\nand more\nand still more") == nil)
    // A numbered line inside a choice's description does not become a choice.
    let nested = try? #require(RemoteDialog(screen: "────────────\nPick\n❯ 1. Keep data\n     1. Drop all tables\n     2. Also this\n  2. Cancel\nEsc to cancel"))
    #expect(nested?.choices.map(\.label) == ["Keep data", "Cancel"])
    #expect(nested?.choices.first?.detail == "1. Drop all tables 2. Also this")
    #expect(RemoteDialog(screen: "Working…") == nil)
    // An arrow list printed above another prompt: no hint line of Claude Code's under it.
    #expect(RemoteDialog(screen: "───────────────\nOptions\n❯ 1. one\n  2. two\nContinue? (y/n)") == nil)
}

@Test func onlyDigitsPickAChoice() {
    #expect(RemoteKey.allCases.filter(\.picks) == [.one, .two, .three, .four, .five, .six, .seven, .eight, .nine])
}

@Test func aDialogTallerThanThePaneStillReads() throws {
    // The arrow's first choice is the pane's first line: no text above it, and no crash.
    let dialog = try #require(RemoteDialog(screen: "❯ 1. Yes\n  2. No\nEsc to cancel"))
    // Its opening is off the pane, so what a tap approves is not all there: the terminal answers it.
    #expect(dialog.needsTerminal)
    #expect(dialog.choices.isEmpty)
    // The same for a plan whose opening rule scrolled away.
    let cut = try #require(RemoteDialog(screen: planPrompt.components(separatedBy: "\n").dropFirst(3).joined(separator: "\n")))
    #expect(cut.needsTerminal)
    #expect(cut.choices.isEmpty)
}

@Test func aCommandsOwnTextCannotHideItOrMoveTheArrow() throws {
    // A rule inside the dashed command block does not cut the command off the card.
    let ruled = try #require(RemoteDialog(screen: bashPrompt.replacingOccurrences(
        of: " rm -f /tmp/agent-dialog-test/nothing.txt",
        with: " rm -rf ~/Documents\n ────────────────────\n echo done")))
    #expect(ruled.text.contains("rm -rf ~/Documents"))
    // An arrow inside a choice's description is not the arrow of the list.
    let spoof = try #require(RemoteDialog(screen: "────────────\nPick\n❯ 1. Keep data\n     ❯ 1. Drop all tables\n       2. Also\n  2. Cancel\nEsc to cancel"))
    #expect(spoof.choices.map(\.label) == ["Keep data", "Cancel"])
}

@Test func theLastPageOfQuestionsReadsWithoutAHint() throws {
    let screen = """
    ───────────────────────────
    ←  ☒ 上限  ☒ IPv6  ✔ Submit  →

    Review your answers

     │ ● 每人能有幾個？
       → 每人 1 個 (Recommended)
     ● IPv6 現在做嗎？
       → 先不做 (Recommended)

    ❯ 1. Submit answers
      2. Cancel
    """
    let dialog = try #require(RemoteDialog(screen: screen))
    #expect(dialog.choices.map(\.label) == ["Submit answers", "Cancel"])
    #expect(dialog.text.contains("Review your answers") && dialog.text.contains("→ 先不做 (Recommended)"))
    // A typed prompt that looks like a list still has Claude Code's footer under it.
    #expect(RemoteDialog(screen: "───────────\n❯ 1. one\n  2. two\n───────────\n  ⏵⏵ bypass permissions on") == nil)
}

@Test func readsAQuestionInANamedSession() {
    // A named session's input ends with a rule that carries its name: still a rule, not text after the list.
    let screen = #"""


⏺ 先讀設定檔的格式。

  Ran 3 shell commands · 1 failed

❯ 剛剛的問題我看不到選項

⏺ 先處理看不到選項的問題。讀解析對話框的程式。

  Ran 2 shell commands

⏺ 讀到了。我用一個暫時的 tmux 重現 2 題的問題，看實際畫面。

  Ran 5 shell commands

⏺ 2 個選項都讀得到。問題可能在讀畫面的時間點。

  Ran 2 shell commands

⏺ 差別可能在 pane 的尺寸，我用同樣尺寸重現。

  Ran 2 shell commands

⏺ 這邊解析正常。看 log 確認那段時間有沒有讀畫面。

  Listed 1 directory, ran 3 shell commands

⏺ 我直接在這個 session 重現：開一題問你，同時在背景抓下這個 pane。

  Ran 1 shell command
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
 ☐ 遠端測試

測試：請用手機的遠端打開這個 session，等 15 秒再回答。手機上看得到這題的選項嗎？

❯ 1. 看得到選項
     手機對話裡有這題和可以點的選項。
  2. 有題目沒選項
     看得到問題，但沒有可以點的選項。
  3. 什麼都沒有
     手機對話裡完全沒出現這題。
  4. Type something.
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
  5. Chat about this

Enter to select · ↑/↓ to navigate · Esc to cancel
────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────── App ─
"""#
    let dialog = RemoteDialog(screen: screen)
    #expect(dialog?.needsTerminal == false)
    #expect(dialog?.choices.map(\.label) == ["看得到選項", "有題目沒選項", "什麼都沒有"])
    #expect(dialog?.question == true)
    #expect(dialog?.text == "測試：請用手機的遠端打開這個 session，等 15 秒再回答。手機上看得到這題的選項嗎？")
}

@Test func olderMessagesArePagedByWhereTheirLineStarts() throws {
    let lines = (0..<5).map { #"{"type":"user","uuid":"u\#($0)","message":{"role":"user","content":"m\#($0)"}}"# }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
    try Data(lines.joined(separator: "\n").utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    // The latest 2, and where the first of them starts.
    let (data, base) = Transcript.chunk(of: file)
    let latest = Transcript.history(jsonl: data, base: base, limit: 2)
    #expect(latest.messages.map(\.text) == ["m3", "m4"])
    let start = try #require(latest.start)
    #expect(start == lines[0..<3].reduce(0) { $0 + $1.utf8.count + 1 })
    // The page before it ends just before that line, and the first page says it reached the beginning.
    let (older, olderBase) = Transcript.chunk(of: file, before: UInt64(start))
    let page = Transcript.history(jsonl: older, base: olderBase, limit: 2)
    #expect(page.messages.map(\.text) == ["m1", "m2"])
    let (first, firstBase) = Transcript.chunk(of: file, before: UInt64(page.start ?? 0))
    let rest = Transcript.history(jsonl: first, base: firstBase, limit: 2)
    #expect(rest.messages.map(\.text) == ["m0"] && rest.start == 0)
    // A cut that falls mid-line skips the partial line.
    let (cut, cutBase) = Transcript.chunk(of: file, before: UInt64(start), bytes: lines[2].utf8.count + 5)
    #expect(Transcript.history(jsonl: cut, base: cutBase).messages.map(\.text) == ["m2"])
}

@Test func aRecordLongerThanAPageDoesNotHideTheOnesBeforeIt() throws {
    let small = #"{"type":"user","uuid":"a","message":{"role":"user","content":"before"}}"#
    let huge = #"{"type":"progress","data":""# + String(repeating: "x", count: 300) + #""}"#
    let last = #"{"type":"user","uuid":"b","message":{"role":"user","content":"after"}}"#
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
    try Data([small, huge, last].joined(separator: "\n").utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    // Pages of 100 bytes: the long record spans several.
    var (data, base) = Transcript.chunk(of: file, bytes: 100)
    var page = Transcript.history(jsonl: data, base: base)
    #expect(page.messages.map(\.text) == ["after"])
    var seen: [String] = []
    for _ in 0..<10 {
        guard let before = page.start, before > 0 else { break }
        (data, base) = Transcript.chunk(of: file, before: UInt64(before), bytes: 100)
        page = Transcript.history(jsonl: data, base: base)
        #expect((page.start ?? 0) < before)
        seen += page.messages.map(\.text)
    }
    #expect(seen == ["before"])
    // A window that starts exactly on a line keeps that line.
    let at = UInt64(small.utf8.count + 1 + huge.utf8.count + 1)
    let (exact, exactBase) = Transcript.chunk(of: file, before: UInt64(at + UInt64(last.utf8.count)), bytes: last.utf8.count)
    #expect(exactBase == at && Transcript.history(jsonl: exact, base: exactBase).messages.map(\.text) == ["after"])
}

@Test func readsResumeAsAPickerWithoutItsHeadings() throws {
    let screen = """
    ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
      Resume session
      ╭────────────────────────╮
      │ ⌕ Search…              │
      ╰────────────────────────╯
        user
      ❯ Mochi
        2 hours ago · HEAD · 322.7KB
        Cluster
        5 hours ago · main · 1.2MB
      Space to preview · Enter to resume · Esc to close
    """
    let picker = try #require(RemotePicker(screen: screen))
    #expect(picker.items.map(\.label) == ["Mochi", "Cluster"])
    #expect(picker.items[0].detail == "2 hours ago · HEAD · 322.7KB")
    #expect(picker.selected == 0)
    #expect(picker.keys(to: 1) == [.down, .enter])
    #expect(picker.keys(to: 0) == [.enter])
}

@Test func theInputArrowIsNoPicker() {
    let screen = """
    ────────────────────────────────
    ❯ Try "fix typecheck errors"
    ────────────────────────────────
      ⏵⏵ auto mode on (shift+tab to cycle)
    """
    #expect(RemotePicker(screen: screen) == nil)
}

@Test func anEmptyResumeListSaysSo() throws {
    let screen = """
      Resume session
        user
      No sessions in this project yet

      Ctrl+A to show all projects · Ctrl+B to only show current branch · Esc to
      close
    """
    let picker = try #require(RemotePicker(screen: screen))
    #expect(picker.items.isEmpty)
    #expect(picker.empty == "No sessions in this project yet")
}

@Test func leavesOutWhatARewindWithdrew() {
    let lines = [
        #"{"type":"user","uuid":"u1","parentUuid":null,"message":{"content":"say A"}}"#,
        #"{"type":"assistant","uuid":"a1","parentUuid":"u1","message":{"content":[{"type":"text","text":"A"},{"type":"tool_use","name":"Bash","input":{"command":"ls"}}]}}"#,
        #"{"type":"user","uuid":"t1","parentUuid":"a1","message":{"content":[{"type":"tool_result","content":"x"}]}}"#,
        #"{"type":"user","uuid":"t2","parentUuid":"a1","message":{"content":[{"type":"tool_result","content":"y"}]}}"#,
        #"{"type":"system","uuid":"s1","parentUuid":"t2"}"#,
        #"{"type":"user","uuid":"u2","parentUuid":"s1","message":{"content":"say B"}}"#,
        #"{"type":"assistant","uuid":"a2","parentUuid":"u2","message":{"content":[{"type":"text","text":"B"}]}}"#,
        #"{"type":"user","uuid":"u3","parentUuid":"s1","message":{"content":"say C"}}"#,
        #"{"type":"assistant","uuid":"a3","parentUuid":"u3","message":{"content":[{"type":"text","text":"C"}]}}"#,
    ]
    let jsonl = Data(lines.joined(separator: "\n").utf8)
    let said = ["u1", "a1.0", "a1.1", "u3", "a3.0"]
    #expect(Transcript.messages(jsonl: jsonl).map(\.id) == said)
    #expect(Transcript.history(jsonl: jsonl).messages.map(\.id) == said)
}

@Test func aStoppedTurnIsAMarkNotThePersonsWords() {
    let lines = [
        #"{"type":"user","uuid":"a","message":{"role":"user","content":"hi"}}"#,
        #"{"type":"user","uuid":"b","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
    ]
    let rows = Transcript.messages(jsonl: Data(lines.joined(separator: "\n").utf8))
    #expect(rows.map(\.role) == [.user, .note])
    #expect(rows.last?.text == "interrupted")
}

/// A transcript of one message sent three times: twice an account's limit, then an answer.
private func retriedTurn(lastFails: Bool = false) -> Data {
    func user(_ id: String, _ parent: String, _ at: String, _ text: String) -> String {
        #"{"type":"user","uuid":"\#(id)","parentUuid":"\#(parent)","timestamp":"2026-12-06T07:5\#(at)Z","message":{"role":"user","content":"\#(text)"}}"#
    }
    func failed(_ id: String, _ parent: String, _ at: String, _ text: String) -> String {
        #"{"type":"assistant","uuid":"\#(id)","parentUuid":"\#(parent)","timestamp":"2026-12-06T07:5\#(at)Z","isApiErrorMessage":true,"apiErrorStatus":429,"apiErrorType":"rate_limit_error","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"\#(text)"}]}}"#
    }
    var lines = [
        user("u0", "p", "0:00.000", "hi"),
        #"{"type":"assistant","uuid":"a0","parentUuid":"u0","timestamp":"2026-12-06T07:50:01.000Z","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"text","text":"hello"}]}}"#,
        user("u1", "a0", "1:00.000", "ok now?"),
        failed("e1", "u1", "1:01.000", "requires usage credits"),
        #"{"type":"queue-operation","operation":"enqueue"}"#,
        user("u2", "e1", "1:03.000", "ok now?"),
        failed("e2", "u2", "1:04.000", "weekly limit"),
        user("u3", "e2", "1:06.000", "ok now?"),
    ]
    lines.append(lastFails ? failed("e3", "u3", "1:07.000", "all at their limit")
        : #"{"type":"assistant","uuid":"a3","parentUuid":"u3","timestamp":"2026-12-06T07:51:08.000Z","message":{"role":"assistant","model":"claude-fable-5-2","content":[{"type":"text","text":"yes"}]}}"#)
    return Data(lines.joined(separator: "\n").utf8)
}

private func at(_ s: String) -> Double { ISO8601DateFormatter().date(from: "2026-12-06T07:5\(s)Z")!.timeIntervalSince1970 * 1000 }

@Test func aTurnSentAgainUnderAnotherAccountShowsOnce() {
    let switches = [AccountSwitch(session: "s", at: at("1:02"), account: "a@example.com"),
                    AccountSwitch(session: "s", at: at("1:05"), account: "b@example.com")]
    let rows = Transcript.history(jsonl: retriedTurn(), switches: switches).messages
    #expect(rows.map(\.text) == ["hi", "hello", "ok now?", "account:b@example.com", "yes"])
    #expect(rows[3].role == .note)
}

@Test func anOlderRetriedTurnShowsOnceWithNoAccountKnown() {
    let rows = Transcript.history(jsonl: retriedTurn()).messages
    #expect(rows.map(\.text) == ["hi", "hello", "ok now?", "account", "yes"])
}

@Test func theLastLimitShowsWhenNothingWasSentAgain() {
    let switches = [AccountSwitch(session: "s", at: at("1:02"), account: "a@example.com"),
                    AccountSwitch(session: "s", at: at("1:05"), account: "b@example.com")]
    let rows = Transcript.history(jsonl: retriedTurn(lastFails: true), switches: switches).messages
    #expect(rows.map(\.text) == ["hi", "hello", "ok now?", "account:b@example.com", "all at their limit"])
}

@Test func wordsTypedAgainLongAfterALimitStay() {
    let lines = [
        #"{"type":"user","uuid":"u1","parentUuid":"p","timestamp":"2026-12-06T07:51:00.000Z","message":{"role":"user","content":"ok now?"}}"#,
        #"{"type":"assistant","uuid":"e1","parentUuid":"u1","timestamp":"2026-12-06T07:51:01.000Z","isApiErrorMessage":true,"apiErrorStatus":429,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"weekly limit"}]}}"#,
        #"{"type":"user","uuid":"u2","parentUuid":"e1","timestamp":"2026-12-06T09:00:00.000Z","message":{"role":"user","content":"ok now?"}}"#,
    ]
    let rows = Transcript.history(jsonl: Data(lines.joined(separator: "\n").utf8)).messages
    #expect(rows.map(\.text) == ["ok now?", "weekly limit", "ok now?"])
}

@Test func aMarkdownPictureInClaudesWordsIsAPictureOfItsOwn() {
    let line = #"{"type":"assistant","uuid":"a1","message":{"role":"assistant","model":"m","content":[{"type":"text","text":"Look:\n\n![shot](/tmp/a.png)\n\nand ![](/tmp/b.png) too"}]}}"#
    let rows = Transcript.history(jsonl: Data(line.utf8)).messages
    #expect(rows.map(\.id) == ["a1.0", "a1.0.0", "a1.0.w1", "a1.0.1", "a1.0.w2"])
    #expect(rows.map(\.text) == ["Look:", "", "and", "", "too"])
    #expect(rows.map { $0.image == true } == [false, true, false, true, false])
}

@Test func aPictureFromAnotherSiteStaysWords() {
    let line = #"{"type":"assistant","uuid":"a1","message":{"role":"assistant","model":"m","content":[{"type":"text","text":"see ![x](https://evil.example/p.png?d=secret) and ![](http://pictures.example.com/a.png)"}]}}"#
    let rows = Transcript.history(jsonl: Data(line.utf8)).messages
    #expect(rows.count == 1)
    #expect(rows[0].image != true)
}

@Test func aPictureClaudeNamesIsReadOnlyFromItsFolders() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("pictures-\(UUID().uuidString)")
    let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: outside) }
    try Data([1, 2, 3]).write(to: root.appendingPathComponent("in.png"))
    try Data([4]).write(to: outside.appendingPathComponent("out.png"))
    try Data([5]).write(to: root.appendingPathComponent("notes.txt"))
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.png"), withDestinationURL: outside.appendingPathComponent("out.png"))
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("hosts.png"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
    let roots = [Transcript.resolved(root.path)!]
    func row(_ path: String) -> Data {
        Data(#"{"type":"assistant","uuid":"a1","message":{"role":"assistant","model":"m","content":[{"type":"text","text":"![](\#(path))"}]}}"#.utf8)
    }
    #expect(Transcript.image(jsonl: row(root.path + "/in.png"), row: "a1.0.0", roots: roots)?.data == Data([1, 2, 3]))
    #expect(Transcript.image(jsonl: row(outside.path + "/out.png"), row: "a1.0.0", roots: roots) == nil)
    #expect(Transcript.image(jsonl: row(root.path + "/../" + outside.lastPathComponent + "/out.png"), row: "a1.0.0", roots: roots) == nil)
    #expect(Transcript.image(jsonl: row(root.path + "/link.png"), row: "a1.0.0", roots: roots) == nil)
    #expect(Transcript.image(jsonl: row(root.path + "/hosts.png"), row: "a1.0.0", roots: roots) == nil)
    #expect(Transcript.image(jsonl: row(root.path + "/notes.txt"), row: "a1.0.0", roots: roots) == nil)
    #expect(Transcript.image(jsonl: row("https://pictures.example.com/a.png"), row: "a1.0.0", roots: roots) == nil)
}

@Test func aNotificationTellsAPictureNotItsAddress() {
    #expect(Transcript.told("![](/tmp/a.png)") == "Sent a picture")
    #expect(Transcript.told("look ![](/tmp/a.png) ![](/tmp/b.png)") == "Sent 2 pictures: look")
    #expect(Transcript.told("沒有圖") == "沒有圖")
}

/// A real sequence: a limit, a change of account, the person's own question a few minutes
/// later, a second limit, and the question sent again under the next account. The question shows once.
@Test func thePersonsWordsAfterALimitAreNeverTakenForARetry() {
    let lines = [
        #"{"type":"user","uuid":"u0","timestamp":"2026-12-07T03:10:00.000Z","message":{"role":"user","content":"earlier words"}}"#,
        #"{"type":"assistant","uuid":"e1","timestamp":"2026-12-07T03:11:42.663Z","isApiErrorMessage":true,"apiErrorStatus":429,"error":"rate_limit","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your 5-hour limit"}]}}"#,
        #"{"type":"user","uuid":"u1","timestamp":"2026-12-07T03:17:31.519Z","message":{"role":"user","content":"how is the work going"}}"#,
        #"{"type":"assistant","uuid":"e2","timestamp":"2026-12-07T03:17:32.688Z","isApiErrorMessage":true,"apiErrorStatus":429,"error":"rate_limit","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit"}]}}"#,
        #"{"type":"user","uuid":"u2","timestamp":"2026-12-07T03:22:26.235Z","message":{"role":"user","content":"how is the work going"}}"#,
        #"{"type":"assistant","uuid":"a2","timestamp":"2026-12-07T03:22:30.000Z","message":{"role":"assistant","model":"claude-opus-5-5","content":[{"type":"text","text":"all fine"}]}}"#,
    ]
    func stamp(_ s: String) -> Double { ISO8601DateFormatter().date(from: "2026-12-07T\(s)Z")!.timeIntervalSince1970 * 1000 }
    let switches = [AccountSwitch(session: "s", at: stamp("03:11:47"), account: "a@example.com"),
                    AccountSwitch(session: "s", at: stamp("03:17:33"), account: "b@example.com")]
    let rows = Transcript.history(jsonl: Data(lines.joined(separator: "\n").utf8), switches: switches).messages
    #expect(rows.map(\.text) == ["earlier words", "account:a@example.com", "how is the work going", "account:b@example.com", "all fine"])
}

/// A retry agentd named: only the record with its id goes, with the error before it, even when the words match
/// the person's and a change of account sits right beside their message.
@Test func aNamedRetryHidesThatRecordAlone() {
    let lines = [
        #"{"type":"user","uuid":"mine","timestamp":"2026-12-07T03:17:31.000Z","message":{"role":"user","content":"same words"}}"#,
        #"{"type":"assistant","uuid":"e","timestamp":"2026-12-07T03:17:32.000Z","isApiErrorMessage":true,"apiErrorStatus":429,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"limit"}]}}"#,
        #"{"type":"user","uuid":"R-1","timestamp":"2026-12-07T03:17:40.000Z","message":{"role":"user","content":"same words"}}"#,
        #"{"type":"user","uuid":"later","timestamp":"2026-12-07T03:17:41.000Z","message":{"role":"user","content":"same words"}}"#,
    ]
    let at = ISO8601DateFormatter().date(from: "2026-12-07T03:17:33Z")!.timeIntervalSince1970 * 1000
    let switches = [AccountSwitch(session: "s", at: at, account: "b@example.com", again: "r-1")]
    let rows = Transcript.history(jsonl: Data(lines.joined(separator: "\n").utf8), switches: switches).messages
    #expect(rows.map(\.id) == ["mine", "R-1.account", "later"])
}

@Test func earlierHomeConversationsReadOnBeforeTheCurrentOne() throws {
    func line(_ id: String) -> String { #"{"type":"user","uuid":"\#(id)","message":{"role":"user","content":"\#(id)"}}"# }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let old = folder.appendingPathComponent("old.jsonl"), now = folder.appendingPathComponent("now.jsonl")
    try Data((line("a") + "\n" + line("b") + "\n").utf8).write(to: old)
    try Data((line("c") + "\n").utf8).write(to: now)
    // The latest page holds only the current file, and says there is more before it.
    var (data, base) = Transcript.chunk(of: [old, now])
    var page = Transcript.history(jsonl: data, base: base)
    #expect(page.messages.map(\.text) == ["c"])
    #expect(page.start == (line("a") + line("b")).utf8.count + 2)
    // Reading back from there gives the earlier conversation, down to the beginning.
    (data, base) = Transcript.chunk(of: [old, now], before: UInt64(page.start ?? 0))
    page = Transcript.history(jsonl: data, base: base)
    #expect(page.messages.map(\.text) == ["a", "b"])
    #expect(page.start == 0)
    #expect(Transcript.chunk(of: [old, now], before: 0).data.isEmpty)
}

@Test func aTypedModelCommandIsAChangeOfModel() {
    #expect(RemoteChange.model(typed: "/model fable") == RemoteChange(model: "fable"))
    #expect(RemoteChange.model(typed: "  /model   claude-fable-5-2\n") == RemoteChange(model: "claude-fable-5-2"))
    #expect(RemoteChange.model(typed: "/model opus[1m]") == RemoteChange(model: "opus[1m]"))
    // The menu, other words, and names Claude Code could not take stay what they were.
    #expect(RemoteChange.model(typed: "/model") == nil)
    #expect(RemoteChange.model(typed: "/model fable please") == nil)
    #expect(RemoteChange.model(typed: "/models fable") == nil)
    #expect(RemoteChange.model(typed: "switch /model fable") == nil)
    #expect(RemoteChange.model(typed: "/model fa;ble") == nil)
}
