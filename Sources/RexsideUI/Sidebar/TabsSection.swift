import SwiftUI
import RexsideCore

/// The tab list that replicates Rex's own sidebar (decisions 9): All Tabs (every session and tab, with
/// lineage and pins) or Activity (tabs with agents by state), switched with the eye button.
struct TabsSection: View {
    let model: UIModel

    var body: some View {
        let tabs = model.monitor.tabs
        let selected = model.focusedTab
        Group {
            switch model.settings.settings.sidebarView {
            case .allTabs: AllTabsList(model: model, tabs: tabs, selected: selected)
            case .activity: ActivityList(model: model, tabs: tabs, selected: selected)
            }
        }
        .onAppear { TabsDebug.install(model: model) }
        // Session too: a tab moved into the next session can keep its place in this flat list.
        .onChange(of: tabs.map { "\($0.sessionID)/\($0.id)" }, initial: true) {
            // Only adds pins, so a partial view of Rex can't lose any.
            if !tabs.isEmpty { model.migratePinnedAgents(tabs: tabs) }
            dropStaleEdits(tabs: tabs)
            model.settleDrag()
        }
    }

    /// A tab or session that went away mid-rename or mid-confirm takes the edit with it (and the keyboard
    /// goes back to Rex).
    private func dropStaleEdits(tabs: [TabItem]) {
        func exists(_ t: TabsUIState.Target) -> Bool {
            switch t {
            case .tab(let w): tabs.contains { $0.id == w }
            case .session(let s): model.monitor.session(s) != nil
            }
        }
        if let r = model.tabsUI.renaming, !exists(r) { model.cancelRename() }
        if let c = model.tabsUI.confirming, !exists(c) { model.cancelClose() }
    }
}

// MARK: - All Tabs

struct AllTabsList: View {
    let model: UIModel
    let tabs: [TabItem]
    let selected: WindowID?

    var body: some View {
        let s = model.settings.settings
        let tree = TabTree.build(tabs: tabs, sessions: model.monitor.sessions.map { (id: $0.id, label: $0.label) },
                                 pinned: s.pinnedTabs, collapsed: Set(s.collapsedSessions))
        VStack(alignment: .leading, spacing: 0) {
            if tree.isEmpty {
                Text(model.monitor.connectionState.isConnected ? L("No sessions in Rex yet", zh: "Rex 里还没有会话")
                                                               : L("Tabs appear once Rex connects", zh: "等 Rex 连上后显示标签页"))
                    .font(Theme.detailFont).foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 8).padding(.top, 8)
            }
            if !tree.pinned.isEmpty {
                let collapsed = model.sessionCollapsed(Self.pinnedID)
                SessionHeader(model: model, session: nil, title: L("Pinned", zh: "置顶"), collapseID: Self.pinnedID)
                if !collapsed {
                    rows(tree.pinned)
                }
            }
            let drag = model.dragLayout
            ForEach(tree.sessions) { g in
                let s = g.sessionID ?? ""
                // A session being dragged: the gap opens in front of the session it would land before.
                if drag?.session != nil, drag?.gap?.gapBefore == s {
                    TabDropGap(model: model)
                }
                VStack(alignment: .leading, spacing: 0) {
                    SessionHeader(model: model, session: g.sessionID, title: g.title ?? "", collapseID: g.id)
                    // The dragged session lifts as its title alone.
                    if !g.collapsed, drag?.session != s {
                        rows(g.rows)
                        // A tab landing after this session's last row.
                        if drag?.tab != nil, let t = drag?.gap, !t.into, t.session == s, t.gapBefore == nil {
                            TabDropGap(model: model)
                        }
                    }
                }
                .dragSource(model, .session(s))
                .transition(.opacity)
            }
            if drag?.session != nil, let t = drag?.gap, t.gapBefore == nil {
                TabDropGap(model: model)
            }
        }
        // Not while dragging: the drop moves rows itself, and Rex's update must not slide them again.
        .animation(model.tabsUI.drag == nil ? Theme.listAnimation : nil, value: tree.signature)
    }

    /// Folding the pinned group is remembered with the sessions' (an ID no Rex session has).
    static let pinnedID = "pinned"

    private func rows(_ nodes: [TabTree.Node]) -> some View {
        VStack(alignment: .leading, spacing: TabLook.rowSpacing) {
            ForEach(nodes) { n in TabNodeView(model: model, node: n, selectedTab: selected) }
        }
    }
}

/// A session's title in Rex's style (small, gray, semibold): click to fold, chevron on hover, Rex's session
/// menu on right-click, renamed and close-confirmed in place.
struct SessionHeader: View {
    let model: UIModel
    /// nil for the pinned group, which has no menu.
    let session: SessionID?
    let title: String
    let collapseID: String
    @State private var hovering = false
    /// This title view, in `TabsUIState.frameOwners`.
    @State private var owner = UUID()

    var body: some View {
        let collapsed = model.sessionCollapsed(collapseID)
        let renaming = session.map { model.tabsUI.renaming == .session($0) } ?? false
        let hot = hovering || (session != nil && model.tabsUI.forcedHover == session)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if renaming {
                    InlineRenameField(model: model, font: Theme.sectionFont)
                } else {
                    Text(title).font(Theme.sectionFont).foregroundStyle(Theme.section).lineLimit(1)
                }
                Spacer(minLength: 4)
                if hot && !renaming, let session {
                    HoverPlusButton(help: L("New Tab", zh: "新建标签页")) { model.newTab(in: session) }
                }
                if (hot || collapsed) && !renaming {
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Theme.tertiary)
                        .rotationEffect(.degrees(collapsed ? -90 : 0))
                        .transition(.opacity)
                }
            }
            .padding(.leading, 8).padding(.trailing, 10).padding(.top, 13).padding(.bottom, 5)
            .background {
                // A tab dragged onto this folded session goes into it.
                if let session, model.dragLayout?.gap?.into == true, model.dragLayout?.gap?.session == session {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.hover).padding(.top, 8)
                }
            }
            .contentShape(Rectangle())
            .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
            .onTapGesture {
                guard !renaming else { return }
                withAnimation(Theme.listAnimation) { model.toggleCollapsed(session: collapseID) }
            }
            .contextMenu {
                if let session { SessionMenu(model: model, session: session, label: title) }
            }
            .tabDraggable(model, .session(session ?? ""), enabled: session != nil && !renaming)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if let session {
                    model.tabsUI.sessionFrames[session] = frame
                    model.tabsUI.frameOwners[session] = owner
                    model.droppedRowMoved(.session(session), to: frame)
                }
            }
            .onDisappear {
                // Only what this title put there (as `TabRowShell`): another view of it may already show.
                if let session, model.tabsUI.frameOwners[session] == owner {
                    model.tabsUI.sessionFrames[session] = nil
                    model.tabsUI.frameOwners[session] = nil
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(collapsed ? L("Collapsed", zh: "已收起") : L("Expanded", zh: "已展开"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { withAnimation(Theme.listAnimation) { model.toggleCollapsed(session: collapseID) } }
            .accessibilityChildren {
                if let session { SessionMenu(model: model, session: session, label: title) }
            }
            if let session, model.tabsUI.confirming == .session(session) {
                let count = model.monitor.session(session)?.windows.count ?? 0
                let tabs = count == 1 ? "tab" : "tabs"
                let detail = model.closeReason(session: session).map {
                    L("\($0); its \(count) \(tabs) will close", zh: "\($0)；它的 \(count) 个标签页都会关掉")
                } ?? L("Its \(count) \(tabs) will close and the programs running in the session will be terminated",
                       zh: "它的 \(count) 个标签页和里面运行的程序都会被结束")
                CloseConfirm(model: model, title: L("Close session “\(title)”?", zh: "关闭会话「\(title)」？"), detail: detail)
                    .padding(.leading, 8)
            }
        }
    }
}

/// Rex's ⊕ on a session title under the pointer (a new tab at the end of that session), and the same on a
/// repo or worktree row (a new session there). Its frame is no taller than a title's line, so showing it
/// doesn't move the rows below.
struct HoverPlusButton: View {
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus.circle").font(.system(size: 13))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 18, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
        .transition(.opacity)
    }
}

// MARK: - Activity

struct ActivityList: View {
    let model: UIModel
    let tabs: [TabItem]
    let selected: WindowID?

    var body: some View {
        let groups = TabTree.activity(tabs: tabs)
        VStack(alignment: .leading, spacing: 0) {
            if groups.isEmpty {
                Text(model.monitor.connectionState.isConnected ? L("No active agents", zh: "没有 agent 在活动")
                                                               : L("Agents appear once Rex connects", zh: "等 Rex 连上后显示 agent"))
                    .font(Theme.detailFont).foregroundStyle(Theme.tertiary)
                    .padding(.horizontal, 8).padding(.top, 8)
            }
            ForEach(groups) { g in
                VStack(alignment: .leading, spacing: TabLook.rowSpacing) {
                    ActivityHeader(group: g)
                    ForEach(g.rows) { r in
                        ActivityTabRow(model: model, row: r, selected: r.id == selected)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.listAnimation, value: groups.map { "\($0.id)|\($0.rows.map(\.id))" })
    }
}

/// Rex's Activity group title: plain, no count; "等你" with a red dot after it.
struct ActivityHeader: View {
    let group: ActivityGroup

    var body: some View {
        HStack(spacing: 5) {
            Text(group.title).font(Theme.sectionFont).foregroundStyle(Theme.section)
            if group.state == .blocked {
                Circle().fill(Theme.error).frame(width: 5, height: 5)
            }
        }
        .padding(.leading, 8).padding(.top, 13).padding(.bottom, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(group.title)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Toolbar

/// Segmented All Tabs ↔ Activity switcher in the top-left of the sidebar; Activity carries a blue unread
/// dot when any tab has an unread alert.
struct SidebarViewSwitcher: View {
    let model: UIModel
    @Namespace private var thumb

    var body: some View {
        let view = model.settings.settings.sidebarView
        let anyUnread = !RexLook.shared.unreadBlocks.isEmpty && model.monitor.tabs.contains { model.isUnread($0) }
        HStack(spacing: 2) {
            segment(title: L("Tabs", zh: "全部"), help: L("Show All Tabs", zh: "显示所有标签页"),
                    selected: view == .allTabs, badge: nil) {
                withAnimation(Theme.listAnimation) { model.setSidebarView(.allTabs) }
            }
            segment(title: L("Activity", zh: "活动"), help: L("Show Activity", zh: "显示活动"),
                    selected: view == .activity, badge: anyUnread ? TabLook.unread : nil) {
                withAnimation(Theme.listAnimation) { model.setSidebarView(.activity) }
            }
        }
        .padding(2)
        .background(Capsule().fill(Theme.text.opacity(Theme.isDark ? 0.06 : 0.05)))
    }

    private func segment(title: String, help: String, selected: Bool, badge: Color?,
                         action: @escaping () -> Void) -> some View {
        SwitcherSegment(title: title, help: help, selected: selected, badge: badge, thumb: thumb, action: action)
    }
}

private struct SwitcherSegment: View {
    let title: String
    let help: String
    let selected: Bool
    let badge: Color?
    let thumb: Namespace.ID
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                if let badge {
                    Circle().fill(badge).frame(width: 5.5, height: 5.5)
                }
            }
            .foregroundStyle(selected || hovering ? Theme.text : Theme.secondary)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background {
                if selected {
                    Capsule().fill(Theme.selected)
                        .matchedGeometryEffect(id: "view-thumb", in: thumb)
                } else if hovering {
                    Capsule().fill(Theme.hover)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Rex's sidebar toolbar actions: ⌘ (Rex's command palette) and + (a new tab in the session Rex shows).
struct TabsToolbar: View {
    let model: UIModel

    var body: some View {
        HStack(spacing: 2) {
            ToolbarIconButton(symbol: "command", help: L("Rex Command Palette", zh: "Rex 命令面板")) { model.run(.showCommandPalette) }
            ToolbarIconButton(symbol: "plus", help: L("New Tab", zh: "新建标签页")) { model.newTabInFocusedSession() }
        }
    }
}

/// A toolbar button like Rex's: a round highlight while its mode is on, an optional dot on its corner.
struct ToolbarIconButton: View {
    let symbol: String
    let help: String
    var active = false
    var badge: Color?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(active || hovering ? Theme.text : Theme.secondary)
                .frame(width: 26, height: 26)
                .background(Circle().fill(active ? Theme.selected : hovering ? Theme.hover : .clear))
                .overlay(alignment: .topTrailing) {
                    if let badge {
                        Circle().fill(badge).frame(width: 6, height: 6)
                            .background(Circle().fill(Theme.chrome).padding(-1.5))
                            .offset(x: -3, y: 4)
                    }
                }
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
