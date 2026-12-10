import Foundation
import RexsideCore
import RexKit

/// How the tab list (Rex's sidebar, decisions 9) is laid out. Pure, so it is unit-tested.
///
/// All Tabs: pinned tabs in a "置顶" group on top, then every Rex session in Rex's order with its tabs in
/// Rex's order. A tab whose agent was spawned by an agent in another tab is nested under that tab (lineage,
/// which Rex's own sidebar doesn't show), wherever that tab is, the pinned group included.
///
/// Activity: only tabs with agents, grouped by state in Rex's order (Blocked, Failed, Working, Done; idle
/// agents under Done, as in Rex); newest change first in each group, like Rex's.
struct TabTree: Equatable {
    struct Node: Identifiable, Equatable {
        var id: WindowID { tab.id }
        var tab: TabItem
        /// The row is outside its session's group (pinned): it says which session it is in.
        var showSession: Bool
        /// Tabs spawned from this one, grouped by session.
        var children: [Group]
    }

    struct Group: Identifiable, Equatable {
        var id: String
        var sessionID: SessionID?
        /// nil for children in the same session as their parent.
        var title: String?
        /// Every root of the group, also while it is collapsed (the view hides them).
        var rows: [Node]
        var collapsed = false
    }

    var pinned: [Node]
    var sessions: [Group]

    var isEmpty: Bool { pinned.isEmpty && sessions.isEmpty }

    /// `tabs` in Rex's order (`RexMonitor.tabs`); `sessions` in Rex's order; `pinned` window IDs in the
    /// order they were pinned (stale ones are skipped); `collapsed` session IDs.
    static func build(tabs: [TabItem], sessions: [(id: SessionID, label: String)], pinned: [WindowID] = [],
                      collapsed: Set<SessionID> = []) -> TabTree {
        let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let pins = uniqued(pinned.filter { byID[$0] != nil })
        let pinSet = Set(pins)
        let parentOf = parents(of: tabs)

        var childrenOf: [WindowID: [TabItem]] = [:]
        var roots: [TabItem] = []
        for t in tabs where !pinSet.contains(t.id) {
            if let p = parentOf[t.id] { childrenOf[p, default: []].append(t) } else { roots.append(t) }
        }
        let sessionIndex = Dictionary(sessions.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let labels = Dictionary(sessions.map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })

        func node(_ t: TabItem, showSession: Bool) -> Node {
            Node(tab: t, showSession: showSession, children: groups(childrenOf[t.id] ?? [], under: t))
        }

        func groups(_ list: [TabItem], under parent: TabItem) -> [Group] {
            var order: [SessionID] = []
            var bySession: [SessionID: [TabItem]] = [:]
            for t in list {
                if bySession[t.sessionID] == nil { order.append(t.sessionID) }
                bySession[t.sessionID, default: []].append(t)
            }
            order.sort { (sessionIndex[$0] ?? .max) < (sessionIndex[$1] ?? .max) }
            return order.map { s in
                let members = bySession[s] ?? []
                return Group(id: "\(parent.id)/\(s)", sessionID: s,
                             title: s == parent.sessionID ? nil : (labels[s] ?? members.first?.sessionLabel),
                             rows: members.map { node($0, showSession: false) })
            }
        }

        let pinnedNodes = pins.compactMap { byID[$0] }.map { node($0, showSession: true) }
        // Every session keeps its title, also when all its tabs sit elsewhere (pinned, or nested under the
        // tab that spawned them): the title carries the session's menu (new tab, rename, close).
        let sessionGroups: [Group] = sessions.map { s in
            Group(id: s.id, sessionID: s.id, title: s.label,
                  rows: roots.filter { $0.sessionID == s.id }.map { node($0, showSession: false) },
                  collapsed: collapsed.contains(s.id))
        }
        return TabTree(pinned: pinnedNodes, sessions: sessionGroups)
    }

    /// Each tab's parent tab: the tab holding the agent that spawned one of its agents (the most urgent such
    /// agent first). Parents are looked up among all tabs, pinned ones too; links inside one tab (a split)
    /// and cycles are dropped.
    static func parents(of tabs: [TabItem]) -> [WindowID: WindowID] {
        var tabOfBlock: [BlockID: WindowID] = [:]
        var agentBlocks: Set<BlockID> = []
        for t in tabs {
            for b in t.blocks { tabOfBlock[b] = t.id }
            for a in t.agents { tabOfBlock[a.id] = tabOfBlock[a.id] ?? t.id; agentBlocks.insert(a.id) }
        }
        var direct: [WindowID: WindowID] = [:]
        for t in tabs {
            for a in t.agents {
                guard let p = a.spawnedBy?.blockID, agentBlocks.contains(p), let pt = tabOfBlock[p], pt != t.id else { continue }
                direct[t.id] = pt
                break
            }
        }
        // Keep a link only if following parents up from it never comes back to where it started.
        return direct.filter { child, _ in
            var seen: Set<WindowID> = [child]
            var cur = direct[child]
            while let c = cur {
                if !seen.insert(c).inserted { return false }
                cur = direct[c]
            }
            return true
        }
    }

    /// Changes whenever a shown row moves, appears, disappears or changes state (drives the list animation).
    var signature: [String] {
        var out: [String] = []
        func walk(_ nodes: [Node], _ g: String) {
            for n in nodes {
                out.append("\(g)|\(n.id)|\(n.tab.state?.rawValue ?? "-")")
                for c in n.children { walk(c.rows, c.id) }
            }
        }
        walk(pinned, "pinned")
        for g in sessions {
            out.append("group|\(g.id)|\(g.collapsed)")
            if !g.collapsed { walk(g.rows, g.id) }
        }
        return out
    }

    private static func uniqued(_ ids: [WindowID]) -> [WindowID] {
        var seen: Set<WindowID> = []
        return ids.filter { seen.insert($0).inserted }
    }
}

// MARK: - Activity

struct ActivityGroup: Identifiable, Equatable {
    var state: AgentState
    var rows: [ActivityRow]
    var id: String { state.rawValue }

    /// Rex's groups in Rex's order (Blocked, Failed, Working, Done). Rex has no idle group: an idle agent
    /// is listed under Done (seen on the real Rex.app).
    static let order: [AgentState] = [.blocked, .error, .working, .done]

    /// The group an agent in `state` is listed under.
    static func group(of state: AgentState) -> AgentState { state == .idle ? .done : state }

    /// Rex's group names, in rexside's words.
    var title: String {
        switch state {
        case .blocked: L("Blocked", zh: "等你")
        case .error: L("Failed", zh: "出错")
        case .working: L("Working", zh: "工作中")
        case .done, .idle: L("Done", zh: "完成")
        }
    }
}

struct ActivityRow: Identifiable, Equatable {
    var tab: TabItem
    /// The tab whose agent spawned this one's ("← lead"), when there is one.
    var parentTitle: String?
    var id: WindowID { tab.id }
    /// Rex's Activity lists programs: the agent's own name and glyph, not the tab's (a split tab focused on
    /// its shell reads "zsh" in All Tabs, but its agent's title here).
    var title: String { Self.title(of: tab) }
    var program: TabProgram { tab.agents.first.map(TabTree.program(of:)) ?? .shell }
    static func title(of tab: TabItem) -> String { tab.agents.first?.displayTitle ?? tab.title }
    /// When the tab's most urgent agent entered its state.
    var since: Date? { tab.agents.first?.since }
}

extension TabTree {
    static func activity(tabs: [TabItem]) -> [ActivityGroup] {
        let parentOf = parents(of: tabs)
        let titles = Dictionary(tabs.map { ($0.id, ActivityRow.title(of: $0)) }, uniquingKeysWith: { a, _ in a })
        let index = Dictionary(tabs.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rows = tabs.compactMap { t -> ActivityRow? in
            guard t.state != nil else { return nil }
            return ActivityRow(tab: t, parentTitle: parentOf[t.id].flatMap { titles[$0] })
        }
        return ActivityGroup.order.compactMap { state in
            let members = rows.filter { $0.tab.state.map(ActivityGroup.group(of:)) == state }.sorted { a, b in
                let da = a.since ?? .distantPast, db = b.since ?? .distantPast
                if da != db { return da > db }
                return (index[a.id] ?? .max) < (index[b.id] ?? .max)
            }
            return members.isEmpty ? nil : ActivityGroup(state: state, rows: members)
        }
    }

    /// Rex's compact age in Activity rows: "now", "5m", "1h", "2d".
    static func compactAge(_ interval: TimeInterval) -> String {
        let s = max(0, Int(interval))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }
}

// MARK: - Rows

extension TabTree {
    /// The icons to stack on a row: the focused pane's program in front, then the next one (Rex shows two).
    /// Until Rex's programs are known, guessed from the tab's agents.
    static func icons(_ tab: TabItem) -> [TabProgram] {
        if !tab.programs.isEmpty { return Array(tab.programs.prefix(2)) }
        var agents = tab.agents
        if let i = agents.firstIndex(where: { $0.id == tab.focusedBlock }) { agents.insert(agents.remove(at: i), at: 0) }
        var out = agents.map(program(of:))
        if tab.blocks.count > agents.count {
            if tab.focusedBlock.map({ f in !agents.contains { $0.id == f } }) ?? false { out.insert(.shell, at: 0) }
            else { out.append(.shell) }
        }
        return out.isEmpty ? [.shell] : Array(out.prefix(2))
    }

    /// An agent's glyph.
    static func program(of agent: Agent) -> TabProgram {
        switch AgentKind(agent) {
        case .claude: .claude
        case .codex: .codex
        case .other: .shell
        }
    }

    /// Why the × on `tab` asks first, or nil to close at once (decisions 9). Like Rex's own close
    /// confirmation: an agent still working or waiting for an answer (being unread is checked by the model).
    /// And, since rexside's closes can't be undone yet: a program that is neither a shell nor an agent with
    /// a known state (an editor, a dev server), or one not read yet. Closing the last tab, and with it the
    /// session, doesn't ask by itself.
    static func closeReason(_ tab: TabItem) -> String? {
        if let a = tab.agents.first(where: { $0.state == .working }) {
            return L("\(a.displayTitle) is still working", zh: "\(a.displayTitle) 还在工作")
        }
        if let a = tab.agents.first(where: { $0.state == .blocked }) {
            return L("\(a.displayTitle) is waiting on a response", zh: "\(a.displayTitle) 在等你回答")
        }
        let unknown = L("Programs running in it will be terminated", zh: "里面运行的程序会被结束")
        if tab.programs.isEmpty { return unknown }
        for p in tab.programs {
            switch p {
            case .shell: continue
            case .claude, .codex: if tab.agents.isEmpty { return unknown }
            case .other(let name): return name.isEmpty ? unknown : L("\(name) is still running", zh: "\(name) 还在运行")
            }
        }
        return nil
    }

    static func closeNeedsConfirm(_ tab: TabItem) -> Bool { closeReason(tab) != nil }

    /// Closing `window`: its session when it is the session's last tab (see `UIModel.closeCommand`).
    static func closeCommand(_ window: WindowID, sessions: [RexSession]) -> RexCommand {
        if let s = sessions.first(where: { $0.windows.contains { $0.id == window } }), s.windows.count == 1 {
            return .closeSession(s.id)
        }
        return .closeTab(window)
    }

    /// Pins of the old Agents section (block IDs) carried over to the tabs that hold those blocks. Pins
    /// whose block isn't in any tab stay where they are.
    static func migratedPins(pinnedTabs: [WindowID], pinnedAgents: [BlockID], tabs: [TabItem]) -> [WindowID] {
        var out = pinnedTabs
        for b in pinnedAgents {
            guard let t = tabs.first(where: { $0.blocks.contains(b) || $0.agents.contains { $0.id == b } }) else { continue }
            if !out.contains(t.id) { out.append(t.id) }
        }
        return out
    }
}
