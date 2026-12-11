import SwiftUI
import RexsideCore

// Rows of the tab list, drawn like Rex's own sidebar (decisions 9; references in .scratch/shots/rex-ref/).

/// Rex's sidebar metrics, measured on `alltabs-split.png` (2x) and `activity-vs-rexside-desktop.png` (1x):
/// tab rows 30pt tall one point apart with a pill for the selected tab, 18pt program tiles, two-line
/// Activity rows with 14pt corners.
@MainActor
enum TabLook {
    static let rowHeight: CGFloat = 30
    static let rowSpacing: CGFloat = 1
    static let icon: CGFloat = 18
    static let iconSpacing: CGFloat = 8
    static let indent: CGFloat = 14
    static let maxIndentDepth = 4
    static let activityRadius: CGFloat = 14
    static let titleFont = Font.system(size: 13)
    static let activityTitleFont = Font.system(size: 13, weight: .medium)
    static let subFont = Font.system(size: 12)
    /// Rex's unread dot (and the eye button's).
    static var unread: Color { Theme.accent }

    static func indent(_ depth: Int) -> CGFloat { CGFloat(min(depth, maxIndentDepth)) * indent }
}

// MARK: - Icons

/// A program's tile as Rex draws it on a tab: Claude white on orange, Codex black on white, a shell Rex's
/// prompt glyph in green on a dark tile. Rex's own glyphs, read from Rex.app (`RexLook.glyph`).
struct TabIcon: View {
    let program: TabProgram
    var size: CGFloat = TabLook.icon

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        ZStack {
            shape.fill(tile)
            shape.strokeBorder(border, lineWidth: 0.6)
            if let g = RexLook.shared.glyph(glyphName) ?? RexLook.shared.glyph("terminal") {
                Image(nsImage: g).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                    .frame(width: size * 0.6, height: size * 0.6).foregroundStyle(ink)
            } else {
                Image(systemName: symbol).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(ink)
            }
        }
        .frame(width: size, height: size)
    }

    private var glyphName: String {
        switch program {
        case .claude: "claude"
        case .codex: "codex"
        case .shell: "terminal"
        case .other(let name): name.lowercased()
        }
    }

    private var symbol: String {
        switch program {
        case .claude: "asterisk"
        case .codex: "hexagon"
        case .shell, .other: "terminal"
        }
    }

    private var tile: Color {
        switch program {
        case .claude: Theme.claude
        case .codex: Color(white: 0.97)
        case .shell, .other: Theme.chrome.mix(with: Theme.text, by: Theme.isDark ? 0.09 : 0.04)
        }
    }

    private var border: Color {
        switch program {
        case .claude: .clear
        case .codex: .black.opacity(0.08)
        case .shell, .other: Theme.text.opacity(0.13)
        }
    }

    private var ink: Color {
        switch program {
        case .claude: .white
        case .codex: .black.opacity(0.88)
        case .shell, .unknown: RexLook.shared.palette.color("terminalAnsi2")
        case .other: Theme.text.opacity(0.9)
        }
    }
}

/// A row's icon: the focused pane's program in front, a second pane's peeking out behind it (Rex's split
/// tabs), and Rex's dot on the corner: red when an agent failed, blue when unread.
struct TabIconStack: View {
    let programs: [TabProgram]
    var badge: Color?

    var body: some View {
        ZStack {
            if programs.count > 1 {
                TabIcon(program: programs[1]).scaleEffect(0.8).offset(y: -3.5)
            }
            TabIcon(program: programs.first ?? .shell)
        }
        .frame(width: TabLook.icon, height: TabLook.icon)
        .overlay(alignment: .topTrailing) {
            if let badge {
                Circle().fill(badge).frame(width: 7, height: 7)
                    .background(Circle().fill(Theme.chrome).padding(-1.5))
                    .offset(x: 2.5, y: -2.5)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
    }
}

// MARK: - Right side of a row

/// Rex's "•••" for a tab with a program at work: three dots a light runs across.
struct WorkingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                dots(phase: nil)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 20)) { ctx in
                    dots(phase: ctx.date.timeIntervalSinceReferenceDate)
                }
            }
        }
        .frame(width: 22, height: 18)
        .accessibilityLabel(L("Working", zh: "工作中"))
    }

    private func dots(phase: Double?) -> some View {
        HStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { i in
                Circle().fill(Theme.secondary.opacity(opacity(i, phase))).frame(width: 3.6, height: 3.6)
            }
        }
    }

    private func opacity(_ i: Int, _ phase: Double?) -> Double {
        guard let phase else { return 0.85 }
        let t = (phase / 1.2 - Double(i) * 0.2).truncatingRemainder(dividingBy: 1)
        let wave = max(0, sin((t < 0 ? t + 1 : t) * .pi * 2))
        return 0.35 + 0.65 * wave
    }
}

/// Rex's muted mark at the end of a muted tab's row (a speaker with a slash).
struct MutedMark: View {
    var body: some View {
        Image(systemName: "speaker.slash").font(.system(size: 11)).foregroundStyle(Theme.tertiary)
            .accessibilityHidden(true)
    }
}

/// Rex's "×" on the row under the pointer.
struct RowCloseButton: View {
    var help = L("Close Tab", zh: "关闭标签页")
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(hovering ? Theme.text.opacity(0.1) : .clear))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.1)) { hovering = h } }
        .accessibilityLabel(help)
        .transition(.opacity)
    }
}

/// The age at the bottom right of an Activity row ("now", "5m", "1h", "2d").
struct AgeText: View {
    let since: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            Text(TabTree.compactAge(ctx.date.timeIntervalSince(since)))
                .font(Theme.metaFont).foregroundStyle(Theme.tertiary)
        }
    }
}

// MARK: - The row's frame: pill, hover, click, menu, hover card

/// What every tab row shares: Rex's pill (selected, hover, press), click to jump, the right-click menu, and
/// the hover card request after the pointer rests on it (`UIModel.hoverCard`).
struct TabRowShell<Content: View, Menu: View>: View {
    let model: UIModel
    let tab: TabItem
    let selected: Bool
    var radius: CGFloat = TabLook.rowHeight / 2
    var indent: CGFloat = 0
    var verticalPadding: CGFloat = 4
    /// Set in All Tabs: the row can be dragged (`TabDrag`).
    var dragItem: TabDrag.Item?
    @ViewBuilder let content: (_ hovering: Bool) -> Content
    @ViewBuilder let menu: () -> Menu
    @State private var hovering = false
    @State private var pressed = false
    @State private var hoverTask: Task<Void, Never>?
    /// This row's frame. A tab's row can be replaced by another for the same tab (lineage arriving moves it
    /// under its parent), and the old row may go after the new one recorded its frame in `rowFrames`.
    @State private var frame: CGRect?
    /// This row view, in `TabsUIState.frameOwners`.
    @State private var owner = UUID()

    var body: some View {
        // While dragging, rows don't light up under the pointer (like Rex).
        let hot = (hovering && model.tabsUI.drag == nil) || model.tabsUI.forcedHover == tab.id
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content(hot)
            .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, minHeight: TabLook.rowHeight, alignment: .leading)
            .background {
                if selected {
                    shape.fill(pressed ? Theme.pressed.opacity(1.4) : Theme.selected)
                        .overlay(shape.strokeBorder(Theme.text.opacity(0.07)))
                } else {
                    shape.fill(pressed ? Theme.pressed : hot ? Theme.hover : .clear)
                }
            }
            .padding(.leading, indent)
            .animation(.easeOut(duration: 0.15), value: selected)
            .contentShape(Rectangle())
            .onHoverAlways { h in
                withAnimation(.easeOut(duration: 0.12)) { hovering = h }
                hoverChanged(h)
            }
            .onTapGesture {
                guard model.tabsUI.renaming != .tab(tab.id), let loc = tab.location else { return }
                withAnimation(.easeOut(duration: 0.08)) { pressed = true }
                hoverTask?.cancel()
                hoverTask = nil
                model.hoverCard = nil
                model.jump(loc)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    withAnimation(.easeOut(duration: 0.2)) { pressed = false }
                }
            }
            .contextMenu { menu() }
            .tabDraggable(model, dragItem ?? .tab(tab.id), indent: indent, enabled: dragItem != nil)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                self.frame = frame
                model.tabsUI.rowFrames[tab.id] = frame
                model.tabsUI.frameOwners[tab.id] = owner
                if let dragItem { model.droppedRowMoved(dragItem, to: frame) }
                // Scrolled or pushed by another row: the card would point at the wrong place.
                if let card = model.hoverCard, card.tab == tab.id, card.rowFrame != frame { model.hoverCard = nil }
            }
            .onDisappear {
                hoverTask?.cancel()
                // Only what this row put there: a newer row for the same tab may already be showing.
                guard model.tabsUI.frameOwners[tab.id] == owner else { return }
                if model.hoverCard?.tab == tab.id { model.hoverCard = nil }
                model.tabsUI.rowFrames[tab.id] = nil
                model.tabsUI.frameOwners[tab.id] = nil
            }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if let loc = tab.location { model.jump(loc) } }
            .accessibilityChildren { TabAccessibilityButtons(model: model, tab: tab) }
    }

    /// Asks for the hover card as soon as the pointer is on the row; the card window waits until the
    /// pointer has rested (`HoverCardController.showDelay`) and then switches rows at once.
    private func hoverChanged(_ inside: Bool) {
        hoverTask?.cancel()
        hoverTask = nil
        guard inside else {
            if model.hoverCard?.tab == tab.id { model.hoverCard = nil }
            return
        }
        let id = tab.id
        hoverTask = Task { @MainActor in
            guard !Task.isCancelled, model.tabsUI.renaming == nil, model.tabsUI.confirming == nil,
                  model.tabsUI.drag == nil, let frame else { return }
            model.tabsUI.rowFrames[id] = frame
            model.tabsUI.frameOwners[id] = owner
            model.hoverCard = HoverCard(tab: id, rowFrame: frame)
        }
    }
}

// MARK: - All Tabs row

/// One tab: program icon(s), Rex's name for it and the shell's directory dimmer, "•••" while a program
/// works, "×" under the pointer.
struct TabRow: View {
    let model: UIModel
    let tab: TabItem
    var showSession = false
    var depth = 0
    let selected: Bool

    var body: some View {
        let renaming = model.tabsUI.renaming == .tab(tab.id)
        VStack(alignment: .leading, spacing: 0) {
            // Pinned rows aren't dragged (their place is the pin order, not Rex's), nor one being renamed.
            TabRowShell(model: model, tab: tab, selected: selected, indent: TabLook.indent(depth),
                        dragItem: showSession || renaming ? nil : .tab(tab.id)) { hot in
                TabRowLabel(model: model, tab: tab, showSession: showSession, renaming: renaming, hot: hot)
            } menu: {
                TabMenu(model: model, tab: tab)
            }
            .accessibilityLabel(accessibilityText)
            if model.tabsUI.confirming == .tab(tab.id) {
                CloseConfirm(model: model, title: model.closeTitle(tab, name: tab.title), detail: model.closeDetail(tab))
                    .padding(.leading, TabLook.indent(depth) + 8 + TabLook.icon + TabLook.iconSpacing)
            }
        }
    }

    private var accessibilityText: String {
        var parts = [tab.title]
        if let d = tab.detail { parts.append(d) }
        if let s = tab.state { parts.append(s.label) }
        if model.isUnread(tab) { parts.append(L("Unread", zh: "未读")) }
        if model.isMuted(tab) { parts.append(L("Muted", zh: "已静音")) }
        return parts.joined(separator: L(", ", zh: "，"))
    }
}

/// What an All Tabs row shows: program icon(s) with the unread or error dot, Rex's name and the shell's
/// directory dimmer, the muted mark, "•••" while a program works, "×" under the pointer. Also the lifted
/// row while dragging (`TabDragGhost`).
struct TabRowLabel: View {
    let model: UIModel
    let tab: TabItem
    var showSession = false
    var renaming = false
    var hot = false

    var body: some View {
        HStack(spacing: TabLook.iconSpacing) {
            TabIconStack(programs: TabTree.icons(tab), badge: badge)
            HStack(spacing: TabLook.iconSpacing) {
                if renaming {
                    InlineRenameField(model: model, font: TabLook.titleFont)
                } else {
                    title.lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 2)
                if !renaming, model.isMuted(tab) { MutedMark() }
                if !renaming, working { WorkingDots().transition(.opacity) }
            }
            .trailingHoverControl(hot && !renaming, width: 22) { RowCloseButton { model.requestClose(tab) } }
        }
    }

    private var working: Bool { tab.agents.contains { $0.state == .working } }

    private var badge: Color? {
        if tab.state == .error { return Theme.error }
        return model.isUnread(tab) ? TabLook.unread : nil
    }

    /// Rex's name, then the shell's directory dimmer; in the pinned group, the session instead.
    private var title: Text {
        let name = Text(tab.title).font(TabLook.titleFont).foregroundStyle(Theme.text)
        let dim = showSession ? [tab.sessionLabel, tab.detail].compactMap { $0 }.joined(separator: " · ") : tab.detail
        guard let dim, !dim.isEmpty else { return name }
        let rest = Text(" " + dim).font(TabLook.titleFont).foregroundStyle(Theme.secondary)
        return Text("\(name)\(rest)")
    }
}

/// A tab and the tabs spawned from it, indented under it with a thin guide.
struct TabNodeView: View {
    let model: UIModel
    let node: TabTree.Node
    var depth = 0
    let selectedTab: WindowID?

    var body: some View {
        let layout = model.dragLayout
        if layout?.tab != nil, let gap = layout?.gap, !gap.into, gap.gapBefore == node.tab.id {
            TabDropGap(model: model)
        }
        VStack(alignment: .leading, spacing: TabLook.rowSpacing) {
            TabRow(model: model, tab: node.tab, showSession: node.showSession, depth: depth,
                   selected: node.tab.id == selectedTab)
            ForEach(node.children) { g in
                VStack(alignment: .leading, spacing: TabLook.rowSpacing) {
                    if let t = g.title {
                        Text(t).font(Theme.groupFont).foregroundStyle(Theme.tertiary).lineLimit(1)
                            .padding(.leading, TabLook.indent(depth + 1) + 8).padding(.top, 4)
                    }
                    ForEach(g.rows) { c in
                        AnyView(TabNodeView(model: model, node: c, depth: depth + 1, selectedTab: selectedTab))
                    }
                }
                .overlay(alignment: .topLeading) {
                    Rectangle().fill(Theme.divider).frame(width: 1)
                        .padding(.leading, TabLook.indent(depth) + 8 + TabLook.icon / 2).padding(.vertical, 2)
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
            if model.tabsUI.drag?.tab != node.tab.id { model.tabsUI.nodeHeights[node.tab.id] = h }
        }
        .dragSource(model, .tab(node.tab.id))
        .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
    }
}

// MARK: - Activity row

/// Rex's Activity card: title over session (and "← parent" when an agent spawned it), "•••" or "×" top
/// right, the age bottom right, and what the agent needs or said underneath.
struct ActivityTabRow: View {
    let model: UIModel
    let row: ActivityRow
    let selected: Bool

    private var tab: TabItem { row.tab }
    private var agent: Agent? { tab.agents.first }

    var body: some View {
        let renaming = model.tabsUI.renaming == .tab(tab.id)
        VStack(alignment: .leading, spacing: 0) {
            TabRowShell(model: model, tab: tab, selected: selected, radius: TabLook.activityRadius, verticalPadding: 7) { hot in
                HStack(alignment: .top, spacing: TabLook.iconSpacing) {
                    TabIconStack(programs: [row.program], badge: badge).padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            if renaming {
                                InlineRenameField(model: model, font: TabLook.activityTitleFont)
                            } else {
                                Text(row.title).font(TabLook.activityTitleFont).foregroundStyle(Theme.text)
                                    .lineLimit(1).truncationMode(.tail)
                            }
                            Spacer(minLength: 2)
                            if !renaming, model.isMuted(tab) { MutedMark() }
                            if !renaming, tab.agents.contains(where: { $0.state == .working }) {
                                WorkingDots().transition(.opacity)
                            }
                        }
                        .frame(minHeight: 20)
                        .trailingHoverControl(hot && !renaming, width: 22) { RowCloseButton { model.requestClose(tab) } }
                        HStack(spacing: 6) {
                            subtitle.lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 4)
                            if let since = row.since { AgeText(since: since) }
                        }
                        card.padding(.top, 4)
                    }
                }
            } menu: {
                TabMenu(model: model, tab: tab)
            }
            .accessibilityLabel([row.title, tab.sessionLabel, tab.state?.label].compactMap { $0 }
                .joined(separator: L(", ", zh: "，")))
            .accessibilityValue(cardText ?? "")
            if model.tabsUI.confirming == .tab(tab.id) {
                CloseConfirm(model: model, title: model.closeTitle(tab, name: row.title), detail: model.closeDetail(tab))
                    .padding(.leading, 8 + TabLook.icon + TabLook.iconSpacing)
            }
        }
    }

    private var badge: Color? {
        if tab.state == .error { return Theme.error }
        return model.isUnread(tab) ? TabLook.unread : nil
    }

    private var subtitle: Text {
        let session = Text(tab.sessionLabel).font(TabLook.subFont).foregroundStyle(Theme.secondary)
        guard let p = row.parentTitle else { return session }
        let parent = Text("  ← \(p)").font(TabLook.subFont).foregroundStyle(Theme.tertiary)
        return Text("\(session)\(parent)")
    }

    /// The card's words, for the row's accessibility value (its children are `TabAccessibilityButtons`).
    private var cardText: String? {
        guard let agent else { return nil }
        let msg = agent.status.msg?.isEmpty == false ? agent.status.msg : nil
        switch agent.state {
        case .blocked:
            return [agent.status.kind?.label ?? L("Waiting for you", zh: "等你处理"), msg].compactMap { $0 }
                .joined(separator: L(": ", zh: "："))
        case .error: return msg ?? LastWords.pick(agent.lastLines)
        case .working: return msg
        case .done, .idle: return nil
        }
    }

    /// Blocked: what it waits for in the accent color, and its question. Failed: its message or last words.
    /// Working: its status message in a small pill. Done and idle: nothing.
    @ViewBuilder private var card: some View {
        if let agent {
            switch agent.state {
            case .blocked:
                VStack(alignment: .leading, spacing: 1) {
                    Text(agent.status.kind?.label ?? L("Waiting for you", zh: "等你处理"))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.accent)
                    if let m = agent.status.msg, !m.isEmpty {
                        Text(m).font(TabLook.subFont).foregroundStyle(Theme.secondary).lineLimit(3)
                    }
                }
                .modifier(MessageCard())
            case .error:
                if let m = (agent.status.msg?.isEmpty == false ? agent.status.msg : nil) ?? LastWords.pick(agent.lastLines) {
                    Text(m).font(TabLook.subFont).foregroundStyle(Theme.secondary).lineLimit(2).modifier(MessageCard())
                }
            case .working:
                if let m = agent.status.msg, !m.isEmpty {
                    Text(m).font(TabLook.subFont).foregroundStyle(Theme.secondary).lineLimit(1)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.text.opacity(0.07)))
                }
            case .done, .idle:
                EmptyView()
            }
        }
    }
}

/// The rounded box Rex puts a message in under an Activity row.
struct MessageCard: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.text.opacity(0.06)))
    }
}

// MARK: - Menus

/// A tab's right-click menu: Rex's items (rename, mute, unread, move, close), then rexside's (pin, open in an
/// app; a change is looked at by opening it in VS Code from there).
struct TabMenu: View {
    let model: UIModel
    let tab: TabItem

    var body: some View {
        let unread = model.isUnread(tab)
        let place = model.position(of: tab)
        let muted = model.isMuted(tab)
        Button(L("Rename Tab…", zh: "重命名标签页…")) { model.beginRename(.tab(tab.id), current: tab.title) }
        Button(muted ? L("Unmute Tab", zh: "取消静音") : L("Mute Tab", zh: "静音")) { model.run(.setMuted(tab.id, !muted)) }
        Button(unread ? L("Mark as Read", zh: "标记为已读") : L("Mark as Unread", zh: "标记为未读")) { model.run(.setUnread(tab.id, !unread)) }
        Divider()
        Button(L("Move Tab Up", zh: "上移")) { model.run(.moveTab(tab.id, by: -1)) }.disabled(place.first)
        Button(L("Move Tab Down", zh: "下移")) { model.run(.moveTab(tab.id, by: 1)) }.disabled(place.last)
        Divider()
        Button(model.isPinned(tab) ? L("Unpin Tab", zh: "取消置顶") : L("Pin Tab", zh: "置顶")) { model.togglePin(tab) }
        OpenInMenu(model: model, path: model.openPath(tab))
        Divider()
        Button(L("Close Tab", zh: "关闭标签页")) { model.requestClose(tab) }
    }
}

/// `TabMenu` as buttons under the row's accessibility element, standing in for its children: what the menu and
/// the hover-only "×" do, reachable without hovering or right-clicking (VoiceOver, background automation, which
/// can only press what the tree shows). Only what can be done right now.
struct TabAccessibilityButtons: View {
    let model: UIModel
    let tab: TabItem

    var body: some View {
        let unread = model.isUnread(tab)
        let place = model.position(of: tab)
        let muted = model.isMuted(tab)
        Button(L("Rename Tab…", zh: "重命名标签页…")) { model.beginRename(.tab(tab.id), current: tab.title) }
        Button(muted ? L("Unmute Tab", zh: "取消静音") : L("Mute Tab", zh: "静音")) { model.run(.setMuted(tab.id, !muted)) }
        Button(unread ? L("Mark as Read", zh: "标记为已读") : L("Mark as Unread", zh: "标记为未读")) { model.run(.setUnread(tab.id, !unread)) }
        if !place.first { Button(L("Move Tab Up", zh: "上移")) { model.run(.moveTab(tab.id, by: -1)) } }
        if !place.last { Button(L("Move Tab Down", zh: "下移")) { model.run(.moveTab(tab.id, by: 1)) } }
        Button(model.isPinned(tab) ? L("Unpin Tab", zh: "取消置顶") : L("Pin Tab", zh: "置顶")) { model.togglePin(tab) }
        Button(L("Close Tab", zh: "关闭标签页")) { model.requestClose(tab) }
    }
}

/// A session title's right-click menu (Rex's, minus remote hosts and view options).
struct SessionMenu: View {
    let model: UIModel
    let session: SessionID
    let label: String

    var body: some View {
        Button(L("New Tab in Session", zh: "新建标签页")) { model.newTab(in: session) }
        Divider()
        Button(L("Rename Session…", zh: "重命名会话…")) { model.beginRename(.session(session), current: label) }
        Button(L("Close Session", zh: "关闭会话…")) { model.requestCloseSession(session) }
        Divider()
        Button(L("New Session", zh: "新建会话")) { model.newSession() }
    }
}

// MARK: - Inline editing and confirming

/// The name being edited in place. Return saves, Escape cancels, clicking away saves (like Finder).
struct InlineRenameField: View {
    let model: UIModel
    let font: Font
    @FocusState private var focused: Bool
    @State private var hadFocus = false

    var body: some View {
        @Bindable var ui = model.tabsUI
        TextField(L("Name", zh: "名字"), text: $ui.renameText)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.background))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.accent, lineWidth: 1))
            .focused($focused)
            .onSubmit { model.commitRename() }
            .onExitCommand { model.cancelRename() }
            .onKeyPress(.escape) { model.cancelRename(); return .handled }
            .onAppear {
                // The panel takes the keyboard as the edit starts (`panelKeyboard`); focus once it has.
                DispatchQueue.main.async { focused = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focused = true }
            }
            .onChange(of: focused) { old, new in
                if new { hadFocus = true } else if old, hadFocus { model.commitRename() }
            }
            // Clicking back into Rex takes the keyboard from the panel: that ends the edit too.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                if (note.object as? NSWindow)?.identifier?.rawValue == "sidebar" { model.commitRename() }
            }
            .accessibilityLabel(L("New name", zh: "新名字"))
    }
}

/// "关闭…？" with 取消 and 关闭, in place: no alert window (the panel never takes focus from Rex).
struct CloseConfirm: View {
    let model: UIModel
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text).lineLimit(2)
            if let detail { Text(detail).font(Theme.detailFont).foregroundStyle(Theme.secondary).lineLimit(2) }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                ConfirmButton(title: L("Cancel", zh: "取消"), destructive: false) { model.cancelClose() }
                ConfirmButton(title: L("Close", zh: "关闭"), destructive: true) { model.confirmClose() }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.text.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.error.opacity(0.35)))
        .padding(.trailing, 4).padding(.top, 2).padding(.bottom, 4)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

struct ConfirmButton: View {
    let title: String
    let destructive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 12, weight: destructive ? .semibold : .regular))
                .foregroundStyle(destructive ? Color.white : Theme.text)
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Capsule().fill(destructive ? Theme.error.opacity(hovering ? 1 : 0.85)
                                                       : Theme.text.opacity(hovering ? 0.14 : 0.09)))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHoverAlways { hovering = $0 }
    }
}
