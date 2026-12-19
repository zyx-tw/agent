import Foundation
import Testing
@testable import TabBridge
import AgentKit

// MARK: Typing in parts

@Test func shortWordsGoInOnePart() {
    #expect(ClaudeTUI.parts("hello") == ["hello"])
    #expect(ClaudeTUI.parts("") == [])
}

@Test func longWordsGoInPartsClaudeCodeTakesAsTyped() {
    let text = String(repeating: "字", count: 2000)
    let parts = ClaudeTUI.parts(text)
    #expect(parts.joined() == text)
    #expect(parts.count > 1)
    #expect(parts.allSatisfy { ClaudeTUI.units($0) <= ClaudeTUI.partUnits && $0.utf8.count <= ClaudeTUI.partBytes })
}

@Test func aPartHoldsAtMostTwoLineBreaks() {
    let text = (1...7).map { "line \($0)" }.joined(separator: "\n")
    let parts = ClaudeTUI.parts(text)
    #expect(parts.joined() == text)
    #expect(parts.allSatisfy { $0.filter { $0 == "\n" }.count <= 2 })
}

@Test func aPartNeverSplitsACharacter() {
    let flag = "🇹🇼"
    let text = String(repeating: flag, count: 500)
    let parts = ClaudeTUI.parts(text)
    #expect(parts.joined() == text)
    #expect(parts.allSatisfy { $0.allSatisfy { $0 == Character(flag) } })
}

@Test func tabsCountFour() {
    #expect(ClaudeTUI.units("\t") == 4)
    #expect(ClaudeTUI.units("ab") == 2)
}

// MARK: Reading the screen

private let rule = String(repeating: "─", count: 80)

@Test func anEmptyPromptIsReady() {
    let screen = "● PONG-1\n\(rule)\n❯ \n\(rule)\n  ⏵⏵ bypass permissions on (shift+tab to cycle)\n"
    #expect(ClaudeTUI.screen(screen) == .ready)
}

@Test func aTurnUnderWayIsWorking() {
    let screen = "✢ Marinating… (2s)\n\(rule)\n❯ \n\(rule)\n  ⏵⏵ bypass permissions on (shift+tab to cycle) · esc to interrupt\n"
    #expect(ClaudeTUI.screen(screen) == .working)
}

@Test func aChoiceOnScreenIsADialog() {
    let screen = "\(rule)\n  Ask · Pick\n  Pick one\n  ❯ 1. A\n    2. B\n  ↑/↓ to navigate · Enter to select · Esc to cancel\n"
    #expect(ClaudeTUI.screen(screen) == .dialog)
    let trust = " Quick safety check: Is this a project you created or one you trust?\n ❯ No, exit\n   Yes, I trust this folder\n Enter to confirm · Esc to cancel\n"
    #expect(ClaudeTUI.screen(trust) == .dialog)
}

// MARK: Claude Code's own menus

/// The session file Claude Code 2.1.348 kept while "Fable now runs on usage credits" was on screen.
private let atMenu = Agent(json: Data(#"{"pid":1194194,"sessionId":"358bb789-be70-48fd-a834-78166aa62239","cwd":"/home/alex","startedAt":1797390169000,"version":"2.1.348","kind":"interactive","entrypoint":"cli","status":"waiting","waitingFor":"dialog open","statusUpdatedAt":1797390187085}"#.utf8))!.status

@Test func aMenuThatHoldsATurnIsDeclined() {
    #expect(atMenu == .waiting("dialog open"))
    #expect(ClaudeTUI.menu(atMenu, asked: false, holdsTurn: true, open: 0.2, declined: nil) == .wait)
    #expect(ClaudeTUI.menu(atMenu, asked: false, holdsTurn: true, open: 1, declined: nil) == .decline)
    #expect(ClaudeTUI.menu(atMenu, asked: false, holdsTurn: true, open: 3, declined: 2) == .wait)
    // Esc did not close it.
    #expect(ClaudeTUI.menu(atMenu, asked: false, holdsTurn: true, open: 12, declined: 11) == .handOn)
}

@Test func aMenuThatHoldsNoTurnGoesToThePerson() {
    #expect(ClaudeTUI.menu(atMenu, asked: false, holdsTurn: false, open: 5, declined: nil) == .wait)
    #expect(ClaudeTUI.menu(atMenu, asked: false, holdsTurn: false, open: 10, declined: nil) == .handOn)
    // Claude Code waits for something else it says itself: never Esc.
    #expect(ClaudeTUI.menu(.waiting("input needed"), asked: false, holdsTurn: true, open: 5, declined: nil) == .wait)
    #expect(ClaudeTUI.menu(.waiting("input needed"), asked: false, holdsTurn: true, open: 10, declined: nil) == .handOn)
}

@Test func aHooksQuestionAndAWorkingClaudeAreNoMenu() {
    #expect(ClaudeTUI.menu(atMenu, asked: true, holdsTurn: true, open: 60, declined: nil) == .wait)
    #expect(ClaudeTUI.menu(.working, asked: false, holdsTurn: true, open: 60, declined: nil) == .wait)
    #expect(ClaudeTUI.menu(.other("shell"), asked: false, holdsTurn: false, open: 60, declined: nil) == .wait)
}

@Test func aDeclinedMenusCodeReachesAgentd() throws {
    var reader = ClaudeTUI.Reader(session: "s")
    _ = reader.take(["type": "user", "uuid": "u", "message": ["role": "user", "content": "say ok"]])
    #expect(reader.open)
    let lines = reader.take(["type": "assistant", "uuid": "a", "isApiErrorMessage": true, "apiError": "consent_unanswered", "message": [
        "role": "assistant", "model": "<synthetic>", "content": [["type": "text", "text": "Claude stopped here because Fable 5.2 now requires usage credits."]]]])
    #expect(try #require(lines.first)["apiError"] as? String == "consent_unanswered")
    #expect(reader.refused)
}

@Test func nothingDrawnYetIsStarting() {
    #expect(ClaudeTUI.screen("") == .starting)
    #expect(ClaudeTUI.screen(" ▐▛███▜▌   Claude Code v2.1.340\n") == .starting)
}

// MARK: The transcript as stream-json

private func rows(_ lines: [String]) -> [[String: Any]] {
    lines.map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
}

@Test func assistantRowsAndTheTurnsEndBecomeStreamJSON() {
    var reader = ClaudeTUI.Reader(session: "s1")
    let out = rows([
        #"{"type":"user","uuid":"u1","sessionId":"s1","message":{"role":"user","content":"hi"}}"#,
        #"{"type":"assistant","uuid":"a1","sessionId":"s1","message":{"model":"claude-haiku-5-5","role":"assistant","content":[{"type":"text","text":"PONG-1"}]}}"#,
        #"{"type":"system","subtype":"turn_duration","sessionId":"s1","durationMs":1200}"#,
        #"{"type":"last-prompt","sessionId":"s1"}"#,
    ]).flatMap { reader.take($0) }
    // The person's own message comes back as taken, as `--replay-user-messages` sent it.
    #expect(out.map { $0["type"] as? String } == ["user", "assistant", "result"])
    #expect(out[0]["isReplay"] as? Bool == true)
    #expect(out[1]["session_id"] as? String == "s1")
    #expect(out[2]["subtype"] as? String == "success")
    #expect(out[2]["is_error"] as? Bool == false)
    #expect(out[2]["result"] as? String == "PONG-1")
}

@Test func toolResultsPassAsUserLines() {
    var reader = ClaudeTUI.Reader(session: "s1")
    let out = reader.take(rows([#"{"type":"user","uuid":"u2","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#])[0])
    #expect(out.count == 1)
    #expect(out[0]["type"] as? String == "user")
    #expect(out[0]["isReplay"] == nil)
}

@Test func aLimitRefusalEndsTheTurnAsAnErrorAndSaysSo() {
    var reader = ClaudeTUI.Reader(session: "s1")
    let out = rows([
        #"{"type":"assistant","uuid":"a1","isApiErrorMessage":true,"error":"rate_limit","message":{"model":"<synthetic>","content":[{"type":"text","text":"You've hit your session limit · resets 4:20am (UTC)"}]}}"#,
        #"{"type":"system","subtype":"turn_duration"}"#,
    ]).flatMap { reader.take($0) }
    #expect(out.map { $0["type"] as? String } == ["assistant", "rate_limit_event", "result"])
    #expect((out[1]["rate_limit_info"] as? [String: Any])?["status"] as? String == "rejected")
    #expect(out[2]["is_error"] as? Bool == true)
    #expect((out[2]["result"] as? String)?.contains("hit your") == true)
}

@Test func anInterruptedTurnEnds() {
    var reader = ClaudeTUI.Reader(session: "s1")
    _ = reader.take(rows([#"{"type":"assistant","uuid":"a1","message":{"model":"m","content":[{"type":"tool_use","id":"t","name":"Bash","input":{}}]}}"#])[0])
    let out = reader.take(rows([#"{"type":"user","uuid":"u3","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#])[0])
    #expect(out.last?["type"] as? String == "result")
}

@Test func aTurnEndsOnceWhenTheScreenSaysSoFirst() {
    var reader = ClaudeTUI.Reader(session: "s1")
    _ = reader.take(rows([#"{"type":"assistant","uuid":"a1","message":{"model":"m","content":[{"type":"text","text":"done"}]}}"#])[0])
    let ended = reader.idle()
    #expect(ended?["type"] as? String == "result")
    #expect(reader.take(rows([#"{"type":"system","subtype":"turn_duration"}"#])[0]).isEmpty)
    #expect(reader.idle() == nil)
}

// MARK: Work in the background

private let shellCall = #"{"type":"assistant","uuid":"a1","message":{"model":"m","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ci-wait o/r 1","description":"Wait for CI","run_in_background":true}}]}}"#
private let shellSent = #"{"type":"user","uuid":"u1","toolUseResult":{"stdout":"","backgroundTaskId":"b1"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Command running in background with ID: b1."}]}}"#

private func tasks(_ lines: [[String: Any]]) -> [String]? {
    guard let line = lines.last(where: { $0["subtype"] as? String == "background_tasks_changed" }) else { return nil }
    return (line["tasks"] as? [[String: Any]] ?? []).compactMap { $0["task_id"] as? String }
}

@Test func aShellSentToTheBackgroundIsWaitedOnUntilItsNoticeEndsIt() {
    var reader = ClaudeTUI.Reader(session: "s1")
    #expect(tasks(rows([shellCall]).flatMap { reader.take($0) }) == nil)
    let sent = reader.take(rows([shellSent])[0])
    #expect(tasks(sent) == ["b1"])
    #expect(reader.tasks == [RemoteTask(id: "b1", kind: "local_bash", description: "Wait for CI")])
    // Its notice opens a turn of its own: the work is over.
    let notice = #"{"type":"user","uuid":"u2","origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<status>completed</status>\n</task-notification>"}}"#
    #expect(tasks(reader.take(rows([notice])[0])) == [])
    #expect(reader.tasks.isEmpty)
}

@Test func theEndOfTheWorkSaysHowItEnded() {
    // agentd tells home why the wait of a tab that still says it waits is over.
    var reader = ClaudeTUI.Reader(session: "s1")
    _ = rows([shellCall, shellSent]).flatMap { reader.take($0) }
    let notice = #"{"type":"user","uuid":"u2","origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>\n<task-id>b1</task-id>\n<output-file>/tmp/b1.output</output-file>\n<status>completed</status>\n<summary>Background command \"Wait for CI\" completed (exit code 1)</summary>\n</task-notification>"}}"#
    let told = reader.take(rows([notice])[0])
    let line = told.first { $0["subtype"] as? String == "background_tasks_changed" }
    let ended = line?["ended"] as? [[String: Any]]
    #expect(ended?.count == 1)
    #expect(ended?.first?["task_id"] as? String == "b1")
    #expect(ended?.first?["status"] as? String == "completed")
    #expect(ended?.first?["summary"] as? String == "Background command \"Wait for CI\" completed (exit code 1)")
    #expect(ended?.first?["output_file"] as? String == "/tmp/b1.output")
    // The notice opens the turn, sent back as taken: agentd knows from it that the tab was handed the notice.
    #expect(told.contains { $0["type"] as? String == "user" && $0["isReplay"] as? Bool == true })
    // A later change of the list says nothing of it again.
    _ = rows([shellCall, shellSent]).flatMap { reader.take($0) }
    #expect(reader.tasksChanged()["ended"] == nil)
}

@Test func aNoticeReadInsideATurnEndsTheWorkToo() {
    var reader = ClaudeTUI.Reader(session: "s1")
    _ = rows([shellCall, shellSent]).flatMap { reader.take($0) }
    let queued = #"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>b1</task-id>\n<status>failed</status>\n</task-notification>"}"#
    #expect(tasks(reader.take(rows([queued])[0])) == [])
}

@Test func aShellThatFinishesInTheForegroundIsNoTask() {
    var reader = ClaudeTUI.Reader(session: "s1")
    let out = rows([shellCall, #"{"type":"user","uuid":"u1","toolUseResult":{"stdout":"ok"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#]).flatMap { reader.take($0) }
    #expect(tasks(out) == nil)
    #expect(reader.tasks.isEmpty)
}

@Test func aSubagentAndAMonitorRunUntilTheirEnd() {
    var reader = ClaudeTUI.Reader(session: "s1")
    _ = rows([
        #"{"type":"assistant","uuid":"a1","message":{"model":"m","content":[{"type":"tool_use","id":"t1","name":"Agent","input":{"description":"Survey","prompt":"p"}},{"type":"tool_use","id":"t2","name":"Monitor","input":{"description":"Deploy","command":"x"}}]}}"#,
        #"{"type":"user","uuid":"u1","toolUseResult":{"isAsync":true,"status":"async_launched","agentId":"a9"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"launched"}]}}"#,
        #"{"type":"user","uuid":"u2","toolUseResult":{"taskId":"m1"},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"watching"}]}}"#,
    ]).flatMap { reader.take($0) }
    #expect(reader.tasks.map(\.kind) == ["local_agent", "monitor"])
    // A Monitor's notice of an event carries no status: it watches on.
    _ = reader.take(rows([#"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>m1</task-id>\n<event>deployed</event>\n</task-notification>"}"#])[0])
    #expect(reader.tasks.map(\.id) == ["a9", "m1"])
    _ = reader.take(rows([#"{"type":"queue-operation","operation":"enqueue","content":"<task-notification>\n<task-id>a9</task-id>\n<status>completed</status>\n</task-notification>"}"#])[0])
    #expect(reader.tasks.map(\.id) == ["m1"])
}

@Test func aRestartEndsTheBackgroundWork() {
    var reader = ClaudeTUI.Reader(session: "s1")
    _ = rows([shellCall, shellSent]).flatMap { reader.take($0) }
    let cut = reader.restarted()!
    #expect(tasks([cut]) == [])
    // Marked, so agentd tells home no notice will come for them.
    #expect(cut["agent_cut"] as? Bool == true)
    #expect(reader.restarted() == nil)
}

@Test func aRestartWaitsForTheBackgroundWorkItWouldEnd() {
    // Agentd changed every tab's model at once, and each restart ended a tab's CI wait.
    #expect(!ClaudeTUI.restartDue(changed: true, forced: false, tasks: 1, waited: 60))
    #expect(ClaudeTUI.restartDue(changed: true, forced: false, tasks: 0, waited: 0))
    // Not for ever: a task whose end was never written would hold the change back.
    #expect(ClaudeTUI.restartDue(changed: true, forced: false, tasks: 1, waited: 1200))
    // What already runs is no reason to start again; plugins reloaded or a sign-in are.
    #expect(!ClaudeTUI.restartDue(changed: false, forced: false, tasks: 0, waited: 0))
    #expect(ClaudeTUI.restartDue(changed: false, forced: true, tasks: 0, waited: 0))
}

@Test func aWorkTabsNoteGoesInItsSystemPromptAndHomesVoiceWins() {
    let work = ClaudeTUI.arguments(session: "s1", resume: true, model: nil, settings: "{}", voice: nil, note: "use agent report")
    #expect(work.suffix(2) == ["--append-system-prompt", "use agent report"])
    #expect(!work.contains("--system-prompt-snapshot"))
    let home = ClaudeTUI.arguments(session: "s1", resume: true, model: nil, settings: "{}", voice: "/v.md", note: "use agent report")
    #expect(!home.contains("--append-system-prompt") && home.contains("/v.md"))
}

@Test func agentdsMCPServerIsAddedToThePersonsOwn() {
    let config = #"{"mcpServers":{"agent":{"args":["mcp"],"command":"/k","type":"stdio"}}}"#
    let args = ClaudeTUI.arguments(session: "s1", resume: true, model: nil, settings: "{}", voice: nil, mcp: config)
    #expect(args.contains("--mcp-config") && args[args.firstIndex(of: "--mcp-config")! + 1] == config)
    #expect(!args.contains("--strict-mcp-config"))
    #expect(!ClaudeTUI.arguments(session: "s1", resume: true, model: nil, settings: "{}", voice: nil).contains("--mcp-config"))
}

@Test func aTurnThatChoseToSayNothingEndsWithoutAnError() {
    var reader = ClaudeTUI.Reader(session: "s1")
    let out = rows([
        #"{"type":"user","uuid":"u1","origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>\n<task-id>b0</task-id>\n<status>completed</status>\n</task-notification>"}}"#,
        #"{"type":"assistant","uuid":"a1","isApiErrorMessage":false,"message":{"model":"<synthetic>","content":[{"type":"text","text":"No response requested."}]}}"#,
        #"{"type":"system","subtype":"turn_duration"}"#,
    ]).flatMap { reader.take($0) }
    #expect(!out.contains { $0["type"] as? String == "assistant" })
    #expect(out.last?["is_error"] as? Bool == false)
    #expect(out.last?["result"] as? String == "")
}

// MARK: Knowing a message arrived

@Test func aMessageIsTakenWhenTheTranscriptHoldsItsWords() {
    let typed = ClaudeTUI.Typed(uuid: "x1", words: "Reply with exactly: PONG-1", command: false)
    #expect(typed.taken(by: rows([#"{"type":"user","message":{"role":"user","content":"Reply with exactly: PONG-1"}}"#])[0]))
    #expect(typed.taken(by: rows([#"{"type":"queue-operation","operation":"enqueue","content":"Reply with exactly: PONG-1"}"#])[0]))
    #expect(!typed.taken(by: rows([#"{"type":"user","message":{"role":"user","content":"something else"}}"#])[0]))
    #expect(!typed.taken(by: rows([#"{"type":"queue-operation","operation":"remove","content":"Reply with exactly: PONG-1"}"#])[0]))
}

@Test func aMessageWithPicturesIsTakenByItsWords() {
    let typed = ClaudeTUI.Typed(uuid: "x2", words: "look", command: false)
    #expect(typed.taken(by: rows([#"{"type":"user","message":{"role":"user","content":[{"type":"image","source":{}},{"type":"text","text":"[Image #1] look"}]}}"#])[0]))
}

/// A message with a picture sent while Claude works waits in Claude Code's queue as "[Image #4][image 2] words": the
/// queue row carries the picture's marker before the words agent-tab typed. Seen: not matched, the message was
/// let go after 30 seconds (`agent_unconfirmed`) though Claude Code had taken it, and a client showed it twice.
@Test func aQueuedMessageWithPicturesIsTakenByItsWords() {
    let typed = ClaudeTUI.Typed(uuid: "x4", words: "[image 2] 這張也看一下", command: false)
    #expect(typed.taken(by: rows([#"{"type":"queue-operation","operation":"enqueue","content":"[Image #4][image 2] 這張也看一下"}"#])[0]))
    #expect(!typed.taken(by: rows([#"{"type":"queue-operation","operation":"enqueue","content":"[Image #4][image 2] something else"}"#])[0]))
    // Two pictures: both markers come first. A message of pictures alone has no words, only the markers.
    #expect(typed.taken(by: rows([#"{"type":"queue-operation","operation":"enqueue","content":"[Image #3][Image #4][image 2] 這張也看一下"}"#])[0]))
    let alone = ClaudeTUI.Typed(uuid: "x5", words: "", command: false)
    #expect(alone.taken(by: rows([#"{"type":"queue-operation","operation":"enqueue","content":"[Image #5]"}"#])[0]))
}

@Test func aCommandIsTakenByItsName() {
    let typed = ClaudeTUI.Typed(uuid: "x3", words: "/clear", command: true)
    #expect(typed.taken(by: rows([#"{"type":"user","message":{"role":"user","content":"<command-name>/clear</command-name>\n<command-message>clear</command-message>"}}"#])[0]))
}

// MARK: Starting Claude Code

@Test func theEnvironmentLeavesNoMarkOfAnotherClaudeCode() {
    let kept = ClaudeTUI.environment([
        "HOME": "/home/u", "PATH": "/bin", "CLAUDE_CODE_ENTRYPOINT": "sdk-cli", "CLAUDECODE": "1",
        "CLAUDE_CODE_SESSION_ID": "x", "TMUX": "/tmp/t", "TMUX_PANE": "%1", "AGENT_DIR": "/home/u", "LANG": "C.UTF-8",
        "DBUS_SESSION_BUS_ADDRESS": "unix:path=/run/user/1000/bus", "XDG_RUNTIME_DIR": "/run/user/1000",
    ])
    // A tmux that reaches the user's bus moves its panes out of the tab's cgroup.
    #expect(kept["DBUS_SESSION_BUS_ADDRESS"] == nil)
    #expect(kept["XDG_RUNTIME_DIR"] == nil)
    #expect(kept["HOME"] == "/home/u")
    #expect(kept["AGENT_DIR"] == "/home/u")
    #expect(kept["CLAUDE_CODE_ENTRYPOINT"] == nil)
    #expect(kept["CLAUDECODE"] == nil)
    #expect(kept["CLAUDE_CODE_SESSION_ID"] == nil)
    #expect(kept["TMUX"] == nil)
    #expect(kept["TERM"] == "xterm-256color")
}

@Test func theFlagSettingsSkipTheWarningAndAskThroughTheHook() throws {
    let text = ClaudeTUI.settings(hook: "/bin/agent-tab hook /run/x.sock", effort: "high", plugins: ["a@b": false])
    let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(object["skipDangerousModePermissionPrompt"] as? Bool == true)
    #expect(object["tui"] as? String == "default")
    #expect(object["effortLevel"] as? String == "high")
    #expect((object["enabledPlugins"] as? [String: Bool])?["a@b"] == false)
    let hooks = try #require(object["hooks"] as? [String: Any])
    #expect(hooks["PreToolUse"] != nil)
    #expect(hooks["PermissionRequest"] != nil)
}

@Test func theGateRunsBeforeEveryToolAndNoSettingsFileTurnsItOff() throws {
    let text = ClaudeTUI.settings(hook: "/bin/agent-tab hook /run/x.sock", guard: "/bin/agent-tab guard /run/x.sock", effort: nil,
                                  plugins: nil, home: false, allow: ["Bash(npm test)"])
    let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    #expect(object["disableAllHooks"] as? Bool == false)
    let before = try #require((object["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]])
    let gate = try #require(before.first { ($0["matcher"] as? String) == "*" })
    #expect(((gate["hooks"] as? [[String: Any]])?.first?["command"] as? String) == "/bin/agent-tab guard /run/x.sock")
    // A gate that crashes or runs out of time refuses the call.
    #expect(((gate["hooks"] as? [[String: Any]])?.first?["onFailure"] as? String) == "block")
    let permissions = try #require(object["permissions"] as? [String: Any])
    let deny = try #require(permissions["deny"] as? [String])
    #expect(deny.contains("Read(~/.claude/.credentials.json)") && deny.contains("Read(~/.config/agent/secrets/**)"))
    // A work tab reports and closes its task without asking; filing a task or opening a tab asks the owner.
    let allow = try #require(permissions["allow"] as? [String])
    #expect(allow.contains("mcp__agent__task_done") && allow.contains("Bash(agent report:*)") && allow.contains("Bash(npm test)"))
    #expect(!allow.contains("mcp__agent") && !allow.contains("mcp__agent__task_new") && !allow.contains("mcp__agent__tab_open"))
    // Home runs the host: all of its own tools.
    #expect(ClaudeTUI.baseAllow(home: true).contains("mcp__agent"))
}

@Test func aCallTheGateHandsOnCarriesItsReason() {
    let call: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "Bash", "tool_input": ["command": "rm x"],
                               "agent_guard": "It deletes data: the owner says yes first."]
    let request = ClaudeTUI.canUseTool(call)
    #expect(request["reason"] as? String == "It deletes data: the owner says yes first.")
    #expect(request["requires_user_interaction"] as? Bool == true)
}

@Test func theArgumentsAreTheInteractiveModes() {
    let args = ClaudeTUI.arguments(session: "s1", resume: true, mode: "acceptEdits", model: "fable", settings: "{}", voice: "/h/home.md")
    #expect(!args.contains("-p"))
    #expect(!args.contains { $0.contains("stream-json") })
    #expect(args.contains("--resume"))
    #expect(args.contains("--permission-mode"))
    #expect(args.contains("acceptEdits"))
    #expect(ClaudeTUI.arguments(session: "s1", resume: true, model: nil, settings: "{}", voice: nil).contains("default"))
    #expect(args.contains("--append-system-prompt-file"))
    #expect(ClaudeTUI.arguments(session: "s1", resume: false, model: nil, settings: "{}", voice: nil).contains("--session-id"))
}

// MARK: The hook's answer

@Test func anAnswerBecomesTheHooksDecision() throws {
    let allow = ClaudeTUI.hookOutput(event: "PreToolUse", response: ["behavior": "allow", "updatedInput": ["answers": ["Q": "A"]]])
    let a = try #require(try JSONSerialization.jsonObject(with: Data(allow.utf8)) as? [String: Any])
    let out = try #require(a["hookSpecificOutput"] as? [String: Any])
    #expect(out["permissionDecision"] as? String == "allow")
    #expect((out["updatedInput"] as? [String: Any])?["answers"] != nil)
    let deny = ClaudeTUI.hookOutput(event: "PermissionRequest", response: ["behavior": "deny", "message": "no"])
    let d = try #require(try JSONSerialization.jsonObject(with: Data(deny.utf8)) as? [String: Any])
    let decision = try #require((d["hookSpecificOutput"] as? [String: Any])?["decision"] as? [String: Any])
    #expect(decision["behavior"] as? String == "deny")
    #expect(decision["message"] as? String == "no")
}

@Test func aHookCallBecomesCanUseTool() throws {
    let call: [String: Any] = ["hook_event_name": "PreToolUse", "tool_name": "AskUserQuestion", "tool_use_id": "t9",
                               "tool_input": ["questions": [["question": "Pick one"]]]]
    let request = ClaudeTUI.canUseTool(call)
    #expect(request["subtype"] as? String == "can_use_tool")
    #expect(request["tool_name"] as? String == "AskUserQuestion")
    #expect(request["tool_use_id"] as? String == "t9")
    #expect((request["input"] as? [String: Any])?["questions"] != nil)
}

// MARK: MCP, through Claude Code's own `claude mcp` commands

@Test func theServersListedAreToldAsMcpStatusTellsThem() {
    let list = """
    Checking MCP server health…

    claude.ai Claude Docs: https://docs.example/mcp - ✔ Connected
    claude.ai docs.example.com: https://notes.example/api/mcp - ✘ Failed to connect — HTTP 404: Error POSTing to endpoint
    notes: https://notes.example/mcp (HTTP) - ! Needs authentication
    plugin:demo:utils: uv run --script server.py - ✔ Connected
    wiki: https://wiki.example/_mcp (HTTP) - ⏸ Pending approval (run `claude` to approve)
    local: node a - b.js - Not checked (folder not trusted; run `claude` here to trust it)
    old: https://old.example/mcp (HTTP) - Disabled for this project
    """
    let servers = ClaudeTUI.mcpServers(list)
    #expect(servers.map { $0["name"] as? String } == ["claude.ai Claude Docs", "claude.ai docs.example.com", "notes",
                                                      "plugin:demo:utils", "wiki", "local", "old"])
    #expect(servers.map { $0["status"] as? String } == ["connected", "failed", "needs-auth", "connected", "pending", "pending", "disabled"])
    #expect(servers[1]["error"] as? String == "HTTP 404: Error POSTing to endpoint")
    // Where a server lives is never told: a URL or a command may carry a key.
    #expect(servers.allSatisfy { $0.keys.sorted() == ["name", "status"] || $0.keys.sorted() == ["error", "name", "status"] })
}

@Test func noServersIsAnEmptyListNotAFailure() {
    #expect(ClaudeTUI.mcpServers("No MCP servers configured. Use `claude mcp add` to add a server.\n").isEmpty)
}

@Test func theSignInPageAndWhereTheBrowserComesBackAreReadOffTheScreen() {
    let screen = """
    Starting authentication for "notes"…
    Visit this URL to authorize:
      https://notes.example/oauth/authorize?response_type=code&client_id=c&redirect_uri=http%3A%2F%2Flocalhost%3A53350%2Fcallback&state=s
    Waiting for authorization… (^C to cancel)
    Or paste the redirect URL here:
    """
    let link = ClaudeTUI.signIn(screen)
    #expect(link?.url == "https://notes.example/oauth/authorize?response_type=code&client_id=c&redirect_uri=http%3A%2F%2Flocalhost%3A53350%2Fcallback&state=s")
    #expect(link?.port == 53350)
    #expect(ClaudeTUI.signIn("Starting authentication for \"notes\"…\n") == nil)
}

@Test func theEndOfASignInIsReadOffTheScreen() {
    #expect(ClaudeTUI.signedIn("Or paste the redirect URL here: http://localhost:1/callback?code=x\nAuthenticated with \"notes\". Its tools are now available in Claude Code.\n") == .some(nil))
    #expect(ClaudeTUI.signedIn("Couldn't complete authentication for \"notes\": invalid_grant\n") == .some("Couldn't complete authentication for \"notes\": invalid_grant"))
    #expect(ClaudeTUI.signedIn("Waiting for authorization… (^C to cancel)\n") == nil)
}

@Test func aQueuedMessageTheRunningTurnTookNamesTheIdItIsKeptUnder() {
    // Claude Code writes such a message as an attachment, not a user row: agent-tab reads its id there.
    let typed = ClaudeTUI.Typed(uuid: "phone", words: "好啊 box 加入", command: false)
    let row: [String: Any] = ["type": "attachment", "attachment": [
        "type": "queued_command", "prompt": "好啊 box 加入", "source_uuid": "da761ecb", "commandMode": "prompt",
    ]]
    #expect(typed.absorbed(by: row) == "da761ecb")
    #expect(ClaudeTUI.Typed(uuid: "x", words: "別的", command: false).absorbed(by: row) == nil)
    #expect(typed.absorbed(by: ["type": "user", "uuid": "u"]) == nil)
}

@Test func theModelsComeFromHeadlessModesAnswer() {
    let output = [
        #"{"type":"system","subtype":"init"}"#,
        #"{"type":"control_response","response":{"subtype":"error","request_id":"other","error":"no"}}"#,
        #"{"type":"control_response","response":{"subtype":"success","request_id":"models","response":{"models":[{"value":"claude-fable-5-2","displayName":"Fable 5.2"},{"value":"opus"}]}}}"#,
    ].joined(separator: "\n")
    let models = ClaudeTUI.models(output)
    #expect(models?.compactMap { $0["value"] as? String } == ["claude-fable-5-2", "opus"])
    #expect(ClaudeTUI.models(#"{"type":"control_response","response":{"subtype":"error","request_id":"models","error":"x"}}"#) == nil)
    #expect(ClaudeTUI.models("") == nil)
}

@Test func aDialogHintInLowercaseIsADialog() {
    let screen = """
      This session belongs to another account
      Started as    another account
      Logged in as  someone@example.com (Org)
      ❯ Exit Claude Code
        Change login
        Copy to someone@example.com (Org) and continue
      enter to confirm · esc to exit
    """
    #expect(ClaudeTUI.screen(screen) == .dialog)
    #expect(ClaudeTUI.screen("  ❯ Yes\n    No\n  Enter to confirm · Esc to cancel") == .dialog)
}

@Test func anOldLimitRefusalReadAgainIsNotANewLimit() {
    var reader = ClaudeTUI.Reader(session: "s1")
    let old = #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-01T00:00:00.000Z","isApiErrorMessage":true,"error":"rate_limit","message":{"model":"<synthetic>","content":[{"type":"text","text":"You've hit your weekly limit · resets Dec 17, 5pm"}]}}"#
    let out = rows([old]).flatMap { reader.take($0) }
    #expect(out.map { $0["type"] as? String } == ["assistant"])
    #expect(ClaudeTUI.Reader.recent("2026-12-01T00:00:00.000Z", now: ISO8601DateFormatter().date(from: "2026-12-01T00:01:00Z")!))
    #expect(!ClaudeTUI.Reader.recent("2026-12-01T00:00:00Z", now: ISO8601DateFormatter().date(from: "2026-12-01T00:05:00Z")!))
}

// MARK: The owner's ask rules

@Test func anAskRuleNamesItsToolByName() {
    let rules = ["Bash(touch /tmp/ask-probe-*)", "mcp__notes", "Read(./.env)"]
    #expect(ClaudeTUI.askRule(for: "Bash", in: rules) == "Bash(touch /tmp/ask-probe-*)")
    #expect(ClaudeTUI.askRule(for: "mcp__notes__send", in: rules) == "mcp__notes")
    #expect(ClaudeTUI.askRule(for: "mcp__notesx__send", in: rules) == nil)
    #expect(ClaudeTUI.askRule(for: "Read", in: rules) == "Read(./.env)")
    #expect(ClaudeTUI.askRule(for: "Edit", in: rules) == nil)
    #expect(ClaudeTUI.askRule(for: "Edit", in: ["mcp__x__*"]) == "mcp__x__*")
    #expect(ClaudeTUI.askRule(for: "Edit", in: ["(odd"]) == "(odd")
}

@Test func askRulesAreReadFromEverySettingsFileAboveTheFolder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ask-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: root) }
    let fm = FileManager.default
    for folder in ["/home/.claude", "/config", "/managed/managed-settings.d", "/repo/.claude", "/repo/sub"] {
        try fm.createDirectory(atPath: root + folder, withIntermediateDirectories: true)
    }
    fm.createFile(atPath: root + "/repo/.claude/settings.json", contents: Data(#"{"permissions":{"ask":["Bash(touch *)"]}}"#.utf8))
    fm.createFile(atPath: root + "/repo/.claude/settings.local.json", contents: Data(#"{"permissions":{"deny":["Read"]}}"#.utf8))
    fm.createFile(atPath: root + "/managed/managed-settings.d/a.json", contents: Data(#"{"permissions":{"ask":["WebFetch"]}}"#.utf8))
    fm.createFile(atPath: root + "/config/settings.json", contents: Data(#"{"theme":"dark"}"#.utf8))
    let files = ClaudeTUI.settingsFiles(cwd: root + "/repo/sub", config: root + "/config", home: root + "/home", managed: root + "/managed")
    #expect(files.contains(root + "/repo/.claude/settings.json"))
    #expect(files.contains(root + "/repo/sub/.claude/settings.local.json"))
    #expect(ClaudeTUI.askRules(files) == ["WebFetch", "Bash(touch *)"])
    // A file that is there but cannot be read as settings may hold a rule: nil, which agentd leaves to the person.
    fm.createFile(atPath: root + "/home/.claude/settings.json", contents: Data("{ not json".utf8))
    #expect(ClaudeTUI.askRules(files) == nil)
    fm.createFile(atPath: root + "/home/.claude/settings.json", contents: Data(#"{"permissions":{"ask":"Bash"}}"#.utf8))
    #expect(ClaudeTUI.askRules(files) == nil)
    let call: [String: Any] = ["hook_event_name": "PermissionRequest", "tool_name": "Bash", "tool_input": ["command": "touch /tmp/x"]]
    #expect(ClaudeTUI.canUseTool(call, askRules: nil)["matched_ask_rule"] != nil)
    #expect(ClaudeTUI.canUseTool(call, askRules: ["Bash(touch *)"])["matched_ask_rule"] as? String == "Bash(touch *)")
    #expect(ClaudeTUI.canUseTool(call, askRules: [])["matched_ask_rule"] == nil)
}

@Test func thePermissionsPanelHearsEveryRuleWithItsFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rules-\(UUID().uuidString)").path
    defer { try? FileManager.default.removeItem(atPath: root) }
    try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    let file = root + "/settings.json"
    FileManager.default.createFile(atPath: file, contents: Data(#"{"permissions":{"allow":["Read"],"ask":["Bash(touch *)"],"deny":["WebFetch"]}}"#.utf8))
    let rules = try #require(ClaudeTUI.permissionRules([file, root + "/missing.json"]))
    #expect(rules.map { "\($0["behavior"]!) \($0["rule"]!)" } == ["deny WebFetch", "ask Bash(touch *)", "allow Read"])
    #expect(rules.allSatisfy { $0["source"] as? String == file })
    FileManager.default.createFile(atPath: file, contents: Data("[]".utf8))
    #expect(ClaudeTUI.permissionRules([file]) == nil)
}
