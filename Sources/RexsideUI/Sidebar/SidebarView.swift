import SwiftUI
import RexsideCore
import RexKit

/// The side panel's content: repos with their worktrees on top, then the tab list that replaces Rex's own
/// sidebar (decisions 9). Drawn like Rex's chrome. Its window becomes key only while a name is edited
/// inline (`UIModel.panelKeyboard`).
public struct SidebarView: View {
    let model: UIModel
    @State private var reposHeight: CGFloat = 0
    /// The repo section's height while the divider is being dragged.
    @State private var dragHeight: CGFloat?
    @State private var dragStart: CGFloat = 0
    /// The tab list's scroll position, moved while dragging near its edges.
    @State private var tabsScroll = ScrollPosition(edge: .top)
    /// The tab list's content, in the panel window (`.global`): with the list's frame, how far it scrolled.
    @State private var tabsContent: CGRect?

    public init(model: UIModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let notice = model.panelNotice { NoticeView(notice: notice).padding(.horizontal, 10).padding(.bottom, 6) }
            GeometryReader { geo in
                let total = geo.size.height
                let shown = reposShown(total: total)
                VStack(spacing: 0) {
                    if !model.repoEntries().isEmpty {
                        ScrollView {
                            ReposSection(model: model)
                                .padding(.horizontal, 8).padding(.bottom, 8)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reposHeight = $0 }
                        }
                        .scrollIndicators(.never)
                        .frame(height: shown)
                        SplitHandle(
                            canShrink: shown > Self.reposMin + 0.5,
                            canGrow: shown < total - Self.listMin - 0.5,
                            onDrag: { dy in
                                if dragHeight == nil { dragStart = shown }
                                dragHeight = clampRepos(dragStart + dy, total: total)
                            },
                            onEnd: {
                                // It stays where it was let go.
                                if let h = dragHeight, total > 0 { model.settings.settings.reposShare = Double(h / total) }
                                dragHeight = nil
                            },
                            // Back to fitting the repos, gliding there.
                            onReset: { withAnimation(.snappy) { model.settings.settings.reposShare = nil } })
                        .zIndex(1)
                    }
                    // Rex's own sidebar, replicated (decisions 9).
                    ScrollView {
                        TabsSection(model: model)
                            .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 10)
                            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tabsContent = $0 }
                    }
                    .scrollIndicators(.never)
                    .scrollPosition($tabsScroll)
                    .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { old, new in
                        if old != new, model.hoverCard != nil { model.hoverCard = nil }
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.tabsUI.listFrame = $0 }
                    .task(id: model.tabsUI.drag != nil) { await autoScroll() }
                }
            }
            if let item = model.undoableClose {
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack(spacing: 6) {
                    Text(model.undoBarTitle(item)).font(Theme.detailFont).foregroundStyle(Theme.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    ConfirmButton(title: L("Undo", zh: "撤销"), destructive: false) { model.reopenClosed() }
                    DarkIconButton(symbol: "xmark", help: L("Hide", zh: "隐藏")) { model.dismissUndo() }
                }
                .padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 6)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let banner = model.banner {
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.blocked).font(.caption)
                    Text(banner).font(Theme.detailFont).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    DarkIconButton(symbol: "xmark", help: L("Close", zh: "关闭")) { model.dismissBanner() }
                }
                .padding(8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: model.banner)
        .animation(.snappy, value: model.undoableClose?.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A dragged tab or session title, above everything, also past the list's edges.
        .overlay { TabDragGhost(model: model) }
        .clipShape(RoundedRectangle(cornerRadius: Theme.windowRadius, style: .continuous))
        .modifier(RexChromeBackground(shape: RoundedRectangle(cornerRadius: Theme.windowRadius, style: .continuous)))
        .environment(\.colorScheme, Theme.isDark ? .dark : .light)
    }

    /// While a tab or session is dragged near the tab list's top or bottom edge (or past it), the list
    /// scrolls, faster the closer to the edge, and the drop point follows.
    private func autoScroll() async {
        let zone: CGFloat = 40, fastest: CGFloat = 14 // points per tick, about 60 ticks a second
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            guard let drag = model.tabsUI.drag else { return }
            model.checkLostDrag()
            guard !drag.released, let list = model.tabsUI.listFrame, let content = tabsContent else { continue }
            let y = model.tabsUI.dragPointer.y
            let depth: CGFloat = y < list.minY + zone ? -(list.minY + zone - y) : y > list.maxY - zone ? y - (list.maxY - zone) : 0
            guard depth != 0 else { continue }
            let step = min(abs(depth) / zone, 1) * fastest * (depth < 0 ? -1 : 1)
            let offset = list.minY - content.minY
            let to = min(max(offset + step, 0), max(0, content.height - list.height))
            guard abs(to - offset) > 0.5 else { continue }
            tabsScroll.scrollTo(y: to)
            model.refreshDragTarget()
        }
    }

    private func reposShown(total: CGFloat) -> CGFloat {
        RepoSplit.shown(content: reposHeight, total: total, dragged: dragHeight, share: model.settings.settings.reposShare)
    }

    private static let reposMin = RepoSplit.reposMin
    private static let listMin = RepoSplit.listMin

    private func clampRepos(_ h: CGFloat, total: CGFloat) -> CGFloat { RepoSplit.clamp(h, total: total) }

    private var header: some View {
        HStack(spacing: 6) {
            if model.panelFloating {
                WindowDragHandle().frame(width: 12, height: 18).onHoverAlways(cursor: .openHand) { _ in }
                    .help(L("Drag to move the sidebar", zh: "拖动侧栏"))
            }
            SidebarViewSwitcher(model: model)
            if !model.monitor.connectionState.isConnected {
                ConnectionDot(state: model.monitor.connectionState)
            }
            Spacer(minLength: 4)
            TabsToolbar(model: model)
            DarkIconButton(symbol: "gearshape", help: L("Settings", zh: "设置")) { model.openSettings() }
        }
        .padding(.leading, 12).padding(.trailing, 10)
        // As tall as Rex's title bar, so the lists start level with Rex's own sidebar.
        .frame(height: 48)
    }
}

/// The panel's backing, drawn the way Rex draws its own window chrome (see `RexChrome`), with Rex's corner
/// radius and a hairline edge, so the panel reads as part of Rex's window.
struct RexChromeBackground<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        Group {
            if RexLook.shared.snapshotting, RexLook.shared.chrome != .useTheme, RexLook.shared.chrome != .system {
                // A flat stand-in for the glass, roughly what it looks like over a dark desktop.
                content.background(Theme.chrome.mix(with: Theme.text, by: 0.08), in: shape)
            } else {
                // Glass under a mostly opaque layer of the theme's surface color. Rex's own recipe (glass
                // tinted 50% over a 40% black backdrop) comes out far denser in Rex than the same values on
                // SwiftUI glass, which let a light window behind show straight through (seen over Chrome).
                // Measured on screen next to Rex with Merino Dark: #161a22 here against #17191d for Rex's
                // sidebar. Light themes and the modern style use the same idea but weren't measured.
                switch RexLook.shared.chrome {
                case .blendTheme, .sequoia:
                    content
                        .background(Theme.chrome.opacity(Theme.isDark ? 0.8 : 0.72), in: shape)
                        .glassEffect(.regular, in: shape)
                case .modern:
                    content
                        .background(Color.black.opacity(Theme.isDark ? 0.62 : 0.08), in: shape)
                        .glassEffect(.regular, in: shape)
                case .useTheme:
                    content.background(RexLook.shared.palette.color("canvas"), in: shape)
                case .system:
                    content.background(Color(nsColor: .windowBackgroundColor), in: shape)
                }
            }
        }
        .overlay(shape.strokeBorder(Theme.text.opacity(Theme.isDark ? 0.09 : 0.12), lineWidth: 0.7))
    }
}

/// How tall the repo section is (pure, see `RepoSplitTests`). By default it fits its content, at most 45% of
/// the height. Dragged, the divider follows the pointer and stays where it is let go, also below the end of
/// the repos (remembered as a share of the height) until a double-click goes back to the default (user
/// 2026-12-10, with a screenshot of the divider left low: "我是想要这样子的"; a cap that sprang back to the
/// content, or wouldn't go past it, wasn't it).
enum RepoSplit {
    static let reposMin: CGFloat = 32
    /// What the tab list keeps at least.
    static let listMin: CGFloat = 90
    static let defaultShare: CGFloat = 0.45

    /// `dragged`: where the divider is while being dragged; `share`: where it was last let go.
    static func shown(content: CGFloat, total: CGFloat, dragged: CGFloat?, share: Double?) -> CGFloat {
        if let dragged { return clamp(dragged, total: total) }
        if let share { return clamp(CGFloat(share) * total, total: total) }
        return min(content, clamp(total * defaultShare, total: total))
    }

    static func clamp(_ h: CGFloat, total: CGFloat) -> CGFloat {
        max(reposMin, min(h, total - listMin))
    }
}

/// The divider between the repo section and the tab list: blue under the pointer, drag it to set how tall
/// the repo section is (it follows the pointer and stays where let go), double-click to go back to the
/// default (fit the repos, at most 45%). One point tall in the layout,
/// a few points of grab area either side. The pointer is the system's row-resize one, showing only the way
/// it can still go at the hard limits (the repos' minimum, the tab list's minimum).
struct SplitHandle: View {
    let canShrink: Bool
    let canGrow: Bool
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void
    let onReset: () -> Void
    @State private var hovering = false
    @State private var dragging = false

    private var cursor: NSCursor {
        switch (canShrink, canGrow) {
        case (true, false): .rowResize(directions: [.up])
        case (false, true): .rowResize(directions: [.down])
        default: .rowResize
        }
    }

    var body: some View {
        let lit = hovering || dragging
        Rectangle().fill(lit ? Theme.accent : Theme.divider)
            .frame(height: lit ? 2 : 1)
            .frame(maxWidth: .infinity)
            .frame(height: 9)
            .contentShape(Rectangle())
            .onHoverAlways(cursor: cursor) { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
            .padding(.vertical, -4)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    dragging = true
                    onDrag(v.translation.height)
                    cursor.set()
                }
                .onEnded { _ in
                    dragging = false
                    // Let go off the divider: back to the arrow (on it, its hover keeps the resize pointer).
                    if !hovering { NSCursor.arrow.set() }
                    onEnd()
                })
            .onTapGesture(count: 2) { onReset() }
            .help(L("Drag to resize the repo section; double-click to fit it to its contents",
                    zh: "拖动调整仓库区高度，双击恢复按内容自适应"))
            .accessibilityElement()
            .accessibilityLabel(L("Divider between repos and tabs", zh: "仓库区和标签页列表的分隔线"))
            .accessibilityAction(named: L("Fit to Contents", zh: "恢复按内容自适应")) { onReset() }
    }
}

/// Green when connected; otherwise a colored dot plus what's wrong.
struct ConnectionDot: View {
    let state: RexConnectionState
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            if !state.isConnected {
                Text(text).font(Theme.detailFont).foregroundStyle(Theme.secondary).transition(.opacity)
            }
        }
        .animation(.snappy, value: state.isConnected)
        .help(help)
    }

    private var color: Color {
        switch state {
        case .connected: Theme.green
        case .connecting: Theme.blocked
        case .disconnected: Theme.error
        }
    }

    private var text: String {
        switch state {
        case .connected: L("Connected", zh: "已连接")
        case .connecting: L("Connecting", zh: "连接中")
        case .disconnected: L("Disconnected", zh: "已断开")
        }
    }

    private var help: String {
        if case .disconnected(let reason, _) = state { return reason }
        return L("Rex: \(text)", zh: "Rex：\(text)")
    }
}

/// Something the user should know about the panel itself (e.g. following needs Accessibility).
public struct PanelNotice: Equatable {
    public var text: String
    public var action: String?
    public init(text: String, action: String?) { self.text = text; self.action = action }
}

struct NoticeView: View {
    let notice: PanelNotice
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "info.circle").foregroundStyle(.blue).font(.caption)
            VStack(alignment: .leading, spacing: 3) {
                Text(notice.text).font(.caption).fixedSize(horizontal: false, vertical: true)
                if let a = notice.action { Text(a).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
}
