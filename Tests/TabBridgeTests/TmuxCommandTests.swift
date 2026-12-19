import Testing
import TabBridge
import AgentKit

@Test func aPieceIsLoadedIntoItsOwnBuffer() {
    #expect(TmuxCommand.load(into: TmuxCommand.buffer(1)) == ["load-buffer", "-b", "agent-1", "-"])
    #expect(TmuxCommand.press(.backtab, in: "%1") == ["send-keys", "-t", "%1", "BTab"])
}

@Test func aGuardedCommandChecksAndActsInOneCall() throws {
    let press = try #require(TmuxCommand.guarded([TmuxCommand.press(.enter, in: "%3")], in: "%3", running: "2.1.332"))
    #expect(press == ["if-shell", "-F", "-t", "%3",
                      "#{&&:#{&&:#{==:#{pane_in_mode},0},#{==:#{pane_current_command},2.1.332}},#{&&:#{==:#{pane_input_off},0},#{==:#{synchronize-panes},0}}}",
                      "'send-keys' '-t' '%3' 'Enter'", "select-pane -t %999999999"])
    let paste = [["paste-buffer", "-p", "-r", "-d", "-b", "agent-0", "-t", "%3"], TmuxCommand.enter(in: "%3")]
    let say = try #require(TmuxCommand.guarded(paste, in: "%3", running: "claude", bracketed: true))
    #expect(say[4].contains("#{==:#{bracket_paste_flag},1}"))
    #expect(say[5] == "'paste-buffer' '-p' '-r' '-d' '-b' 'agent-0' '-t' '%3' ; 'send-keys' '-t' '%3' 'Enter'")
}

@Test func aGuardRefusesWhatItCannotQuote() {
    let enter = [TmuxCommand.press(.enter, in: "%3")]
    #expect(TmuxCommand.guarded(enter, in: "main:1", running: "claude") == nil)
    #expect(TmuxCommand.guarded(enter, in: "%3\n", running: "claude") == nil)
    #expect(TmuxCommand.guarded(enter, in: "%3", running: "a,b") == nil)
    #expect(TmuxCommand.guarded(enter, in: "%3", running: "x}") == nil)
    #expect(TmuxCommand.guarded(enter, in: "%3", running: "") == nil)
    #expect(TmuxCommand.guarded([["send-keys", "-l", "it's"]], in: "%3", running: "claude") == nil)
    #expect(TmuxCommand.guarded([["send-keys", "-l", "a\nb"]], in: "%3", running: "claude") == nil)
    #expect(TmuxCommand.guarded([], in: "%3", running: "claude") == nil)
}
