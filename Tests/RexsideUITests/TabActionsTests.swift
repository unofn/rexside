import Foundation
import Testing
import RexsideCore
import RexKit
@testable import RexsideUI

/// Records the changes the tab list asks Rex for.
@MainActor
final class RecordingRexCommands: RexCommanding {
    private(set) var performed: [RexCommand] = []
    func perform(_ command: RexCommand) async throws { performed.append(command) }
    var reopenable: [ClosedItem] = []
}

@MainActor
@Suite final class TabActionsTests {
    let model: UIModel
    let commands = RecordingRexCommands()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rexside-tabs-\(UUID().uuidString)")
    var keyboard: [Bool] { keyboardLog.calls }
    let keyboardLog = KeyboardLog()

    final class KeyboardLog { var calls: [Bool] = [] }

    deinit { try? FileManager.default.removeItem(at: dir) }

    init() {
        let env = RexsideEnvironment(["REXSIDE_REX_SERVER": "unix:///nonexistent/rex.sock", "REXSIDE_DATA_DIR": dir.path])
        model = UIModel(services: ServiceWiring.make(env: env))
        model.commands = commands
        let log = keyboardLog
        model.panelKeyboard = { log.calls.append($0) }
    }

    /// `run` performs on a task; wait for it.
    func settle(_ count: Int) async {
        for _ in 0..<200 where commands.performed.count < count { await Task.yield() }
    }

    func tab(_ id: String, agents: [Agent] = [], programs: [TabProgram] = [.shell], blocks: [BlockID]? = nil) -> TabItem {
        TabItem(id: id, sessionID: "s", sessionLabel: "s", title: "title-\(id)", programs: programs,
                blocks: blocks ?? agents.map(\.id) + ["\(id)-sh"], agents: agents)
    }

    @Test func onlyTheUsersServerCountsAsTheirs() {
        #expect(!model.services.env.usesUsersRexServer)
        #expect(RexsideEnvironment([:]).usesUsersRexServer)
    }

    /// Rex.app doesn't report mute in `session.view`; it is read from its preference `Workspace.mutedTabs`.
    @Test func mutedFollowsRexsPreference() {
        #expect(RexLook.mutedWindows([["server": "s", "session": "session:a", "window": "window:1"], ["window": 3]]) == ["window:1"])
        #expect(RexLook.mutedWindows(nil).isEmpty)
        #expect(!model.isMuted(tab("window:1")))
    }

    @Test func idleShellTabsCloseAtOnceOthersAskFirst() async {
        model.requestClose(tab("plain"))
        await settle(1)
        #expect(commands.performed == [.closeTab("plain")])
        #expect(model.tabsUI.confirming == nil)

        let busy = tab("busy", agents: [makeAgent("a", .working)], programs: [.claude])
        model.requestClose(busy)
        #expect(model.tabsUI.confirming == .tab("busy"))
        model.cancelClose()
        #expect(model.tabsUI.confirming == nil)
        model.requestClose(busy)
        model.confirmClose()
        await settle(2)
        #expect(commands.performed == [.closeTab("plain"), .closeTab("busy")])

        // A done agent closes at once (user 2026-12-09); an unread one asks, like Rex.
        let done = tab("done", agents: [makeAgent("d", .done)], programs: [.claude])
        model.requestClose(done)
        await settle(3)
        #expect(commands.performed.last == .closeTab("done"))
        RexLook.shared.forcedUnread = ["d"]
        defer { RexLook.shared.forcedUnread = nil }
        model.requestClose(done)
        #expect(model.tabsUI.confirming == .tab("done"))
        #expect(model.closeDetail(done) == "There's a response you haven't seen")
        model.cancelClose()
    }

    /// Like Rex's "Close Session": it asks only when one of its tabs would (closes can be undone).
    @Test func closingASessionAsksOnlyForWhatATabWould() async {
        let busy = tab("busy", agents: [makeAgent("a", .working)], programs: [.claude])
        let other = TabItem(id: "o", sessionID: "other", sessionLabel: "other", title: "o", programs: [.shell], blocks: ["o-sh"], agents: [])
        #expect(model.closeReason(session: "s", in: [tab("plain"), busy, other]) == model.closeReason(busy))
        #expect(model.closeReason(session: "s", in: [tab("plain"), other]) == nil)
        #expect(model.closeReason(session: "other", in: [busy]) == nil)

        model.requestCloseSession("s")
        await settle(1)
        #expect(model.tabsUI.confirming == nil)
        #expect(commands.performed == [.closeSession("s")])
    }

    /// The bar offers the newest close the server still holds, by the name it had; hidden, it stays away until
    /// the next close.
    @Test func undoBarOffersTheNewestClose() async {
        #expect(model.undoableClose == nil)
        model.requestClose(tab("plain"))
        await settle(1)
        commands.reopenable = [ClosedItem(id: 1, kind: .tab("plain"), session: "s", windows: ["plain"])]
        #expect(model.undoableClose?.id == 1)
        #expect(model.undoBarTitle(model.undoableClose!) == "Closed “title-plain”")
        model.reopenClosed()
        await settle(2)
        #expect(commands.performed.last == .reopenClosed)

        model.dismissUndo()
        #expect(model.undoableClose == nil)
        commands.reopenable.append(ClosedItem(id: 2, kind: .session("s"), session: "s", windows: ["w"]))
        #expect(model.undoableClose?.id == 2)
        #expect(model.undoBarTitle(model.undoableClose!) == "Closed a session")
    }

    @Test func renameTakesTheKeyboardOnceAndGivesItBack() async {
        model.beginRename(.tab("w"), current: "lead")
        #expect(keyboard == [true])
        // Starting another edit while one is open doesn't take it twice.
        model.beginRename(.session("s"), current: "dev")
        #expect(keyboard == [true])
        model.tabsUI.renameText = "  backend  "
        model.commitRename()
        #expect(keyboard == [true, false])
        await settle(1)
        #expect(commands.performed == [.renameSession("s", "backend")])

        // Unchanged: nothing to do. Emptied tab name: back to Rex's own name.
        model.beginRename(.tab("w"), current: "lead")
        model.commitRename()
        model.beginRename(.tab("w"), current: "lead")
        model.tabsUI.renameText = ""
        model.commitRename()
        await settle(2)
        #expect(commands.performed == [.renameSession("s", "backend"), .renameTab("w", nil)])
        // An emptied session name is not sent.
        model.beginRename(.session("s"), current: "dev")
        model.tabsUI.renameText = " "
        model.commitRename()
        model.beginRename(.tab("w"), current: "lead")
        model.cancelRename()
        #expect(keyboard == [true, false, true, false, true, false, true, false, true, false])
        #expect(model.tabsUI.renaming == nil)
    }

    @Test func confirmingAndRenamingExcludeEachOther() {
        model.beginRename(.tab("w"), current: "x")
        model.requestClose(tab("busy", agents: [makeAgent("a", .working)], programs: [.claude]))
        #expect(model.tabsUI.confirming == .tab("busy"))
        #expect(model.tabsUI.renaming == nil)
        #expect(keyboard == [true, false])
        model.beginRename(.tab("w"), current: "x")
        #expect(model.tabsUI.confirming == nil)
        model.cancelRename()
    }

    @Test func editingClearsTheHoverCard() {
        model.hoverCard = HoverCard(tab: "w", rowFrame: .zero)
        model.beginRename(.tab("w"), current: "x")
        #expect(model.hoverCard == nil)
        model.cancelRename()
        model.hoverCard = HoverCard(tab: "w", rowFrame: .zero)
        model.requestCloseSession("s")
        #expect(model.hoverCard == nil)
    }

    @Test func unpinningDropsTheOldAgentPinToo() {
        model.settings.settings.pinnedAgents = ["a", "elsewhere"]
        let t = tab("w", agents: [makeAgent("a", .done)])
        model.migratePinnedAgents(tabs: [t])
        #expect(model.settings.settings.pinnedTabs == ["w"])
        #expect(model.isPinned(t))
        model.togglePin(t)
        #expect(model.settings.settings.pinnedTabs.isEmpty)
        #expect(model.settings.settings.pinnedAgents == ["elsewhere"])
        // So it doesn't come back.
        model.migratePinnedAgents(tabs: [t])
        #expect(!model.isPinned(t))
        model.togglePin(t)
        #expect(model.settings.settings.pinnedTabs == ["w"])
    }

    @Test func clicksElsewhereEndTheEditKeepingTheName() async {
        // Like Finder: asking to close something else keeps the typed name.
        model.beginRename(.tab("w"), current: "lead")
        model.tabsUI.renameText = "统筹"
        model.requestClose(tab("busy", agents: [makeAgent("a", .working)], programs: [.claude]))
        #expect(model.tabsUI.confirming == .tab("busy"))
        // So does starting another rename, without handing the keyboard back in between.
        model.beginRename(.tab("w2"), current: "dev")
        model.tabsUI.renameText = "后端"
        model.beginRename(.session("s"), current: "s")
        model.tabsUI.renameText = "服务"
        // Folding a session may hide the field: it ends the edit and drops a pending close.
        model.tabsUI.confirming = .tab("x")
        model.toggleCollapsed(session: "s")
        #expect(model.tabsUI.renaming == nil)
        #expect(model.tabsUI.confirming == nil)
        #expect(keyboard == [true, false, true, false])
        await settle(3)
        #expect(commands.performed == [.renameTab("w", "统筹"), .renameTab("w2", "后端"), .renameSession("s", "服务")])
    }

    @Test func tabCommandsNameTheirTarget() async {
        let t = tab("w", agents: [makeAgent("a", .done)])
        model.run(.setMuted(t.id, !t.muted))
        model.run(.setUnread(t.id, true))
        model.run(.moveTab(t.id, by: -1))
        model.newTab(in: "no-such-session")
        await settle(4)
        #expect(commands.performed == [.setMuted("w", true), .setUnread("w", true), .moveTab("w", by: -1),
                                       .newTab(session: "no-such-session", cwd: nil)])
    }

    @Test func foldingAndViewAreRemembered() {
        model.toggleCollapsed(session: "s")
        #expect(model.sessionCollapsed("s"))
        model.toggleCollapsed(session: "s")
        #expect(!model.sessionCollapsed("s"))
        model.beginRename(.tab("w"), current: "x")
        model.setSidebarView(.activity)
        #expect(model.settings.settings.sidebarView == .activity)
        // Switching views ends an edit (and gives the keyboard back).
        #expect(model.tabsUI.renaming == nil)
        #expect(keyboard == [true, false])
    }

    @Test func newTabWithoutAnySessionMakesASession() async {
        model.newTabInFocusedSession()
        await settle(1)
        #expect(commands.performed == [.newSession(label: nil, cwd: nil)])
        model.newSession()
        model.run(.showCommandPalette)
        await settle(3)
        #expect(commands.performed.suffix(2) == [.newSession(label: nil, cwd: nil), .showCommandPalette])
    }

    /// The ⊕ on a repo or worktree row: a session in that checkout, named after it.
    @Test func newSessionInARepoOrWorktree() async {
        model.newSession(at: "/code/app/.worktrees/feat", label: "feat")
        await settle(1)
        #expect(commands.performed == [.newSession(label: "feat", cwd: "/code/app/.worktrees/feat")])
    }

    @Test func unreadFollowsRexsRecord() {
        let t = tab("w", agents: [makeAgent("a", .done)])
        RexLook.shared.forcedUnread = ["a"]
        defer { RexLook.shared.forcedUnread = nil }
        #expect(model.isUnread(t))
        #expect(!model.isUnread(tab("other")))
        // Working again: no dot, like Rex.
        #expect(!model.isUnread(tab("w", agents: [makeAgent("a", .working)])))
    }
}
