import Foundation
import Testing
import RexsideCore
@testable import RexKit

@Suite struct RexAPIParsingTests {
    @Test func tailLinesDropsBlanksAndPartialFirstLine() {
        let text = "tial line\nfirst\n\n  second  \nthird\n\n\n"
        #expect(RexConnection.tailLines(text, count: 2, dropFirstPartial: true) == ["second", "third"])
        #expect(RexConnection.tailLines(text, count: 10, dropFirstPartial: false) == ["tial line", "first", "second", "third"])
    }

    @Test func tailLinesKeepsTheEndOfOneLongCutLine() {
        #expect(RexConnection.tailLines("\u{FFFD}\u{FFFD}试中文字符", count: 3, dropFirstPartial: true) == ["试中文字符"])
        #expect(RexConnection.tailLines("\u{FFFD}试\n最后", count: 3, dropFirstPartial: true) == ["最后"])
    }

    /// `blob_read` from inside a character returns one U+FFFD per stray byte (seen on Rex 1.0.1: offsets
    /// 1, 2 and 3 bytes into the same text all end at the same byte when each U+FFFD counts as one).
    @Test func resultBytesCountsStrayBytesAsOne() {
        let text = "试\n中文"                                    // 3 + 1 + 6 bytes
        #expect(RexConnection.resultBytes(of: text, readFromAnyOffset: true) == 10)
        #expect(RexConnection.resultBytes(of: "\u{FFFD}\u{FFFD}" + text, readFromAnyOffset: true) == 12)
        #expect(RexConnection.resultBytes(of: "\u{FFFD}" + text, readFromAnyOffset: true) == 11)
        // Later parts start on a character: a U+FFFD there is real text.
        #expect(RexConnection.resultBytes(of: "\u{FFFD}" + text, readFromAnyOffset: false) == 13)
        // At most 3 stray bytes.
        #expect(RexConnection.resultBytes(of: "\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}a", readFromAnyOffset: true) == 13 - 6)
    }

    @Test func parsesProgramStatusRecord() throws {
        let json = try JSONValue.parse(Data(#"{"state":"blocked","kind":"permission","app":"fake","effective_app":"fake","msg":"需要确认","updated_at":"2026-12-08T19:49:46.741182-08:00"}"#.utf8))
        let r = try #require(RexConnection.parseRecord(id: "")(json))
        #expect(r.state == .blocked)
        #expect(r.kind == .permission)
        #expect(r.msg == "需要确认")
        #expect(r.app == "fake")
        #expect(r.ownerPID == nil)
    }

    /// A record left behind by a program that exited (seen on the real Rex) doesn't count.
    @Test func recordsOfExitedProgramsDontCount() throws {
        let json = try JSONValue.parse(Data(#"{"state":"idle","app":"antigravity","effective_app":"antigravity","updated_at":"2026-12-09T18:34:07.526209-08:00","owner":{"pid":39401,"name":"antigravity"}}"#.utf8))
        let gone = try #require(RexConnection.parseRecord(id: "")(json))
        #expect(gone.ownerPID == 39401)
        let running = StatusRecord(id: "r", state: .working, updatedAt: Date(), ownerPID: 7)
        let unowned = StatusRecord(id: "u", state: .done, updatedAt: Date())
        #expect(StatusRecord.running([gone, running, unowned], alive: { $0 == 7 }) == [running, unowned])
    }

    @Test func unknownStateAndKindReadAsIdleAndNone() throws {
        let json = try JSONValue.parse(Data(#"{"state":"thinking","kind":"telepathy","updated_at":"2026-12-08T19:49:46-08:00"}"#.utf8))
        let r = try #require(RexConnection.parseRecord(id: "x")(json))
        #expect(r.state == .idle)
        #expect(r.kind == nil)
        #expect(r.id == "x")
    }

    @Test func parsesSessionView() throws {
        let json = try JSONValue.parse(Data(#"""
        {"revision":3,"session_id":"session:1","label":"work","active_window_id":"window:1",
         "windows":[{"window_id":"window:1","label":"editor","focused_block_id":"block:1",
           "layers":[{"layer_id":"layer:1","kind":"tiled","bounds":[0,0,1,1],"layout":{"rect":[0,0,1,1],"block_id":"block:1"},
             "blocks":[{"block_id":"block:1","label":"shell","creator_name":"com.superlogical.terminal","flavor":"com.superlogical.terminal.shell"}]},
             {"layer_id":"layer:2","kind":"floating","state":"minimized","blocks":[{"block_id":"block:2","creator_name":"com.superlogical.terminal"}]}]}]}
        """#.utf8))
        let v = RexConnection.parseView(json, fallbackID: "x")
        #expect(v.id == "session:1")
        #expect(v.revision == 3)
        #expect(v.windows.first?.blocks.first?.isTerminal == true)
        #expect(v.window(containing: "block:1")?.id == "window:1")
        // A minimized floating layer's block still counts.
        #expect(v.window(containing: "block:2")?.id == "window:1")
    }

    @Test func parsesProcessCwdAndPids() throws {
        let json = try JSONValue.parse(Data(#"""
        {"last_exit":null,"child":{"pid":10,"user_id":0,"name":"login"},
         "foreground":{"pid":30,"user_id":501,"name":"Python","argv0":"python3","script":"/x/fake-agent.py","cwd":"/private/tmp/w"},
         "ancestors":[{"pid":20,"user_id":501,"name":"zsh"},{"pid":10,"user_id":0,"name":"login"}]}
        """#.utf8))
        let p = TerminalProcesses(json)
        #expect(p.cwd == "/private/tmp/w")
        #expect(p.pids == [30, 20, 10])
        #expect(p.foregroundName == "/x/fake-agent.py")
        // At a prompt only `child` may have a cwd.
        let bare = TerminalProcesses(try JSONValue.parse(Data(#"{"last_exit":null,"child":{"pid":5,"user_id":501,"name":"zsh","cwd":"/a"}}"#.utf8)))
        #expect(bare.cwd == "/a")
        #expect(bare.pids == [5])
        // `sudo` (another user's process, no cwd) under the user's shell: the shell's directory.
        let sudo = TerminalProcesses(try JSONValue.parse(Data(#"""
        {"child":{"pid":1,"user_id":0,"name":"login"},"foreground":{"pid":3,"user_id":0,"name":"sudo"},
         "ancestors":[{"pid":2,"user_id":501,"name":"zsh","cwd":"/w/repo"},{"pid":1,"user_id":0,"name":"login"}]}
        """#.utf8)))
        #expect(sudo.cwd == "/w/repo")
        #expect(sudo.pids == [3, 2, 1])
        // A program run under `login` without a shell: nothing readable.
        let login = TerminalProcesses(try JSONValue.parse(Data(
            #"{"child":{"pid":1,"user_id":0,"name":"login"},"foreground":{"pid":1,"user_id":0,"name":"login"}}"#.utf8)))
        #expect(login.cwd == nil)
        // The terminal's own process, for lineage.
        #expect(p.childPID == 10)
        #expect(bare.childPID == 5)
        #expect(TerminalProcesses(try JSONValue.parse(Data(#"{"last_exit":{"code":0}}"#.utf8))).childPID == nil)
    }

    /// `terminal.title` and `title_changed` have the same shape; an empty title is no title.
    @Test func parsesTerminalTitle() throws {
        let t = TerminalTitle(try JSONValue.parse(Data(#"{"title":"✳ 修登录","owner":{"pid":42,"name":"claude"}}"#.utf8)))
        #expect(t == TerminalTitle(title: "✳ 修登录", owner: "claude"))
        let noOwner = TerminalTitle(try JSONValue.parse(Data(#"{"title":"x"}"#.utf8)))
        #expect(noOwner == TerminalTitle(title: "x", owner: nil))
        let empty = TerminalTitle(try JSONValue.parse(Data(#"{"title":"","owner":{"pid":1,"name":"zsh"}}"#.utf8)))
        #expect(empty == TerminalTitle(title: nil, owner: nil))
    }

    /// A block that fails to answer during the initial read is skipped; a lost connection is not.
    @Test func snapshotSkipsRequestErrorsButNotConnectionLoss() {
        #expect(RexMonitor.isSkippable(RexAPIError(code: "internal", message: "x", status: 500)))
        #expect(RexMonitor.isSkippable(RexAPIError(code: "conflict", message: "x", status: 409)))
        #expect(RexMonitor.isSkippable(RexConnectionError.timeout("session.view")))
        #expect(!RexMonitor.isSkippable(RexConnectionError.disconnected("eof")))
        #expect(!RexMonitor.isSkippable(RexConnectionError.notOpen))
        #expect(!RexMonitor.isSkippable(CancellationError()))
    }

}
