import Foundation
import Testing
@testable import RexsideCore

/// `RexTabs.build`: one row per Rex tab, named the way Rex.app names it (decisions 9).
@Suite struct TabModelsTests {
    let home = "/Users/me"
    let wid = "window:01a25980-c299-7683-970f-82b2d392e3db"
    var defaultLabel: String { "Window d392e3db" }

    func session(_ windows: [RexWindow], id: String = "session:s", label: String = "work") -> RexSession {
        RexSession(id: id, label: label, windows: windows)
    }

    func window(_ blocks: [BlockID], id: String? = nil, label: String? = nil, focused: BlockID? = nil) -> RexWindow {
        let id = id ?? wid
        return RexWindow(id: id, label: label ?? "Window " + id.suffix(8), focusedBlockID: focused ?? blocks.first,
                         blocks: blocks.map { RexBlock(id: $0, label: "shell", creator: "com.superlogical.terminal",
                                                       flavor: "com.superlogical.terminal.shell") })
    }

    func agent(_ block: BlockID, window: WindowID? = nil, state: AgentState = .working, app: String? = "claude",
               title: String? = nil, terminalTitle: String? = nil, owner: String? = nil, since: Date = Date()) -> Agent {
        let w = window ?? wid
        return Agent(location: BlockLocation(sessionID: "session:s", windowID: w, blockID: block), sessionLabel: "work",
                     windowLabel: "Window " + w.suffix(8), status: StatusRecord(state: state, app: app, title: title, updatedAt: since),
                     since: since, terminalTitle: terminalTitle, titleOwner: owner)
    }

    func build(_ sessions: [RexSession], agents: [Agent] = [], _ terminals: [BlockID: TerminalInfo] = [:]) -> [TabItem] {
        RexTabs.build(sessions: sessions, agents: agents, terminals: terminals, home: home)
    }

    // MARK: Names

    /// A shell tab: Rex shows "zsh ~/Code/usefn/rexside", the directory dimmer. The title zsh set
    /// ("user@host:~/…") is not the name.
    @Test func shellTabIsProcessAndDirectory() throws {
        let t = try #require(build([session([window(["b1"])])], [
            "b1": TerminalInfo(process: "zsh", cwd: "/Users/me/Code/usefn/rexside", title: "me@mac:~/Code/usefn/rexside", titleOwner: "zsh"),
        ]).first)
        #expect(t.title == "zsh")
        #expect(t.detail == "~/Code/usefn/rexside")
        #expect(t.programs == [.shell])
        #expect(t.agents.isEmpty && t.state == nil)
        #expect(!t.muted)
    }

    @Test func aLabelSomeoneChoseWins() throws {
        let w = window(["b1"], label: "lead")
        let t = try #require(build([session([w])], agents: [agent("b1", title: "agent's own")], [
            "b1": TerminalInfo(process: "claude", cwd: "/x", title: "✳ Program title", titleOwner: "claude"),
        ]).first)
        #expect(t.title == "lead")
        #expect(t.detail == nil)
    }

    /// Rex's default label ("Window " + the window ID's last 8 characters) isn't a name; an empty or
    /// missing label neither.
    @Test func defaultEmptyOrMissingLabelsFallThrough() {
        let info = ["b1": TerminalInfo(process: "zsh", cwd: "/tmp")]
        for label in [defaultLabel, "", "  "] {
            #expect(build([session([window(["b1"], label: label)])], info).first?.title == "zsh")
        }
        var noLabel = window(["b1"])
        noLabel.label = nil
        #expect(build([session([noLabel])], info).first?.title == "zsh")
        // "Window" plus some other ID's end is a real name.
        #expect(build([session([window(["b1"], label: "Window 00000000")])], info).first?.title == "Window 00000000")
    }

    @Test func aProgramsTitleWithoutItsSpinner() throws {
        let t = try #require(build([session([window(["b1"])])], agents: [agent("b1", title: "agent's own")], [
            "b1": TerminalInfo(process: "claude", cwd: "/Users/me/x", title: "✳ Fix login", titleOwner: "claude"),
        ]).first)
        #expect(t.title == "Fix login")
        #expect(t.detail == nil)
        #expect(t.programs == [.claude])
    }

    /// A program's title stays set after it exits (seen on the server); with the shell back in front it
    /// isn't the name any more. `login` in front is a program started under login, not a prompt.
    @Test func aTitleLeftByAProgramThatExited() {
        let stale = ["b1": TerminalInfo(process: "zsh", cwd: "/Users/me/a", title: "✳ Build", titleOwner: "Python")]
        let tab = build([session([window(["b1"])])], stale).first
        #expect(tab?.title == "zsh")
        #expect(tab?.detail == "~/a")
        let underLogin = ["b1": TerminalInfo(process: "login", title: "✳ Build", titleOwner: "Python")]
        #expect(build([session([window(["b1"])])], underLogin).first?.title == "Build")
        // Process not read yet: the title counts.
        #expect(build([session([window(["b1"])])], ["b1": TerminalInfo(title: "✳ Build", titleOwner: "Python")]).first?.title == "Build")
    }

    /// No title of its own (or only a shell's): what the agent reports about itself.
    @Test func anAgentWithoutAProgramTitle() {
        let shellTitled = ["b1": TerminalInfo(process: "fake-agent.py", cwd: "/x", title: "me@mac:~", titleOwner: "-zsh")]
        #expect(build([session([window(["b1"])])], agents: [agent("b1", title: "迁移数据库")], shellTitled).first?.title == "迁移数据库")
        #expect(build([session([window(["b1"])])], agents: [agent("b1", app: "codex")], [:]).first?.title == "codex")
        // The agent's own copy of the title counts as well (`Agent.displayTitle`).
        #expect(build([session([window(["b1"])])], agents: [agent("b1", terminalTitle: "⠂ Plan", owner: "codex")], [:])
            .first?.title == "Plan")
    }

    @Test func aProgramWithoutTitleOrAgent() throws {
        let t = try #require(build([session([window(["b1"])])], [
            "b1": TerminalInfo(process: "sleep", cwd: "/Users/me", title: "sleep 100", titleOwner: "zsh"),
        ]).first)
        #expect(t.title == "sleep")
        #expect(t.detail == "~")
        #expect(t.programs == [.other("sleep")])
    }

    @Test func nothingKnownYet() throws {
        let t = try #require(build([session([window(["b1"])])]).first)
        #expect(t.title == "Terminal")
        #expect(t.detail == nil)
        #expect(t.programs == [.unknown])
        // A process without a directory: the name alone.
        let bare = try #require(build([session([window(["b1"])])], ["b1": TerminalInfo(process: "login")]).first)
        #expect(bare.title == "login" && bare.detail == nil)
        // A window without blocks.
        let empty = try #require(build([session([window([])])]).first)
        #expect(empty.title == "Terminal" && empty.programs.isEmpty && empty.location == nil)
    }

    // MARK: Split tabs

    /// One row per tab: the name and the first icon follow the focused pane, the icons of the other panes
    /// follow in layout order, the state is the most urgent pane's.
    @Test func splitTab() throws {
        let w = window(["b1", "b2", "b3"], focused: "b2")
        let early = Date(timeIntervalSince1970: 1000)
        let t = try #require(build([session([w])], agents: [
            agent("b1", state: .working, app: "claude", title: "排查测试"),
            agent("b3", state: .blocked, app: "codex", title: "要授权", since: early),
        ], [
            "b1": TerminalInfo(process: "claude", cwd: "/Users/me/a", title: "✳ 排查测试", titleOwner: "claude"),
            "b2": TerminalInfo(process: "zsh", cwd: "/Users/me/a", title: "me@mac:~/a", titleOwner: "zsh"),
            "b3": TerminalInfo(process: "codex.js", cwd: "/Users/me/a"),
        ]).first)
        #expect(t.title == "zsh")
        #expect(t.detail == "~/a")
        #expect(t.programs == [.shell, .claude, .codex])
        #expect(t.blocks == ["b1", "b2", "b3"])
        #expect(t.focusedBlock == "b2")
        #expect(t.agents.map(\.id) == ["b3", "b1"])
        #expect(t.state == .blocked)
        #expect(t.location == BlockLocation(sessionID: "session:s", windowID: wid, blockID: "b2"))
    }

    @Test func splitTabFocusedOnTheAgent() throws {
        let w = window(["b1", "b2"], focused: "b2")
        let t = try #require(build([session([w])], agents: [agent("b2", app: "codex", title: "改登录")], [
            "b1": TerminalInfo(process: "zsh", cwd: "/tmp"),
            "b2": TerminalInfo(process: "node"),
        ]).first)
        #expect(t.title == "改登录")
        #expect(t.programs == [.codex, .shell])
    }

    /// A focused block that isn't in the window (a stale view) names nothing: the first pane leads.
    @Test func unknownFocusFallsBackToTheFirstPane() {
        let w = window(["b1", "b2"], focused: "gone")
        let tabs = build([session([w])], ["b1": TerminalInfo(process: "zsh"), "b2": TerminalInfo(process: "vim")])
        #expect(tabs.first?.title == "zsh")
        #expect(tabs.first?.programs == [.shell, .other("vim")])
    }

    // MARK: Order

    @Test func sessionsAndTabsInRexsOrder() {
        let a = session([window(["a1"], id: "window:a-000001"), window(["a2"], id: "window:a-000002")], id: "session:a", label: "api")
        let b = session([window(["b1"], id: "window:b-000001")], id: "session:b", label: "login")
        let tabs = build([b, a])
        #expect(tabs.map(\.id) == ["window:b-000001", "window:a-000001", "window:a-000002"])
        #expect(tabs.map(\.sessionID) == ["session:b", "session:a", "session:a"])
        #expect(tabs.map(\.sessionLabel) == ["login", "api", "api"])
        // Agents stay in their own tab.
        let withAgent = build([a], agents: [agent("a2", window: "window:a-000002", title: "x")])
        #expect(withAgent.map(\.agents.count) == [0, 1])
    }

    // MARK: Programs

    @Test func programKinds() {
        let b = RexBlock(id: "b", creator: "com.superlogical.terminal")
        #expect(RexTabs.program(of: b, agent: nil, terminal: TerminalInfo(process: "claude")) == .claude)
        #expect(RexTabs.program(of: b, agent: nil, terminal: TerminalInfo(process: "codex")) == .codex)
        #expect(RexTabs.program(of: b, agent: agent("b", app: "Claude Code"), terminal: TerminalInfo(process: "node")) == .claude)
        #expect(RexTabs.program(of: b, agent: agent("b", app: "fake", owner: "codex"), terminal: nil) == .codex)
        #expect(RexTabs.program(of: b, agent: agent("b", app: "fake-agent"), terminal: TerminalInfo(process: "fake-agent.py"))
                == .other("fake-agent.py"))
        #expect(RexTabs.program(of: b, agent: agent("b", app: "fake-agent"), terminal: nil) == .other("fake-agent"))
        #expect(RexTabs.program(of: b, agent: nil, terminal: TerminalInfo(process: "bash")) == .shell)
        #expect(RexTabs.program(of: b, agent: nil, terminal: TerminalInfo(process: "htop")) == .other("htop"))
        #expect(RexTabs.program(of: b, agent: nil, terminal: nil) == .unknown)
        // A shell whose title an agent set before it exited is a shell again.
        #expect(RexTabs.program(of: b, agent: nil, terminal: TerminalInfo(process: "zsh", title: "x", titleOwner: "claude")) == .shell)
        let other = RexBlock(id: "f", label: "files", creator: "com.superlogical.fs")
        #expect(RexTabs.program(of: other, agent: nil, terminal: nil) == .other("files"))
    }

    // MARK: Helpers

    @Test func processNames() {
        #expect(RexNaming.processName("-zsh") == "zsh")
        #expect(RexNaming.processName("/bin/zsh") == "zsh")
        #expect(RexNaming.processName("zsh") == "zsh")
        #expect(RexNaming.processName("/Users/me/x/scripts/fake-agent.py") == "fake-agent.py")
        #expect(RexNaming.processName("--") == nil)
        #expect(RexNaming.processName("") == nil)
        #expect(RexNaming.processName(nil) == nil)
    }

    @Test func homeIsTilde() {
        #expect(RexNaming.abbreviatingHome("/Users/me/Code/app", home: "/Users/me") == "~/Code/app")
        #expect(RexNaming.abbreviatingHome("/Users/me", home: "/Users/me") == "~")
        #expect(RexNaming.abbreviatingHome("/Users/me/", home: "/Users/me/") == "~/")
        #expect(RexNaming.abbreviatingHome("/Users/me/x", home: "/Users/me/") == "~/x")
        #expect(RexNaming.abbreviatingHome("/Users/meg/x", home: "/Users/me") == "/Users/meg/x")
        #expect(RexNaming.abbreviatingHome("/private/tmp", home: "/Users/me") == "/private/tmp")
        #expect(RexNaming.abbreviatingHome("/x", home: "/") == "/x")
        #expect(RexNaming.abbreviatingHome("/x", home: "") == "/x")
    }
}
