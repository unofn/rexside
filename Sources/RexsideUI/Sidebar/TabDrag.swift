import AppKit
import SwiftUI
import RexsideCore
import RexKit

/// Dragging in All Tabs, like Rex's sidebar (user 2026-12-09: "Rex's drag is smooth"): the row (or session
/// title) lifts and follows the pointer, its own place closes and a gap opens where it would land, the
/// rows in between slide out of the way. Dropped, the lifted row settles into the gap and the list keeps
/// that order until Rex reports the move, so nothing jumps back. Dropping where it was, or outside the
/// list, puts it back.
struct TabDrag: Equatable {
    /// This drag, apart from a later one of the same row.
    let id = UUID()
    enum Item: Equatable {
        case tab(WindowID)
        case session(SessionID)
    }
    var item: Item
    /// Where it would land; nil: where it is (its own place stays open).
    var target: TabDrop?
    /// The dragged row's (or session title's) frame when the drag began, in the panel window (`.global`).
    var source: CGRect
    /// Where in that frame the pointer took hold.
    var grab: CGSize
    /// The row's indent (lineage depth), for the lifted copy.
    var indent: CGFloat = 0
    /// How tall the gap is: the row with the tabs spawned from it, which move along.
    var gapHeight: CGFloat
    /// Dragged with the mouse (not by a debug command), so a mouse button that went up ends it.
    var byPointer = true
    /// Dropped: settling into place while Rex makes the move.
    var released = false
    /// The lifted row has reached its place.
    var settled = false
    /// How many times the lifted row was sent somewhere to settle; only the last one's wait counts.
    var aim = 0

    var tab: WindowID? { if case .tab(let w) = item { w } else { nil } }
    var session: SessionID? { if case .session(let s) = item { s } else { nil } }
}

/// Where a drag lands.
struct TabDrop: Equatable {
    /// A tab: the session it lands in. A session: nil.
    var session: SessionID?
    /// What it lands in front of in Rex's order (a tab, or a session); nil: at the end.
    var before: String?
    /// Where the gap opens: in front of this shown row (or session title); nil: after the session's last
    /// row (or the last session).
    var gapBefore: String?
    /// Into a folded session: no gap, its title lights up.
    var into = false
}

/// Works out drop targets from the rows and session titles as laid out (pure, see `TabDragTests`).
enum TabDropPlanner {
    struct Row: Equatable {
        let tab: WindowID
        let session: SessionID
        let frame: CGRect
    }

    struct Header: Equatable {
        let session: SessionID
        let frame: CGRect
        var folded = false
    }

    /// How far outside the list a drop still counts; farther out puts it back.
    static let slack: CGFloat = 40

    /// A tab dragged to `p`: in front of the shown row under the pointer (its upper half) or of the next
    /// one in its session (lower half); on a session's title, first in that session (or into it, when
    /// folded). `rows` are the other shown rows; `order` is each session's tabs in Rex's order.
    static func tabTarget(at p: CGPoint, dragging: WindowID, rows: [Row], headers: [Header],
                          order: [SessionID: [WindowID]]) -> TabDrop? {
        let rows = rows.filter { $0.tab != dragging }.sorted { $0.frame.minY < $1.frame.minY }
        guard let bounds = bounds(rows.map(\.frame) + headers.map(\.frame)), inside(p, bounds) else { return nil }
        enum Hit { case row(Row), header(Header) }
        let hits: [(frame: CGRect, hit: Hit)] = rows.map { ($0.frame, .row($0)) } + headers.map { ($0.frame, .header($0)) }
        guard let nearest = hits.min(by: { distance(p.y, $0.frame) < distance(p.y, $1.frame) }) else { return nil }
        var drop: TabDrop
        switch nearest.hit {
        case .header(let h):
            if h.folded {
                drop = TabDrop(session: h.session, before: order[h.session]?.first { $0 != dragging }, gapBefore: nil, into: true)
            } else {
                let first = rows.first { $0.session == h.session }
                drop = TabDrop(session: h.session, before: first?.tab, gapBefore: first?.tab)
            }
        case .row(let r):
            if p.y < r.frame.midY {
                drop = TabDrop(session: r.session, before: r.tab, gapBefore: r.tab)
            } else {
                let next = rows.first { $0.session == r.session && $0.frame.minY > r.frame.minY }
                drop = TabDrop(session: r.session, before: next?.tab, gapBefore: next?.tab)
            }
        }
        // Where it already is: its own place stays open. Next in Rex's order among the rows shown: a hidden
        // tab in between (pinned, or nested under a tab elsewhere) doesn't make it a move.
        if let current = order.first(where: { $0.value.contains(dragging) }), current.key == drop.session,
           let i = current.value.firstIndex(of: dragging) {
            let shown = Set(rows.map(\.tab))
            let next = current.value[(i + 1)...].first { shown.contains($0) }
            if drop.before == next { return nil }
        }
        if drop.before == dragging { return nil }
        return drop
    }

    /// A session's title dragged to `p`: in front of the session whose title, or upper half of its rows, the
    /// pointer is on, else in front of the next one. `headers` are the other sessions' titles;
    /// `lastRowBottom` where each one's rows end; `order` is Rex's session order.
    static func sessionTarget(at p: CGPoint, dragging: SessionID, headers: [Header], lastRowBottom: [SessionID: CGFloat],
                              order: [SessionID]) -> TabDrop? {
        let groups = headers.filter { $0.session != dragging }.sorted { $0.frame.minY < $1.frame.minY }.map { h in
            (session: h.session, title: h.frame,
             frame: CGRect(x: h.frame.minX, y: h.frame.minY, width: h.frame.width,
                           height: max(h.frame.height, (lastRowBottom[h.session] ?? h.frame.maxY) - h.frame.minY)))
        }
        guard let bounds = bounds(groups.map(\.frame)), inside(p, bounds),
              let i = groups.indices.min(by: { distance(p.y, groups[$0].frame) < distance(p.y, groups[$1].frame) })
        else { return nil }
        let g = groups[i]
        let upper = p.y < g.title.maxY || p.y < g.frame.midY
        let before = upper ? g.session : (i + 1 < groups.count ? groups[i + 1].session : nil)
        let next = order.firstIndex(of: dragging).flatMap { $0 + 1 < order.count ? order[$0 + 1] : nil }
        if before == next { return nil }
        return TabDrop(session: nil, before: before, gapBefore: before)
    }

    private static func bounds(_ frames: [CGRect]) -> CGRect? {
        frames.reduce(nil) { $0?.union($1) ?? $1 }
    }

    private static func inside(_ p: CGPoint, _ r: CGRect) -> Bool {
        r.insetBy(dx: -slack / 2, dy: -slack).contains(p)
    }

    private static func distance(_ y: CGFloat, _ r: CGRect) -> CGFloat {
        y < r.minY ? r.minY - y : y > r.maxY ? y - r.maxY : 0
    }
}

// MARK: - The model's side

extension UIModel {
    /// The rows a drag can land next to: not pinned ones, and not the tabs spawned from the dragged one
    /// (they go with it, hidden in its closed place, where their frames still are).
    private func dropRows(dragging: WindowID?) -> [TabDropPlanner.Row] {
        let tabs = monitor.tabs
        var skip = Set(settings.settings.pinnedTabs)
        if let dragging {
            let parentOf = TabTree.parents(of: tabs)
            for t in tabs {
                var p = parentOf[t.id], hops = 0
                while let q = p, hops < tabs.count {
                    if q == dragging { skip.insert(t.id); break }
                    p = parentOf[q]; hops += 1
                }
            }
        }
        return tabs.compactMap { t in
            guard !skip.contains(t.id), let f = tabsUI.rowFrames[t.id], f.height > 1 else { return nil }
            return TabDropPlanner.Row(tab: t.id, session: t.sessionID, frame: f)
        }
    }

    private var dropHeaders: [TabDropPlanner.Header] {
        tabsUI.sessionFrames.map { TabDropPlanner.Header(session: $0.key, frame: $0.value, folded: sessionCollapsed($0.key)) }
    }

    func dropTarget(_ item: TabDrag.Item, at point: CGPoint) -> TabDrop? {
        // Above or below the visible list (it scrolls there): the row at that edge.
        var p = point
        if let list = tabsUI.listFrame, list.height > 2 { p.y = min(max(p.y, list.minY + 1), list.maxY - 1) }
        switch item {
        case .tab(let w):
            let order = Dictionary(monitor.sessions.map { ($0.id, $0.windows.map(\.id)) }, uniquingKeysWith: { a, _ in a })
            return TabDropPlanner.tabTarget(at: p, dragging: w, rows: dropRows(dragging: w), headers: dropHeaders, order: order)
        case .session(let s):
            var bottom: [SessionID: CGFloat] = [:]
            for r in dropRows(dragging: nil) { bottom[r.session] = max(bottom[r.session] ?? -.infinity, r.frame.maxY) }
            return TabDropPlanner.sessionTarget(at: p, dragging: s, headers: dropHeaders, lastRowBottom: bottom,
                                                order: monitor.sessions.map(\.id))
        }
    }

    /// The pointer moved while dragging `item` (indented by `indent`), which was taken hold of at `start`.
    func dragMoved(_ item: TabDrag.Item, from start: CGPoint, to p: CGPoint, indent: CGFloat = 0) {
        // A new drag while the last one still settles (or one whose gesture went away): that one is done.
        if let d = tabsUI.drag, d.released || d.item != item { clearDrag() }
        if tabsUI.drag == nil {
            let frame: CGRect? = switch item {
            case .tab(let w): tabsUI.rowFrames[w]
            case .session(let s): tabsUI.sessionFrames[s]
            }
            guard let frame else { return }
            hoverCard = nil
            commitRename()
            tabsUI.confirming = nil
            tabsUI.dragPointer = p
            withAnimation(TabDragLook.slide) {
                let node: CGFloat? = if case .tab(let w) = item { tabsUI.nodeHeights[w] } else { nil }
                tabsUI.drag = TabDrag(item: item, target: nil, source: frame,
                                      grab: CGSize(width: start.x - frame.minX, height: start.y - frame.minY), indent: indent,
                                      gapHeight: max(frame.height, node ?? 0))
            }
        }
        tabsUI.dragPointer = p
        let target = dropTarget(item, at: p)
        if target != tabsUI.drag?.target {
            withAnimation(TabDragLook.slide) { tabsUI.drag?.target = target }
        }
    }

    /// Dropped at `p`: the lifted row settles into the gap (or back), the move goes to Rex, and the list
    /// keeps the new order until Rex reports it (`dragLayout`, `settleDrag`).
    func dragEnded(_ item: TabDrag.Item, from start: CGPoint, at p: CGPoint) {
        dragMoved(item, from: start, to: p)
        guard var drag = tabsUI.drag, !drag.released else { return }
        drag.released = true
        // Into the gap; into a folded session, onto its title (fading out); put back, its own place as it is
        // now (the list may have scrolled since).
        let landing: CGRect = switch drag.target {
        case .some(let t) where t.into: t.session.flatMap { tabsUI.sessionFrames[$0] } ?? drag.source
        case .some: tabsUI.gapFrame ?? drag.source
        case nil: frame(of: item) ?? drag.source
        }
        settle(drag, to: landing)
        if let target = drag.target {
            // Rex said no: put it back now rather than after the wait below.
            let putBack: @MainActor () -> Void = { [weak self] in
                guard let self, self.tabsUI.drag?.id == drag.id else { return }
                self.cancelDrag()
            }
            switch item {
            case .tab(let w):
                if let s = target.session { run(.placeTab(w, session: s, before: target.before), onFailure: putBack) }
            case .session(let s):
                run(.moveSession(s, before: target.before), onFailure: putBack)
            }
        }
        // Rex usually reports the move within a few hundred milliseconds; don't wait forever.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.tabsUI.drag?.id == drag.id else { return }
            self.clearDrag()
        }
    }

    private func frame(of item: TabDrag.Item) -> CGRect? {
        switch item {
        case .tab(let w): tabsUI.rowFrames[w]
        case .session(let s): tabsUI.sessionFrames[s]
        }
    }

    /// Sends the lifted row to `frame`; once it is there and Rex shows the move, the drag ends.
    private func settle(_ drag: TabDrag, to frame: CGRect) {
        var d = drag
        d.aim += 1
        d.settled = false
        let aim = d.aim
        withAnimation(TabDragLook.settle) {
            tabsUI.drag = d
            tabsUI.dragPointer = CGPoint(x: frame.minX + d.grab.width, y: frame.minY + d.grab.height)
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(TabDragLook.settleTime))
            guard let self, let now = self.tabsUI.drag, now.id == d.id, now.aim == aim else { return }
            self.tabsUI.drag?.settled = true
            self.settleDrag()
        }
    }

    /// The dropped row (or title) was laid out at `frame`. Where Rex put it can differ from where the gap
    /// was (a session the move emptied closes above it, say): the lifted row follows it there.
    func droppedRowMoved(_ item: TabDrag.Item, to frame: CGRect) {
        guard let d = tabsUI.drag, d.item == item, d.released, frame.height > 1,
              d.target == nil || landed(d) else { return }
        guard abs(frame.minY - (tabsUI.dragPointer.y - d.grab.height)) > 0.5 else { return }
        settle(d, to: frame)
    }

    /// Whether Rex shows the dropped item where it was dropped.
    private func landed(_ drag: TabDrag) -> Bool {
        guard let target = drag.target else { return false }
        func landed(_ ids: [String], _ id: String) -> Bool {
            guard let i = ids.firstIndex(of: id) else { return false }
            return target.before.map { i + 1 < ids.count && ids[i + 1] == $0 } ?? (i == ids.count - 1)
        }
        return switch drag.item {
        case .tab(let w): target.session.flatMap { monitor.session($0) }.map { landed($0.windows.map(\.id), w) } ?? false
        case .session(let s): landed(monitor.sessions.map(\.id), s)
        }
    }

    /// How the list draws a drag now (nil: no drag). Once Rex shows the move, the row is drawn in its new
    /// place (hidden until the lifted row has settled on it) and the gap goes, in the same update that
    /// moves it, so nothing flashes.
    var dragLayout: DragLayout? {
        guard let d = tabsUI.drag else { return nil }
        if d.released, landed(d) { return DragLayout(item: d.item, collapseSource: false, gap: nil) }
        return DragLayout(item: d.item, collapseSource: d.target != nil, gap: d.target)
    }

    /// Ends a dropped drag once the lifted row has settled and Rex shows the move (or it was put back).
    func settleDrag() {
        guard let d = tabsUI.drag, d.released, d.settled else { return }
        if d.target == nil || landed(d) { clearDrag() }
    }

    /// Puts a drag back where it was, the rows sliding back.
    func cancelDrag() {
        withAnimation(TabDragLook.slide) {
            tabsUI.drag = nil
            tabsUI.gapFrame = nil
        }
    }

    /// A drag whose row went away mid-drag (its tab closed, or lineage moved the row under its parent) loses
    /// its gesture and never hears the mouse go up. Called while dragging, about every frame: once the button
    /// has been up for a moment (the drop itself arrives sooner), or the dragged tab or session is gone, it is
    /// put back.
    func checkLostDrag() {
        guard let d = tabsUI.drag, !d.released else { tabsUI.mouseUpSince = nil; return }
        let gone = switch d.item {
        case .tab(let w): !monitor.sessions.contains { $0.windows.contains { $0.id == w } }
        case .session(let s): monitor.session(s) == nil
        }
        if gone { return cancelDrag() }
        guard d.byPointer, NSEvent.pressedMouseButtons & 1 == 0 else { tabsUI.mouseUpSince = nil; return }
        let now = ContinuousClock.now
        guard let since = tabsUI.mouseUpSince else { tabsUI.mouseUpSince = now; return }
        if now - since > .milliseconds(300) {
            tabsUI.mouseUpSince = nil
            cancelDrag()
        }
    }

    /// Recomputes where the drag lands, for the pointer where it is (the list scrolled under it).
    func refreshDragTarget() {
        guard let d = tabsUI.drag, !d.released else { return }
        let t = dropTarget(d.item, at: tabsUI.dragPointer)
        if t != d.target { withAnimation(TabDragLook.slide) { tabsUI.drag?.target = t } }
    }

    /// The row is already drawn where it lands, so without animation; a dragged session's rows come back
    /// sliding open.
    func clearDrag() {
        let session = tabsUI.drag?.session != nil
        var t = Transaction(animation: session ? TabDragLook.slide : nil)
        t.disablesAnimations = !session
        withTransaction(t) {
            tabsUI.drag = nil
            tabsUI.gapFrame = nil
        }
    }
}

/// See `UIModel.dragLayout`.
struct DragLayout: Equatable {
    var item: TabDrag.Item
    /// The dragged row's own place is closed (it lands elsewhere).
    var collapseSource: Bool
    /// Where the gap opens.
    var gap: TabDrop?

    var tab: WindowID? { if case .tab(let w) = item { w } else { nil } }
    var session: SessionID? { if case .session(let s) = item { s } else { nil } }
}

enum TabDragLook {
    static let slide = Animation.snappy(duration: 0.22)
    static let settleTime = 0.18
    static let settle = Animation.easeOut(duration: settleTime)
    static let lift: CGFloat = 1.02
}

// MARK: - Views

extension View {
    /// Drag this row or title (All Tabs only). A click without moving stays a click.
    func tabDraggable(_ model: UIModel, _ item: TabDrag.Item, indent: CGFloat = 0, enabled: Bool = true) -> some View {
        gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { v in model.dragMoved(item, from: v.startLocation, to: v.location, indent: indent) }
            .onEnded { v in model.dragEnded(item, from: v.startLocation, at: v.location) },
            including: enabled ? .all : .subviews)
    }

    /// The dragged row's own place: open (invisible) while it would land where it is, closed otherwise.
    func dragSource(_ model: UIModel, _ item: TabDrag.Item) -> some View {
        let layout = model.dragLayout
        let isSource = layout?.item == item
        let closed = isSource && layout?.collapseSource == true
        return frame(height: closed ? 0 : nil, alignment: .top)
            .clipped()
            .opacity(isSource ? 0 : 1)
    }
}

/// Where the dragged row would land: empty space as tall as the row.
struct TabDropGap: View {
    let model: UIModel
    @State private var owner = UUID()

    var body: some View {
        Color.clear
            .frame(height: model.tabsUI.drag?.gapHeight ?? TabLook.rowHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                model.tabsUI.gapFrame = $0
                model.tabsUI.frameOwners["gap"] = owner
            }
            // Only its own: the gap may already have opened elsewhere.
            .onDisappear {
                if model.tabsUI.frameOwners["gap"] == owner {
                    model.tabsUI.gapFrame = nil
                    model.tabsUI.frameOwners["gap"] = nil
                }
            }
            .transition(.identity)
    }
}

/// The lifted row (or session title) under the pointer, over the whole side panel (not clipped by the
/// list's scroll view). Dropped, it loses its lift (scale, shadow, the background a row has only while
/// lifted) as it settles, so it looks like the row by the time the row replaces it.
struct TabDragGhost: View {
    let model: UIModel

    var body: some View {
        GeometryReader { g in
            if let drag = model.tabsUI.drag {
                let origin = g.frame(in: .global).origin
                let p = model.tabsUI.dragPointer
                let into = drag.released && drag.target?.into == true
                content(drag)
                    .frame(width: drag.source.width, height: drag.source.height)
                    .scaleEffect(drag.released ? (into ? 0.9 : 1) : TabDragLook.lift)
                    .shadow(color: .black.opacity(drag.released ? 0 : 0.35), radius: 10, y: 4)
                    .opacity(into ? 0 : 1)
                    .offset(x: drag.source.minX - origin.x, y: p.y - drag.grab.height - origin.y)
            }
        }
        .allowsHitTesting(false)
    }

    /// Drawn like `TabRowShell` and `SessionHeader` draw it.
    @ViewBuilder private func content(_ drag: TabDrag) -> some View {
        if let w = drag.tab, let tab = model.monitor.tabs.first(where: { $0.id == w }) {
            let shape = RoundedRectangle(cornerRadius: TabLook.rowHeight / 2, style: .continuous)
            let selected = model.focusedTab == w
            TabRowLabel(model: model, tab: tab)
                .padding(.leading, 8).padding(.trailing, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background {
                    shape.fill(Theme.selected).overlay(shape.strokeBorder(Theme.text.opacity(0.07)))
                        .opacity(drag.released && !selected ? 0 : 1)
                }
                .background(shape.fill(Theme.chrome).opacity(drag.released ? 0 : 1))
                .padding(.leading, drag.indent)
        } else if let s = drag.session, let session = model.monitor.session(s) {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            Text(session.label).font(Theme.sectionFont).foregroundStyle(Theme.section).lineLimit(1)
                .padding(.leading, 8).padding(.trailing, 10).padding(.top, 13).padding(.bottom, 5)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background {
                    ZStack {
                        shape.fill(Theme.chrome)
                        shape.fill(Theme.selected)
                    }
                    .padding(.top, 8)
                    .opacity(drag.released ? 0 : 1)
                }
        }
    }
}
