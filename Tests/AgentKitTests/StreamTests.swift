import Foundation
import Testing
@testable import AgentKit

@Test func readsTextToolsAndTheEnd() {
    let assistant = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Hi"},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"date"}}]}}"#
    #expect(StreamEvent.parse(assistant) == [.text("Hi"), .tool(id: "t1", name: "Bash", summary: "", input: "date")])
    let described = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"cd ~ && cp /var/lib/x y","description":"Copy the state file"}}]}}"#
    #expect(StreamEvent.parse(described) == [.tool(id: "t2", name: "Bash", summary: "Copy the state file", input: "cd ~ && cp /var/lib/x y")])
    let result = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"Mon","is_error":false}]}}"#
    #expect(StreamEvent.parse(result) == [.toolResult(id: "t1", text: "Mon", failed: false)])
    #expect(StreamEvent.parse(#"{"type":"result","is_error":true}"#) == [.done(failed: true)])
    #expect(StreamEvent.parse(#"{"type":"system","subtype":"init","session_id":"s","model":"m"}"#) == [.ready(session: "s", model: "m")])
    #expect(StreamEvent.parse("not json").isEmpty)
    let thinking = #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"Checking.","signature":"s"},{"type":"thinking","thinking":"","signature":"s"}]}}"#
    #expect(StreamEvent.parse(thinking) == [.thinking("Checking.")])
    #expect(StreamEvent.parse(#"{"type":"prompt_suggestion","suggestion":"Make it take a name argument"}"#)
        == [.suggestion("Make it take a name argument")])
}

@Test func readsAPermissionRequestAndAnswersIt() throws {
    let line = #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Write","input":{"file_path":"/tmp/a","content":"hi"},"description":"a"}}"#
    let events = StreamEvent.parse(line)
    guard case .ask(let id, let tool, let summary, let input)? = events.first else { Issue.record("no ask"); return }
    #expect(id == "r1" && tool == "Write" && summary == "a")
    let answer = try JSONDecoder().decode(JSON.self, from: Data(StreamInput.answer(request: id, allow: true, input: input).utf8))
    #expect(answer["response"]?["request_id"]?.string == "r1")
    #expect(answer["response"]?["response"]?["behavior"]?.string == "allow")
    #expect(answer["response"]?["response"]?["updatedInput"]?["content"]?.string == "hi")
    let deny = try JSONDecoder().decode(JSON.self, from: Data(StreamInput.answer(request: id, allow: false, input: input).utf8))
    #expect(deny["response"]?["response"]?["behavior"]?.string == "deny")
}

@Test func readsAModPanel() {
    let line = ##"{"type":"control_response","response":{"subtype":"success","request_id":"p1","response":{"tree":{"type":"Box","props":{"borderStyle":"round"},"children":[{"type":"Text","props":{"color":"#8e7ba8"},"children":["CPU ",9]}]}}}}"##
    guard case .panel(let id, let tree)? = StreamEvent.parse(line).first else { Issue.record("no panel"); return }
    #expect(id == "p1")
    #expect(tree.plain == "CPU 9")
    #expect(StreamEvent.parse(#"{"type":"system","subtype":"ui_invalidate"}"#) == [.invalidate])
}

@Test func writesInputLines() throws {
    let message = try JSONDecoder().decode(JSON.self, from: Data(StreamInput.message("hi \"there\"").utf8))
    #expect(message["message"]?["content"]?.string == "hi \"there\"")
    let render = try JSONDecoder().decode(JSON.self, from: Data(StreamInput.render(id: "p", client: "agent", component: "AbovePrompt", columns: 120, rows: 40).utf8))
    #expect(render["request"]?["subtype"]?.string == "ui_render")
    #expect(render["request"]?["surface"]?.string == "desktop")
    #expect(render["request"]?["viewport"]?["columns"]?.number == 120)
}

@Test func partialMessages() {
    #expect(StreamEvent.parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Hello there"}}}"#) == [.textDelta("Hello there")])
    #expect(StreamEvent.parse(#"{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Plan"}}}"#) == [.thinkingDelta("Plan")])
    #expect(StreamEvent.parse(#"{"type":"stream_event","event":{"type":"message_stop"}}"#).isEmpty)
}

@Test func slashCommands() {
    let line = #"{"type":"system","subtype":"init","session_id":"s","model":"m","slash_commands":["compact","doctor","hum:panel"],"terminal_slash_commands":["doctor"]}"#
    #expect(StreamEvent.parse(line) == [.ready(session: "s", model: "m"), .commands(["compact", "hum:panel"])])
}

@Test func leavesOutSubagentsAndTheHarnessTurns() {
    let sub = #"{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"content":[{"type":"text","text":"pong"}]}}"#
    #expect(StreamEvent.parse(sub).isEmpty)
    let subResult = #"{"type":"user","parent_tool_use_id":"toolu_1","message":{"content":[{"type":"tool_result","tool_use_id":"t2","content":"x"}]}}"#
    #expect(StreamEvent.parse(subResult).isEmpty)
    let main = #"{"type":"assistant","parent_tool_use_id":null,"message":{"content":[{"type":"text","text":"Hi"}]}}"#
    #expect(StreamEvent.parse(main) == [.text("Hi")])
    let notice = #"{"type":"user","isReplay":true,"uuid":"u1","message":{"content":"<task-notification>\n<task-id>b1</task-id>\n</task-notification>"}}"#
    #expect(StreamEvent.parse(notice).isEmpty)
    let said = #"{"type":"user","isReplay":true,"uuid":"u2","message":{"content":"<task-notifications> are what I want"}}"#
    #expect(StreamEvent.parse(said).count == 1)
}
