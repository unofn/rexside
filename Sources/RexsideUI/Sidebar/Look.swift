import SwiftUI
import RexsideCore

// The side panel's look, taken from Rex.app (`RexLook`): Rex's current theme colors, its glass chrome,
// its tab-row metrics and program glyphs; compact one-line rows; small animated status glyphs (a turning
// arc while working, a pulsing dot while waiting on the user).

@MainActor
enum Theme {
    private static var p: RexPalette { RexLook.shared.palette }
    static var isDark: Bool { p.isDark }

    /// Rex's pane color (the settings window's background).
    static var background: Color { p.color("terminalBackground") }
    /// What Rex tints its window glass with.
    static var chrome: Color { p.color("surface") }
    static var text: Color { p.color("content") }
    static var secondary: Color { p.color("contentSecondary") }
    static var tertiary: Color { p.color("contentTertiary") }
    static var section: Color { p.color("contentSecondary") }
    static var divider: Color { p.color("strokeSubtle") }
    /// Rex's tab hover (5% of the text color) and selected tab.
    static var hover: Color { p.color("content").opacity(0.05) }
    static var pressed: Color { p.color("content").opacity(0.10) }
    static var selected: Color { p.color("content").opacity(0.15) }

    // States, in the theme's own hues: done blue, working amber, waiting on the user orange, error red.
    static var blocked: Color { p.color("danger").mix(with: p.color("warning"), by: 0.45) }
    static var done: Color { p.color("info") }
    static var error: Color { p.color("danger") }
    static var working: Color { p.color("warning") }
    static var idle: Color { p.color("contentTertiary") }
    /// Open PRs and passing CI.
    static var green: Color { p.color("success") }
    static var merged: Color { p.color("terminalAnsi5") }
    /// Highlights (the divider under the pointer).
    static var accent: Color { p.color("accent") }
    static let claude = Color(hex: 0xD97757)

    /// Stable per-repo colors from the theme's ANSI hues (picked by a hash of the path).
    static func repoColor(_ path: String) -> Color {
        let keys = ["terminalAnsi6", "terminalAnsi5", "terminalAnsi3", "terminalAnsi1", "terminalAnsi2", "terminalAnsi4"]
        var h: UInt32 = 2166136261
        for b in path.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return p.color(keys[Int(h % UInt32(keys.count))])
    }

    static func color(_ state: AgentState) -> Color {
        switch state {
        case .blocked: blocked
        case .done: done
        case .error: error
        case .working: working
        case .idle: idle
        }
    }

    static let rowFont = Font.system(size: 13, weight: .regular)
    static let rowTitleFont = Font.system(size: 13, weight: .medium)
    static let detailFont = Font.system(size: 11.5)
    static let metaFont = Font.system(size: 11.5).monospacedDigit()
    static let sectionFont = Font.system(size: 11.5, weight: .semibold)
    /// Rex's group labels in its sidebar ("review-pr-5001", "rexside").
    static let groupFont = Font.system(size: 11.5, weight: .medium)

    /// Rex's tab rows: 28pt tall, 8pt continuous corners.
    static let rowHeight: CGFloat = 28
    static let rowRadius: CGFloat = 8
    /// Rex's window corners.
    static let windowRadius: CGFloat = 16

    /// The list's spring: quick, no overshoot to speak of.
    static let listAnimation = Animation.snappy(duration: 0.32)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// Which agent program a row is, by what it reports about itself or who set the terminal title.
enum AgentKind {
    case claude, codex, other

    init(_ agent: Agent) {
        let s = [agent.status.app, agent.titleOwner].compactMap { $0?.lowercased() }.joined(separator: " ")
        if s.contains("claude") { self = .claude } else if s.contains("codex") { self = .codex } else { self = .other }
    }
}

/// The program's icon as Rex draws it in its tabs: Rex's own glyph on a small rounded tile (Claude's orange
/// for Claude Code). Falls back to a symbol when Rex.app isn't there to borrow the glyph from.
struct AgentIcon: View {
    let kind: AgentKind

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(tile)
            if let glyph = RexLook.shared.glyph(kind.glyphName) {
                Image(nsImage: glyph).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 10, height: 10).foregroundStyle(ink)
            } else {
                Image(systemName: kind == .claude ? "asterisk" : kind == .codex ? "hexagon" : "terminal")
                    .font(.system(size: 8.5, weight: .bold)).foregroundStyle(ink)
            }
        }
        .frame(width: 16, height: 16)
    }

    private var tile: Color { kind == .claude ? Theme.claude : Theme.text.opacity(0.13) }
    private var ink: Color { kind == .claude ? .white : Theme.text.opacity(0.9) }
}

extension AgentKind {
    /// The name of Rex's glyph for this program.
    var glyphName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        case .other: "terminal"
        }
    }
}

/// A compact elapsed time that ticks and rolls its digits.
struct ElapsedText: View {
    let since: Date
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(formatWait(ctx.date.timeIntervalSince(since)))
                .font(Theme.metaFont)
                .foregroundStyle(Theme.tertiary)
                .contentTransition(.numericText())
                .animation(.snappy, value: formatWait(ctx.date.timeIntervalSince(since)))
        }
    }
}

/// Row chrome for the repo section, like Rex's tab rows: at least 28pt tall, 8pt continuous corners, a faint
/// fill under the pointer on every row (each has a ⊕ and a menu there; lighting only the rows a click
/// folds looked inconsistent, user 2026-12-10). With an action (a repo row folding its worktrees) the
/// whole row is clickable, with press feedback. No "selected" look: where Rex.app is shows in the tab
/// list below (decisions 3b).
struct RowChrome: ViewModifier {
    var indent: CGFloat = 0
    let action: (() -> Void)?
    @State private var hovering = false
    @State private var pressed = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, 8 + indent)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: Theme.rowHeight, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                    .fill(pressed ? Theme.pressed : hovering ? Theme.hover : .clear)
            }
            .contentShape(Rectangle())
            .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
            .onTapGesture {
                guard let action else { return }
                withAnimation(.easeOut(duration: 0.08)) { pressed = true }
                action()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    withAnimation(.easeOut(duration: 0.2)) { pressed = false }
                }
            }
            // A clickable row is a button for VoiceOver and other assistive tools; its own buttons stay reachable.
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(action != nil ? .isButton : [])
            .accessibilityAction { action?() }
    }
}

extension View {
    func rowChrome(indent: CGFloat = 0, action: (() -> Void)? = nil) -> some View {
        modifier(RowChrome(indent: indent, action: action))
    }
}

/// A section title like herdr's "Spaces" / "Agents 5": plain gray, count dimmer.
struct SectionLabel: View {
    let title: String
    var count: Int?
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 13)).foregroundStyle(Theme.secondary)
            if let count {
                Text("\(count)").font(.system(size: 13)).foregroundStyle(Theme.tertiary)
                    .contentTransition(.numericText()).animation(.snappy, value: count)
            }
        }
    }
}

/// A group title inside a section ("需要你", a session label), like herdr's "Pinned" / "dev".
struct GroupLabel: View {
    let title: String
    var body: some View {
        Text(title).font(Theme.groupFont).foregroundStyle(Theme.section).lineLimit(1)
            .padding(.leading, 9).padding(.top, 10).padding(.bottom, 3)
    }
}

/// A section group's header (herdr's "Pinned 1", "Working 2", "dev"): click to collapse or expand; the
/// chevron shows on hover and while collapsed.
struct GroupHeader: View {
    let title: String
    var count: Int?
    var color: Color = Theme.section
    let collapsed: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(Theme.groupFont).foregroundStyle(color).lineLimit(1)
            if let count {
                Text("\(count)").font(Theme.groupFont).foregroundStyle(Theme.tertiary)
                    .contentTransition(.numericText()).animation(.snappy, value: count)
            }
            Spacer(minLength: 4)
            if hovering || collapsed {
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.tertiary)
                    .rotationEffect(.degrees(collapsed ? -90 : 0))
                    .transition(.opacity)
            }
        }
        .padding(.leading, 9).padding(.trailing, 10).padding(.top, 10).padding(.bottom, 3)
        .contentShape(Rectangle())
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .onTapGesture { withAnimation(Theme.listAnimation) { toggle() } }
        .help(collapsed ? L("Expand", zh: "展开") : L("Collapse", zh: "收起"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { "\(title) \($0)" } ?? title)
        .accessibilityValue(collapsed ? L("Collapsed", zh: "已收起") : L("Expanded", zh: "已展开"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { withAnimation(Theme.listAnimation) { toggle() } }
    }
}

extension View {
    /// Shows `control` (a row's "…" or "×") over the trailing end of this content while `shown`, fading
    /// what is under it, without moving anything: swapping the control in used to reflow the row, so its
    /// name jumped as the pointer came and went.
    func trailingHoverControl<C: View>(_ shown: Bool, fade: CGFloat = 10, width: CGFloat = 24,
                                       @ViewBuilder _ control: () -> C) -> some View {
        mask {
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: shown ? fade : 0)
                Color.clear.frame(width: shown ? width : 0)
            }
        }
        .overlay(alignment: .trailing) { if shown { control() } }
    }
}

/// Hover that works in the side panel. SwiftUI's `onHover` only tracks while rexside is the active app,
/// and rexside never is: the panel doesn't take focus from Rex, which stays in front. This is an AppKit
/// tracking area that is always active; it lets clicks through and can set the pointer while inside.
struct AlwaysHover: NSViewRepresentable {
    var cursor: NSCursor?
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let v = TrackingView()
        v.onChange = onChange
        v.cursor = cursor
        return v
    }

    func updateNSView(_ v: TrackingView, context: Context) {
        v.onChange = onChange
        v.cursor = cursor
    }

    final class TrackingView: NSView {
        var onChange: ((Bool) -> Void)?
        var cursor: NSCursor?
        private var inside = false
        private var area: NSTrackingArea?

        /// Every tracking view on screen, so that one pointer event can settle them all.
        private static let all = NSHashTable<TrackingView>.weakObjects()
        /// Runs while some view is lit (see `settle`).
        private static var poll: Timer?
        /// Where the pointer is (screen coordinates) and whether a mouse button is down; tests replace them.
        static var pointer: () -> NSPoint = { NSEvent.mouseLocation }
        static var buttonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

        var isLit: Bool { inside }

        override func hitTest(_ point: NSPoint) -> NSView? { nil } // clicks and drags go to the content

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { Self.all.add(self) } else { Self.all.remove(self) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let a = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                   owner: self)
            addTrackingArea(a)
            area = a
            // The view moved or resized (the divider after a double-click, a row sliding up when another
            // goes away): a pointer that hasn't moved gets no enter or exit, so look where it is now.
            DispatchQueue.main.async { [weak self] in self?.recheck() }
        }

        override func mouseEntered(with event: NSEvent) { Self.settle(window) }
        override func mouseMoved(with event: NSEvent) {
            if let cursor, inside { cursor.set() }
            Self.settle(window)
        }
        override func mouseExited(with event: NSEvent) { Self.settle(window) }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { set(false) } // a row going away mustn't stay hovered
            super.viewWillMove(toWindow: newWindow)
        }

        /// Every view in `window` looks where the pointer is now. AppKit's enter and exit events go missing
        /// (an area replaced while the pointer is in it, the panel hidden under the pointer, a drag), and a
        /// row that missed its exit stayed lit until the pointer crossed it again, so after a while every
        /// row was lit. Now any pointer event in the window, and a short poll while something is lit, puts
        /// all of them right: only the views under the pointer are lit.
        static func settle(_ window: NSWindow?) {
            for v in all.allObjects where v.window === window { v.recheck() }
        }

        private func recheck() { set(pointerIsInside()) }

        private func pointerIsInside() -> Bool {
            guard let window, window.isVisible, !window.ignoresMouseEvents, window.alphaValue > 0 else { return false }
            let p = convert(window.convertPoint(fromScreen: Self.pointer()), from: nil)
            // `visibleRect` alone isn't enough: views don't clip to their bounds, so it is the whole visible
            // part of the parent, and with it every row of a section counted as under the pointer.
            guard visibleRect.intersection(bounds).contains(p) else { return false }
            // While a button is held (dragging the divider over the rows) nothing new lights up; the view
            // being pressed stays lit.
            return inside || !Self.buttonDown()
        }

        private func set(_ value: Bool) {
            guard value != inside else { return }
            inside = value
            // Leaving while a button is held (a drag that started here) leaves the pointer to the drag, which
            // puts it back when it ends; resetting it here flashed the arrow mid-drag.
            if let cursor, value || !Self.buttonDown() {
                (value ? cursor : NSCursor.arrow).set()
                if value { BackgroundCursor.check(cursor, "\(cursor.hotSpot)") }
            }
            onChange?(value)
            Self.pollWhileLit()
        }

        static func pollTick() {
            for v in all.allObjects where v.inside { v.recheck() }
        }

        /// The pointer leaving the panel altogether sends nothing anywhere if the exit went missing, so lit
        /// views also check themselves four times a second until none is lit.
        private static func pollWhileLit() {
            let lit = all.allObjects.contains { $0.inside }
            if lit, poll == nil {
                poll = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in
                    MainActor.assumeIsolated { pollTick() }
                }
            } else if !lit, let p = poll {
                p.invalidate()
                poll = nil
            }
        }
    }
}

extension View {
    /// Like `onHover`, but also while another app is in front (see `AlwaysHover`).
    func onHoverAlways(cursor: NSCursor? = nil, perform: @escaping (Bool) -> Void) -> some View {
        overlay(AlwaysHover(cursor: cursor, onChange: perform))
    }
}

/// A small borderless icon button for the dark panel.
struct DarkIconButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 5).fill(hovering ? Theme.hover : .clear))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .help(help)
        .accessibilityLabel(help)
    }
}
