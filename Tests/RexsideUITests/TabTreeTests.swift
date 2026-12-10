import Foundation
import Testing
import RexsideCore
import RexKit
@testable import RexsideUI

/// Tabs for the tests: `tab("a", session: "s1", agents: [...])` has one pane per agent plus `shells` panes.
private func tab(_ id: String, session: String, agents: [Agent] = [], shells: Int = 0, programs: [TabProgram] = [],
                 focused: String? = nil, title: String? = nil) -> TabItem {
    let blocks = agents.map(\.id) + (0..<shells).map { "\(id)-sh\($0)" }
    return TabItem(id: id, sessionID: session, sessionLabel: "label-\(session)", title: title ?? "title-\(id)",
                   programs: programs, blocks: blocks, focusedBlock: focused ?? blocks.first,
                   agents: agents.sorted(by: Agent.overviewOrder))
}

private func agent(_ id: String, _ state: AgentState = .working, tab: String, session: String = "s1",
                   parent: String? = nil, since: Double = 0, app: String = "claude", msg: String? = nil,
                   title: String? = nil) -> Agent {
    Agent(location: BlockLocation(sessionID: session, windowID: tab, blockID: id), sessionLabel: "label-\(session)",
          status: StatusRecord(state: state, app: app, title: title, msg: msg, updatedAt: Date(timeIntervalSince1970: 0)),
          since: Date(timeIntervalSince1970: since),
          spawnedBy: parent.map { BlockLocation(sessionID: "?", windowID: nil, blockID: $0) })
}

private let sessions: [(id: SessionID, label: String)] = [("s1", "label-s1"), ("s2", "label-s2"), ("s3", "label-s3")]

@Suite struct TabTreeTests {
    @Test func sessionsAndTabsInRexOrder() {
        let tabs = [tab("w1", session: "s1", shells: 1), tab("w2", session: "s1", agents: [agent("b2", .blocked, tab: "w2")]),
                    tab("w3", session: "s2", shells: 1)]
        let t = TabTree.build(tabs: tabs, sessions: sessions)
        #expect(t.pinned.isEmpty)
        // s3 has no tabs at all: its title still shows (Rex lists every session).
        #expect(t.sessions.map(\.id) == ["s1", "s2", "s3"])
        #expect(t.sessions.map(\.title) == ["label-s1", "label-s2", "label-s3"])
        // Rex's order, not by urgency.
        #expect(t.sessions[0].rows.map(\.id) == ["w1", "w2"])
        #expect(t.sessions.flatMap(\.rows).allSatisfy { !$0.showSession && $0.children.isEmpty })
    }

    @Test func pinnedTabsGoOnTopInPinOrder() {
        let tabs = [tab("w1", session: "s1", shells: 1), tab("w2", session: "s1", shells: 1), tab("w3", session: "s2", shells: 1)]
        let t = TabTree.build(tabs: tabs, sessions: sessions, pinned: ["w3", "gone", "w1", "w3"])
        #expect(t.pinned.map(\.id) == ["w3", "w1"])
        #expect(t.pinned.allSatisfy { $0.showSession })
        #expect(t.sessions.flatMap(\.rows).map(\.id) == ["w2"])
        // s2's only tab is pinned: its title stays (it carries the session's menu), with nothing under it.
        #expect(t.sessions.map(\.id) == ["s1", "s2", "s3"])
        #expect(t.sessions[1].rows.isEmpty)
    }

    @Test func spawnedTabsNestUnderTheTabOfTheirParentAgent() {
        // lead (w1) spawned w2 in its own session and w3 in another; w4 is unrelated.
        let tabs = [tab("w1", session: "s1", agents: [agent("a1", tab: "w1")]),
                    tab("w2", session: "s1", agents: [agent("a2", tab: "w2", parent: "a1")]),
                    tab("w3", session: "s2", agents: [agent("a3", tab: "w3", session: "s2", parent: "a1")]),
                    tab("w4", session: "s2", shells: 1)]
        let t = TabTree.build(tabs: tabs, sessions: sessions)
        #expect(t.sessions.map(\.id) == ["s1", "s2", "s3"])
        let lead = t.sessions[0].rows
        #expect(lead.map(\.id) == ["w1"])
        // Same session: no title; another session: its label.
        #expect(lead[0].children.map(\.title) == [nil, "label-s2"])
        #expect(lead[0].children.flatMap(\.rows).map(\.id) == ["w2", "w3"])
        #expect(t.sessions[1].rows.map(\.id) == ["w4"])
    }

    @Test func childOfAPinnedTabNestsUnderItInThePinnedGroup() {
        let tabs = [tab("w1", session: "s1", agents: [agent("a1", tab: "w1")]),
                    tab("w2", session: "s2", agents: [agent("a2", tab: "w2", session: "s2", parent: "a1")])]
        let t = TabTree.build(tabs: tabs, sessions: sessions, pinned: ["w1"])
        #expect(t.pinned.map(\.id) == ["w1"])
        #expect(t.pinned[0].children.flatMap(\.rows).map(\.id) == ["w2"])
        #expect(t.sessions.flatMap(\.rows).isEmpty)
        // Both sessions keep their (empty) titles, so their menus stay reachable.
        #expect(t.sessions.map(\.id) == ["s1", "s2", "s3"])
    }

    @Test func aPinnedChildStaysInThePinnedGroupOnly() {
        let tabs = [tab("w1", session: "s1", agents: [agent("a1", tab: "w1")]),
                    tab("w2", session: "s1", agents: [agent("a2", tab: "w2", parent: "a1")])]
        let t = TabTree.build(tabs: tabs, sessions: sessions, pinned: ["w2"])
        #expect(t.pinned.map(\.id) == ["w2"])
        #expect(t.sessions[0].rows.map(\.id) == ["w1"])
        #expect(t.sessions[0].rows[0].children.isEmpty)
    }

    @Test func lineageIgnoresSplitsUnknownParentsAndShellsAndCycles() {
        let tabs = [
            // a2 spawned by a1 in the same tab (a split): no nesting.
            tab("w1", session: "s1", agents: [agent("a1", tab: "w1"), agent("a2", tab: "w1", parent: "a1")], shells: 1),
            // Parent gone, or a block that isn't an agent (a plain shell pane): a root.
            tab("w2", session: "s1", agents: [agent("a3", tab: "w2", parent: "gone")]),
            tab("w3", session: "s1", agents: [agent("a4", tab: "w3", parent: "w1-sh0")], shells: 0),
            // A cycle: both roots.
            tab("w4", session: "s2", agents: [agent("a5", tab: "w4", session: "s2", parent: "a6")]),
            tab("w5", session: "s2", agents: [agent("a6", tab: "w5", session: "s2", parent: "a5")]),
        ]
        let t = TabTree.build(tabs: tabs, sessions: sessions)
        #expect(t.sessions.flatMap(\.rows).map(\.id) == ["w1", "w2", "w3", "w4", "w5"])
        #expect(t.sessions.flatMap(\.rows).allSatisfy { $0.children.isEmpty })
        #expect(TabTree.parents(of: tabs).isEmpty)
    }

    @Test func deepChainsKeepEveryTab() {
        let tabs = (0..<9).map { i in
            tab("w\(i)", session: "s1", agents: [agent("a\(i)", tab: "w\(i)", parent: i == 0 ? nil : "a\(i - 1)")])
        }
        let t = TabTree.build(tabs: tabs, sessions: sessions)
        var count = 0
        func walk(_ n: [TabTree.Node]) { for x in n { count += 1; for c in x.children { walk(c.rows) } } }
        walk(t.sessions.flatMap(\.rows))
        #expect(count == 9)
    }

    @Test func collapsedSessionsKeepTheirTitle() {
        let tabs = [tab("w1", session: "s1", shells: 1), tab("w2", session: "s2", shells: 1)]
        let t = TabTree.build(tabs: tabs, sessions: sessions, collapsed: ["s1"])
        #expect(t.sessions.map(\.collapsed) == [true, false, false])
        #expect(t.sessions[0].rows.map(\.id) == ["w1"])
        // Folded rows don't count for the list animation.
        #expect(!t.signature.contains { $0.contains("|w1|") })
        #expect(t.signature.contains { $0.contains("|w2|") })
    }

    @Test func oldAgentPinsMoveToTheirTabs() {
        let tabs = [tab("w1", session: "s1", agents: [agent("a1", tab: "w1")], shells: 1),
                    tab("w2", session: "s1", agents: [agent("a2", tab: "w2")])]
        #expect(TabTree.migratedPins(pinnedTabs: [], pinnedAgents: ["a2", "gone", "w1-sh0"], tabs: tabs) == ["w2", "w1"])
        #expect(TabTree.migratedPins(pinnedTabs: ["w1"], pinnedAgents: ["a1"], tabs: tabs) == ["w1"])
        #expect(TabTree.migratedPins(pinnedTabs: ["x"], pinnedAgents: [], tabs: tabs) == ["x"])
    }

    // MARK: Activity

    @Test func activityGroupsInRexsOrderWithIdleUnderDone() {
        let tabs = [
            tab("idle", session: "s1", agents: [agent("i", .idle, tab: "idle")]),
            tab("done-old", session: "s1", agents: [agent("d1", .done, tab: "done-old", since: 10)]),
            tab("shell", session: "s1", shells: 1),
            tab("work", session: "s2", agents: [agent("w", .working, tab: "work", session: "s2")]),
            tab("done-new", session: "s2", agents: [agent("d2", .done, tab: "done-new", session: "s2", since: 50)]),
            tab("fail", session: "s2", agents: [agent("f", .error, tab: "fail", session: "s2")]),
            tab("wait", session: "s3", agents: [agent("b", .blocked, tab: "wait", session: "s3")]),
        ]
        let groups = TabTree.activity(tabs: tabs)
        #expect(groups.map(\.state) == [.blocked, .error, .working, .done])
        #expect(groups.map(\.title) == ["Blocked", "Failed", "Working", "Done"])
        // In Chinese, rexside's own words for Rex's groups.
        Localization.$override.withValue(.zhHans) { #expect(groups.map(\.title) == ["等你", "出错", "工作中", "完成"]) }
        // Newest change first, like Rex's list; idle agents are listed under Done (like Rex); tabs without
        // agents aren't in it.
        #expect(groups.map { $0.rows.map(\.id) } == [["wait"], ["fail"], ["work"], ["done-new", "done-old", "idle"]])
    }

    @Test func activityNamesTheParentAgent() {
        let tabs = [tab("w1", session: "s1", agents: [agent("a1", .working, tab: "w1", title: "lead")], title: "zsh"),
                    tab("w2", session: "s2", agents: [agent("a2", .blocked, tab: "w2", session: "s2", parent: "a1")])]
        let rows = TabTree.activity(tabs: tabs).flatMap(\.rows)
        #expect(rows.first { $0.id == "w2" }?.parentTitle == "lead")
        #expect(rows.first { $0.id == "w1" }?.parentTitle == nil)
    }

    /// Rex's Activity lists programs: a split tab focused on its shell ("zsh" in All Tabs) shows its agent's
    /// title and glyph.
    @Test func activityRowShowsTheAgentNotTheFocusedShell() {
        let t = tab("w", session: "s1", agents: [agent("a", .working, tab: "w", app: "codex", title: "排查测试")],
                    shells: 1, programs: [.shell, .codex], focused: "w-sh0", title: "zsh")
        let row = TabTree.activity(tabs: [t]).flatMap(\.rows).first
        #expect(row?.title == "排查测试")
        #expect(row?.program == .codex)
    }

    /// Through the server, closing a session's last tab leaves an empty session; Rex's sidebar never shows
    /// one, so the session goes with it.
    @Test func closingTheLastTabClosesTheSession() {
        func win(_ id: String) -> RexWindow { RexWindow(id: id, label: nil, focusedBlockID: nil, blocks: []) }
        let sessions = [RexSession(id: "one", label: "one", revision: 1, activeWindowID: "a", windows: [win("a")]),
                        RexSession(id: "two", label: "two", revision: 1, activeWindowID: "b", windows: [win("b"), win("c")])]
        #expect(TabTree.closeCommand("a", sessions: sessions) == .closeSession("one"))
        #expect(TabTree.closeCommand("b", sessions: sessions) == .closeTab("b"))
        #expect(TabTree.closeCommand("gone", sessions: sessions) == .closeTab("gone"))
    }

    @Test func compactAgeLikeRex() {
        #expect(TabTree.compactAge(0) == "now")
        #expect(TabTree.compactAge(59) == "now")
        #expect(TabTree.compactAge(-5) == "now")
        #expect(TabTree.compactAge(60) == "1m")
        #expect(TabTree.compactAge(5 * 60 + 59) == "5m")
        #expect(TabTree.compactAge(3600) == "1h")
        #expect(TabTree.compactAge(23 * 3600 + 3599) == "23h")
        #expect(TabTree.compactAge(2 * 86400 + 5) == "2d")
    }

    // MARK: Rows

    @Test func iconsFollowTheFocusedPane() {
        // Rex's programs, focused first: the first two.
        #expect(TabTree.icons(tab("w", session: "s1", programs: [.shell, .claude, .codex])) == [.shell, .claude])
        // Not known yet: guessed from the agents and the other panes.
        let split = tab("w", session: "s1", agents: [agent("c", tab: "w", app: "claude")], shells: 1, focused: "w-sh0")
        #expect(TabTree.icons(split) == [.shell, .claude])
        let codex = tab("w", session: "s1", agents: [agent("x", tab: "w", app: "codex")])
        #expect(TabTree.icons(codex) == [.codex])
        #expect(TabTree.icons(tab("w", session: "s1", shells: 1)) == [.shell])
        #expect(TabTree.icons(tab("w", session: "s1")) == [.shell])
    }

    /// Like Rex: an agent still working or waiting for an answer asks; one that is done or idle doesn't
    /// (user 2026-12-09). Other programs, and ones not read yet, still ask.
    @Test func closingAsksWhileSomethingIsGoingOn() {
        // A pane whose process isn't read yet might run anything.
        #expect(TabTree.closeNeedsConfirm(tab("u", session: "s1", shells: 1, programs: [.unknown])))
        #expect(!TabTree.closeNeedsConfirm(tab("w", session: "s1", shells: 2, programs: [.shell, .shell])))
        #expect(TabTree.closeReason(tab("w", session: "s1", shells: 1, programs: [.other("vim")])) == "vim is still running")
        for state in [AgentState.idle, .done, .error] {
            #expect(!TabTree.closeNeedsConfirm(tab("w", session: "s1", agents: [agent("a", state, tab: "w")], programs: [.claude])))
        }
        for state in [AgentState.working, .blocked] {
            #expect(TabTree.closeNeedsConfirm(tab("w", session: "s1", agents: [agent("a", state, tab: "w")], programs: [.claude])))
        }
        // claude in front without a status record: not known whether it works.
        #expect(TabTree.closeNeedsConfirm(tab("w", session: "s1", shells: 1, programs: [.claude])))
        // Not known what runs there: ask.
        #expect(TabTree.closeNeedsConfirm(tab("w", session: "s1", shells: 1)))
    }
}

@Suite struct UnreadTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func entry(_ block: String, _ offset: Double) -> [String: Any] {
        ["block": block, "date": t0.addingTimeInterval(offset), "record": ""]
    }

    @Test func unreadWhenTheLatestAlertHasNoReceiptAtOrAfterIt() {
        let seen: [String: Any] = [
            "alerted": [entry("read", 0), entry("again", 0), entry("again", 30), entry("never", 5), entry("later", 0)],
            "receipts": [entry("read", 0), entry("again", 0), entry("later", 60), entry("other", 99)],
            "announcements": [["block": "x", "date": t0]],
        ]
        #expect(RexLook.unreadBlocks(activitySeen: seen) == ["again", "never"])
    }

    @Test func toleratesMissingOrOddValues() {
        #expect(RexLook.unreadBlocks(activitySeen: nil).isEmpty)
        // "Mark as Unread" (`Workspace.unreadMarks`) counts like an alert; a later receipt reads it.
        let t0 = Date(timeIntervalSince1970: 1000)
        let marks: [[String: Any]] = [["block": "marked", "date": t0, "server": "x", "session": "s"],
                                      ["block": "readSince", "date": t0]]
        let receipts: [String: Any] = ["receipts": [["block": "readSince", "date": t0.addingTimeInterval(5)]]]
        #expect(RexLook.unreadBlocks(activitySeen: receipts, marks: marks) == ["marked"])
        #expect(RexLook.unreadBlocks(activitySeen: nil, marks: marks) == ["marked", "readSince"])
        #expect(RexLook.unreadBlocks(activitySeen: "x").isEmpty)
        #expect(RexLook.unreadBlocks(activitySeen: ["alerted": [entry("a", 0)]]) == ["a"])
        let odd: [String: Any] = ["alerted": [["block": "a"], ["date": t0], ["block": 3, "date": t0], entry("b", 0)],
                                  "receipts": "nope"]
        #expect(RexLook.unreadBlocks(activitySeen: odd) == ["b"])
    }

    @Test func readsThePlistShapeRexWrites() throws {
        // As CFPreferences hands it over: NSDictionary of NSArrays of NSDictionary with NSDate.
        let plist: NSDictionary = ["alerted": [["block": "b1", "date": t0 as NSDate, "record": ""] as NSDictionary] as NSArray,
                                   "receipts": NSArray()]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        let back = try PropertyListSerialization.propertyList(from: data, format: nil)
        #expect(RexLook.unreadBlocks(activitySeen: back) == ["b1"])
    }

    @Test func focusedTabIsTheSessionsActiveTab() {
        let s = RexSession(id: "s", label: "s", activeWindowID: "w2",
                           windows: [RexWindow(id: "w1"), RexWindow(id: "w2")])
        #expect(RexLook.focusedTab(in: [s], session: "s") == "w2")
        #expect(RexLook.focusedTab(in: [s], session: nil) == nil)
        var stale = s
        stale.activeWindowID = "gone"
        #expect(RexLook.focusedTab(in: [stale], session: "s") == nil)
        let lone = RexSession(id: "l", label: "l", windows: [RexWindow(id: "only")])
        #expect(RexLook.focusedTab(in: [lone], session: "l") == "only")
    }
}
