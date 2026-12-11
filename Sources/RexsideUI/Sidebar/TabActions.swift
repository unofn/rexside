import AppKit
import Observation
import RexsideCore
import RexKit

/// The tab list's own transient state: the one name being edited inline and the one close waiting for a
/// yes. One of each for the whole list, so the panel's keyboard is taken and given back exactly once.
@MainActor
@Observable
final class TabsUIState {
    enum Target: Hashable {
        case tab(WindowID)
        case session(SessionID)
    }

    /// The name being edited inline. Starting and ending an edit tells `onEditing`, which lets the panel take
    /// the keyboard and gives it back to Rex (`UIModel.panelKeyboard`).
    var renaming: Target? {
        didSet { if (oldValue == nil) != (renaming == nil) { onEditing(renaming != nil) } }
    }
    var renameText = ""
    @ObservationIgnored var renameOriginal = ""
    /// The close waiting for a yes (shown inline under the row or the session's title).
    var confirming: Target?
    /// What each closed tab or session was called, by its ID, for the undo bar.
    @ObservationIgnored var closedNames: [String: String] = [:]
    /// The undo bar stays away until a newer close than this one (`ClosedItem.id`).
    var undoDismissed = 0
    /// Debug only: draw this row (or session title, by session ID) as if the pointer were on it (headless
    /// snapshots ignore the mouse).
    var forcedHover: String?
    /// Each shown row's frame in the panel window (top-left origin), as last laid out.
    @ObservationIgnored var rowFrames: [WindowID: CGRect] = [:]
    /// Each shown session title's frame, the same way (for dragging).
    @ObservationIgnored var sessionFrames: [SessionID: CGRect] = [:]
    /// Which view wrote each frame above (by tab or session ID, and "gap" for `gapFrame`); only that view
    /// removes it when it goes. A replacement view for the same tab (lineage moved the row, or the panel's
    /// backing was swapped and rebuilt every row) can record the very same frame before the old view goes,
    /// so comparing frames isn't enough.
    @ObservationIgnored var frameOwners: [String: UUID] = [:]
    /// The tab or session being dragged, and where it would land (`TabDrag`).
    var drag: TabDrag?
    /// The pointer while dragging (apart from `drag`, so only the lifted row redraws as it moves).
    var dragPointer: CGPoint = .zero
    /// Each tab's row with the rows nested under it, how tall (for the gap a drag opens).
    @ObservationIgnored var nodeHeights: [WindowID: CGFloat] = [:]
    /// Since when the mouse button is up while a drag hasn't ended (`checkLostDrag`).
    @ObservationIgnored var mouseUpSince: ContinuousClock.Instant?
    /// Where the gap is, for the lifted row to settle into.
    @ObservationIgnored var gapFrame: CGRect?
    /// The tab list's visible frame (its scroll view), for dragging past its edges.
    @ObservationIgnored var listFrame: CGRect?

    @ObservationIgnored var onEditing: @MainActor (Bool) -> Void = { _ in }
}

// MARK: - What the tab list asks of the model (all changes go through `run`, the `RexCommand` allow-list)

extension UIModel {

    /// The tab Rex.app is showing (its selected tab).
    var focusedTab: WindowID? {
        RexLook.focusedTab(in: monitor.sessions, session: RexLook.shared.focusedSessionID)
    }

    /// Muted in Rex.app (`RexLook.mutedWindows`; `session.view` doesn't say).
    func isMuted(_ tab: TabItem) -> Bool { tab.muted || RexLook.shared.mutedWindows.contains(tab.id) }

    /// Rex's unread dot. Like Rex, not on a program that is working again (seen on the real Rex: an agent
    /// alerted, then working, had no dot there; its row shows "•••" instead).
    func isUnread(_ tab: TabItem) -> Bool {
        let unread = RexLook.shared.unreadBlocks
        guard !unread.isEmpty else { return false }
        let working = Set(tab.agents.filter { $0.state == .working }.map(\.id))
        return tab.blocks.contains { unread.contains($0) && !working.contains($0) }
            || tab.agents.contains { unread.contains($0.id) && $0.state != .working }
    }

    func cwd(of block: BlockID?) -> String? {
        guard let block else { return nil }
        return monitor.terminals[block]?.cwd ?? monitor.cwds[block]
    }

    func cwd(of tab: TabItem) -> String? { cwd(of: tab.focusedBlock ?? tab.blocks.first) }

    /// Rex's "+": a new tab at the end of the session Rex.app shows, in the directory of the tab it shows.
    /// Without Rex.app (an isolated dev server) that session is unknown: the first session.
    func newTabInFocusedSession() {
        let sessions = monitor.sessions
        let shown = RexLook.shared.focusedSessionID.flatMap { id in sessions.first { $0.id == id } }
        guard let s = shown ?? sessions.first else { return run(.newSession(label: nil, cwd: nil)) }
        newTab(in: s.id)
    }

    /// A new tab at the end of `session`, in the directory of that session's current tab.
    func newTab(in session: SessionID) {
        let s = monitor.session(session)
        let current = s.flatMap { s in RexLook.focusedTab(in: [s], session: s.id).flatMap { id in s.windows.first { $0.id == id } } }
        run(.newTab(session: session, cwd: cwd(of: current?.focusedBlockID ?? current?.blocks.first?.id)))
    }

    func newSession() { run(.newSession(label: nil, cwd: nil)) }

    // MARK: Closing

    /// Why the × on `tab` asks first (`TabTree.closeReason`, and like Rex: something not seen yet), or nil.
    func closeReason(_ tab: TabItem) -> String? {
        TabTree.closeReason(tab) ?? (isUnread(tab) ? L("There's a response you haven't seen", zh: "还有没看过的回复") : nil)
    }

    /// Rex's "×": closes at once unless there is a reason to ask (`closeReason`), then asks inline.
    func requestClose(_ tab: TabItem) {
        if closeReason(tab) != nil {
            hoverCard = nil
            commitRename()
            tabsUI.confirming = .tab(tab.id)
        } else {
            runClose(closeCommand(tab.id), tab: tab)
        }
    }

    /// Closing a session's last tab closes the session: through the server, closing the last tab leaves an
    /// empty session behind (seen on an isolated server), which Rex's own sidebar never shows.
    func closeCommand(_ window: WindowID) -> RexCommand { TabTree.closeCommand(window, sessions: monitor.sessions) }

    /// The close confirmation's wording: closing a session's last tab closes the session.
    func closeTitle(_ tab: TabItem, name: String) -> String {
        if case .closeSession = closeCommand(tab.id) {
            return L("Close session “\(tab.sessionLabel)”?", zh: "关闭会话「\(tab.sessionLabel)」？")
        }
        return L("Close “\(name)”?", zh: "关闭「\(name)」？")
    }

    func closeDetail(_ tab: TabItem) -> String {
        let reason = closeReason(tab) ?? L("Programs running in it will be terminated", zh: "里面运行的程序会被结束")
        guard case .closeSession = closeCommand(tab.id) else { return reason }
        return L("\(reason); this is the session's last tab, so the session will close too",
                 zh: "\(reason)；这是会话里最后一个标签页，会话也会关掉")
    }

    /// Why closing session `id` asks first: the first of its tabs' `closeReason`s, or nil.
    func closeReason(session id: SessionID, in tabs: [TabItem]? = nil) -> String? {
        (tabs ?? monitor.tabs).lazy.filter { $0.sessionID == id }.compactMap { self.closeReason($0) }.first
    }

    /// Rex's "Close Session": closes at once unless one of its tabs would ask (`closeReason(session:)`).
    func requestCloseSession(_ id: SessionID) {
        hoverCard = nil
        commitRename()
        if closeReason(session: id) != nil { tabsUI.confirming = .session(id) } else { runClose(.closeSession(id), tab: nil) }
    }

    func confirmClose() {
        guard let target = tabsUI.confirming else { return }
        tabsUI.confirming = nil
        switch target {
        case .tab(let w): runClose(closeCommand(w), tab: monitor.tabs.first { $0.id == w })
        case .session(let s): runClose(.closeSession(s), tab: nil)
        }
    }

    func cancelClose() { tabsUI.confirming = nil }

    private func runClose(_ command: RexCommand, tab: TabItem?) {
        switch command {
        case .closeTab(let w): tabsUI.closedNames[w] = tab?.title
        case .closeSession(let s): tabsUI.closedNames[s] = tab?.sessionLabel ?? monitor.session(s)?.label
        default: break
        }
        run(command)
    }

    // MARK: Undoing a close

    /// The close the undo bar offers to take back: rexside's newest one the server still holds.
    var undoableClose: ClosedItem? {
        guard let last = commands.reopenable.last, last.id > tabsUI.undoDismissed else { return nil }
        return last
    }

    func undoBarTitle(_ item: ClosedItem) -> String {
        switch item.kind {
        case .tab(let w):
            guard let name = tabsUI.closedNames[w], !name.isEmpty else { return L("Closed a tab", zh: "已关闭标签页") }
            return L("Closed “\(name)”", zh: "已关闭「\(name)」")
        case .session(let s):
            guard let name = tabsUI.closedNames[s], !name.isEmpty else { return L("Closed a session", zh: "已关闭会话") }
            return L("Closed session “\(name)”", zh: "已关闭会话「\(name)」")
        }
    }

    func reopenClosed() { run(.reopenClosed) }

    func dismissUndo() { if let last = commands.reopenable.last { tabsUI.undoDismissed = last.id } }

    // MARK: Renaming inline

    /// Starting an edit is a click elsewhere too: a name already being edited is kept (like Finder), without handing
    /// the keyboard back in between.
    func beginRename(_ target: TabsUIState.Target, current: String) {
        hoverCard = nil
        tabsUI.confirming = nil
        if let open = tabsUI.renaming, open != target { sendRename(open) }
        tabsUI.renameText = current
        tabsUI.renameOriginal = current
        tabsUI.renaming = target
    }

    /// Return, or a click elsewhere: saves the name and gives the keyboard back.
    func commitRename() {
        guard let target = tabsUI.renaming else { return }
        tabsUI.renaming = nil
        sendRename(target)
    }

    /// An emptied tab name goes back to Rex's own name for the tab; an unchanged one changes nothing.
    private func sendRename(_ target: TabsUIState.Target) {
        let text = tabsUI.renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != tabsUI.renameOriginal.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        switch target {
        case .tab(let w): run(.renameTab(w, text.isEmpty ? nil : text))
        case .session(let s): if !text.isEmpty { run(.renameSession(s, text)) }
        }
    }

    func cancelRename() { tabsUI.renaming = nil }

    // MARK: Pins and folding (rexside's own, in settings)

    func isPinned(_ tab: TabItem) -> Bool { settings.settings.pinnedTabs.contains(tab.id) }

    func togglePin(_ tab: TabItem) {
        var s = settings.settings
        if s.pinnedTabs.contains(tab.id) {
            s.pinnedTabs.removeAll { $0 == tab.id }
            // An old Agents-section pin on one of its panes would pin it again (see `migratePinnedAgents`).
            let blocks = Set(tab.blocks + tab.agents.map(\.id))
            s.pinnedAgents.removeAll(where: blocks.contains)
        } else {
            s.pinnedTabs.append(tab.id)
        }
        settings.settings = s
    }

    /// Carries the old Agents section's pins (blocks) over to their tabs. Leaves `pinnedAgents` alone, so the
    /// old section keeps its pins while it is still in use.
    func migratePinnedAgents(tabs: [TabItem]) {
        let s = settings.settings
        guard !s.pinnedAgents.isEmpty else { return }
        let pins = TabTree.migratedPins(pinnedTabs: s.pinnedTabs, pinnedAgents: s.pinnedAgents, tabs: tabs)
        if pins != s.pinnedTabs { settings.settings.pinnedTabs = pins }
    }

    func sessionCollapsed(_ id: String) -> Bool { settings.settings.collapsedSessions.contains(id) }

    /// Folding may hide the row being renamed or confirmed: like any click elsewhere, it ends the edit (and
    /// gives the keyboard back) and drops the question.
    func toggleCollapsed(session id: String) {
        endEdits()
        if sessionCollapsed(id) { settings.settings.collapsedSessions.removeAll { $0 == id } }
        else { settings.settings.collapsedSessions.append(id) }
    }

    func setSidebarView(_ view: RexsideCore.SidebarView) {
        hoverCard = nil
        endEdits()
        settings.settings.sidebarView = view
    }

    /// A click elsewhere: the name being edited is kept (like Finder), a pending close is dropped.
    private func endEdits() {
        commitRename()
        tabsUI.confirming = nil
    }

    // MARK: rexside's extras

    /// Where "在应用中打开" opens: the worktree of the tab's first agent that is in one rexside knows, else
    /// the tab's directory.
    func openPath(_ tab: TabItem) -> String? {
        tab.agents.lazy.compactMap { $0.cwd.flatMap(self.worktree(containing:))?.path }.first
            ?? tab.agents.lazy.compactMap(\.cwd).first ?? cwd(of: tab)
    }

    /// The tab's place in its session, for 上移 / 下移.
    func position(of tab: TabItem) -> (first: Bool, last: Bool) {
        guard let ws = monitor.session(tab.sessionID)?.windows, let i = ws.firstIndex(where: { $0.id == tab.id }) else {
            return (true, true)
        }
        return (i == 0, i == ws.count - 1)
    }
}

// MARK: - Debug (REXSIDE_DEBUG=1): states a headless snapshot can't reach with the mouse

/// `rexsidectl <instance> '{"cmd":"tabs", ...}'` with any of:
/// `"view": "activity" | "allTabs"`, `"focus": session id` (as if Rex.app showed it), `"unread": [window or
/// block ids]`, `"hover": window id`, `"rename": window or session id`, `"confirm": window or session id`,
/// `"card": window id` (the hover card request), `"pin": window id` (toggles), `"collapse": session id`
/// (toggles), `"dump": file` (the layout and edit state as JSON), `"reset": true`. Actions (refused on the
/// user's own Rex server): `"commit": true` (the rename), `"close": window or session id` (asks first like
/// the ×), `"confirmClose": true`, `"reopen": true` (the undo bar), `"move": window id` with `"by": ±1`, `"newTab": session id` ("" for Rex's
/// focused session), `"newSession": true`, `"newSessionAt": path` with `"label"` (the ⊕ on a repo or worktree row).
@MainActor
enum TabsDebug {
    private static var installed = false

    static func install(model: UIModel) {
        guard model.services.env.debugCommands, !installed else { return }
        installed = true
        let instance = model.services.env.instance
        DistributedNotificationCenter.default().addObserver(forName: DebugCommands.name, object: nil, queue: .main) { note in
            guard let text = note.object as? String,
                  let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  obj["cmd"] as? String == "tabs", obj["to"] as? String == instance else { return }
            MainActor.assumeIsolated { apply(obj, model: model) }
        }
    }

    private static func apply(_ a: [String: Any], model: UIModel) {
        let tabs = model.monitor.tabs
        func target(_ id: String) -> TabsUIState.Target {
            id.hasPrefix("session:") ? .session(id) : .tab(id)
        }
        if a["reset"] as? Bool == true {
            model.tabsUI.forcedHover = nil
            model.clearDrag()
            model.cancelRename()
            model.cancelClose()
            model.hoverCard = nil
            RexLook.shared.forcedUnread = nil
            RexLook.shared.forcedFocusedSession = nil
        }
        if let v = (a["view"] as? String).flatMap(RexsideCore.SidebarView.init(rawValue:)) { model.setSidebarView(v) }
        if let s = a["focus"] as? String { RexLook.shared.forcedFocusedSession = s.isEmpty ? nil : s }
        if let ids = a["unread"] as? [String] {
            let blocks = ids.flatMap { id in tabs.first { $0.id == id }.map { $0.blocks } ?? [id] }
            RexLook.shared.forcedUnread = Set(blocks)
        }
        if let h = a["hover"] as? String { model.tabsUI.forcedHover = h.isEmpty ? nil : h }
        if let r = a["rename"] as? String {
            let current = tabs.first { $0.id == r }?.title ?? model.monitor.session(r)?.label ?? ""
            model.beginRename(target(r), current: current)
            if let text = a["text"] as? String { model.tabsUI.renameText = text }
        }
        if let c = a["confirm"] as? String { model.tabsUI.confirming = target(c) }
        // A drag over a row or session title (`over`, offset `dy` from its middle), shown but not dropped.
        let dragPoint: CGPoint? = (a["over"] as? String).flatMap { over in
            (model.tabsUI.rowFrames[over] ?? model.tabsUI.sessionFrames[over]).map {
                CGPoint(x: $0.midX, y: $0.midY + CGFloat(a["dy"] as? Double ?? 0))
            }
        }
        let dragItem: TabDrag.Item? = (a["drag"] as? String).map { $0.hasPrefix("session:") ? .session($0) : .tab($0) }
        // Taken hold of in the middle of its own row or title.
        let dragStart: CGPoint? = dragItem.flatMap { item in
            let f: CGRect? = switch item {
            case .tab(let w): model.tabsUI.rowFrames[w]
            case .session(let s): model.tabsUI.sessionFrames[s]
            }
            return f.map { CGPoint(x: $0.midX, y: $0.midY) }
        }
        if let dragItem, let dragPoint, let dragStart, a["drop"] == nil {
            model.dragMoved(dragItem, from: dragStart, to: dragPoint)
            model.tabsUI.drag?.byPointer = false // no mouse button is down
        }
        // The row and session actions themselves, through `model.commands`, to check the whole path headless.
        // Never on the user's own Rex server (the live instance has debug commands too).
        let ownServer = model.services.env.usesUsersRexServer
        let acts = ["commit", "close", "confirmClose", "reopen", "move", "newTab", "newSession", "newSessionAt", "drop"].filter { a[$0] != nil }
        if ownServer, !acts.isEmpty {
            EventLog.log("debug tabs: refused \(acts) on the user's own Rex server")
            return
        }
        if a["commit"] as? Bool == true { model.commitRename() }
        if let c = a["close"] as? String {
            if c.hasPrefix("session:") { model.requestCloseSession(c) } else if let t = tabs.first(where: { $0.id == c }) { model.requestClose(t) }
        }
        if a["confirmClose"] as? Bool == true { model.confirmClose() }
        if a["reopen"] as? Bool == true { model.reopenClosed() }
        if let m = a["move"] as? String { model.run(.moveTab(m, by: a["by"] as? Int ?? 1)) }
        if let s = a["newTab"] as? String { if s.isEmpty { model.newTabInFocusedSession() } else { model.newTab(in: s) } }
        if a["newSession"] as? Bool == true { model.newSession() }
        if let p = a["newSessionAt"] as? String { model.newSession(at: p, label: a["label"] as? String ?? "") }
        if a["drop"] as? Bool == true, let dragItem, let dragPoint, let dragStart { model.dragEnded(dragItem, from: dragStart, at: dragPoint) }
        if let c = a["card"] as? String, let frame = model.tabsUI.rowFrames[c] { model.hoverCard = HoverCard(tab: c, rowFrame: frame) }
        if let p = a["pin"] as? String, let t = tabs.first(where: { $0.id == p }) { model.togglePin(t) }
        if let c = a["collapse"] as? String { model.toggleCollapsed(session: c) }
        // What the pure layout says, for checks without pixels.
        if let file = a["dump"] as? String {
            let s = model.settings.settings
            let tree = TabTree.build(tabs: tabs, sessions: model.monitor.sessions.map { (id: $0.id, label: $0.label) },
                                     pinned: s.pinnedTabs, collapsed: Set(s.collapsedSessions))
            let out: [String: Any] = [
                "allTabs": tree.signature,
                "activity": TabTree.activity(tabs: tabs).map { g in ["state": g.state.rawValue, "rows": g.rows.map(\.id)] },
                "hoverCard": model.hoverCard.map { ["tab": $0.tab, "frame": "\($0.rowFrame)"] } ?? NSNull(),
                "renaming": model.tabsUI.renaming.map { "\($0)" } ?? NSNull(),
                "confirming": model.tabsUI.confirming.map { "\($0)" } ?? NSNull(),
                "undo": model.undoableClose.map { model.undoBarTitle($0) } ?? NSNull(),
                "reopenable": model.commands.reopenable.map { "\($0.kind)" },
                "sessionFrames": model.tabsUI.sessionFrames.mapValues { "\($0)" },
                "drag": model.tabsUI.drag.map { d in
                    ["item": "\(d.item)", "session": d.target?.session ?? NSNull(), "before": d.target?.before ?? NSNull(),
                     "gapBefore": d.target?.gapBefore ?? NSNull(), "into": d.target?.into ?? false,
                     "released": d.released, "aim": d.aim] as [String: Any]
                } ?? NSNull(),
            ]
            if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: file))
            }
        }
    }
}
