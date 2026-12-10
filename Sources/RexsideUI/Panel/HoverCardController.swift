import AppKit
import SwiftUI
import Observation
import RexsideCore

/// The card's window: borderless, never key or main, transparent to the mouse (clicks land on whatever is
/// under it), on all spaces like the panel. While shown it is a child of the panel, so it moves with it.
final class HoverCardWindow: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: HoverCardView.width, height: 100),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        ignoresMouseEvents = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        identifier = NSUserInterfaceItemIdentifier("hovercard")
        alphaValue = 0
    }
}

/// Shows `UIModel.hoverCard` as a card beside the panel (Rex's activity popover; system tooltips don't show
/// while Rex is in front). It appears after the pointer rests a moment, follows the pointer from row to row
/// without blinking, fades out when the request goes away, and hides with the panel or when the tab closes.
/// It never takes focus, never activates rexside and never takes a click.
@MainActor
final class HoverCardController {
    struct Request: Equatable {
        var card: HoverCard
        var content: HoverCardContent
    }

    let window = HoverCardWindow()
    private let host: NSHostingView<HoverCardView>
    private let panel: NSWindow
    private let model: UIModel
    private let side: @MainActor () -> PanelSide
    private let headless: Bool
    /// How long the pointer rests on a row before the first card shows (then rows switch at once).
    var showDelay: Duration = .milliseconds(500)
    /// Between leaving a row and entering the next the request may briefly be nil: don't blink.
    var hideGrace: Duration = .milliseconds(90)

    /// The latest request.
    private var latest: Request?
    /// Showing or fading in (not fading out).
    private(set) var isShown = false
    /// The card on screen, for repositioning.
    private(set) var shownCard: HoverCard?
    /// The request the panel hid under: not shown again until the sidebar asks for something else.
    private var suppressed: HoverCard?
    private var pending: Task<Void, Never>?
    private var generation = 0
    private var observers: [NSObjectProtocol] = []

    init(panel: NSWindow, model: UIModel, side: @escaping @MainActor () -> PanelSide, headless: Bool) {
        self.panel = panel; self.model = model; self.side = side; self.headless = headless
        host = NSHostingView(rootView: HoverCardView(content: HoverCardContent(title: "", session: "", programs: [])))
        host.sizingOptions = [.intrinsicContentSize]
        window.contentView = host
    }

    func start() {
        track()
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated { self.reposition() }
            })
        }
        // A context menu opened (right click on a row): the card would sit beside it, covering the session
        // list. It goes, like when the panel hides, until the pointer moves to another row.
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.panelHidden() }
        })
    }

    /// The panel is hiding (another app came to the front) or a menu opened: the card goes at once, and stays
    /// away until the sidebar asks for a different card.
    func panelHidden() {
        suppressed = model.hoverCard
        hide(animated: false)
    }

    // MARK: Following the model

    /// What the model asks for: the card and its tab's content; nil without a card or when the tab is gone.
    private func wanted() -> Request? {
        guard let card = model.hoverCard, let tab = model.monitor.tabs.first(where: { $0.id == card.tab }) else { return nil }
        return Request(card: card, content: HoverCardContent(tab: tab, terminals: model.monitor.terminals, home: NSHomeDirectory()))
    }

    private func track() {
        let r = withObservationTracking { wanted() } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        if r != latest { apply(r) }
    }

    private func apply(_ r: Request?) {
        latest = r
        if r?.card != suppressed { suppressed = nil }
        guard let r, suppressed == nil, panel.isVisible else {
            if isShown { schedule(after: hideGrace) { $0.hide(animated: true) } } else { cancelPending() }
            return
        }
        if isShown {
            cancelPending()
            display(r)
        } else if pending == nil {
            schedule(after: showDelay) { me in if let r = me.latest { me.display(r) } }
        }
    }

    private func schedule(after delay: Duration, _ action: @escaping @MainActor (HoverCardController) -> Void) {
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            action(self)
        }
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    // MARK: Window

    private func display(_ r: Request) {
        guard panel.isVisible else { return }
        host.rootView = HoverCardView(content: r.content)
        host.layoutSubtreeIfNeeded()
        var size = host.fittingSize
        size.width = HoverCardView.width
        window.setFrame(frame(for: r.card, size: size), display: true)
        shownCard = r.card
        if !isShown {
            isShown = true
            generation += 1
            window.level = panel.level
            if !window.isVisible { window.alphaValue = 0 }
            window.orderFrontRegardless()
            if window.parent == nil { panel.addChildWindow(window, ordered: .above) }
            // Headless dev runs never show anything on the real screen.
            if !headless {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    window.animator().alphaValue = 1
                }
            }
            EventLog.log("hover card shown tab=\(r.card.tab) card=\(EventLog.rect(window.frame))")
        }
        // The shadow follows the drawn shape once SwiftUI has drawn it.
        DispatchQueue.main.async { [weak self] in self?.window.invalidateShadow() }
    }

    private func hide(animated: Bool) {
        cancelPending()
        guard isShown || window.isVisible else { return }
        isShown = false
        generation += 1
        let gen = generation
        let finish: @MainActor (HoverCardController) -> Void = { me in
            guard me.generation == gen else { return } // shown again meanwhile
            // Detach first: a child window would come back when the panel is ordered in again.
            me.panel.removeChildWindow(me.window)
            me.window.orderOut(nil)
            me.window.alphaValue = 0
            me.shownCard = nil
        }
        if animated && !headless {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.1
                window.animator().alphaValue = 0
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(110))
                if let self { finish(self) }
            }
        } else {
            finish(self)
        }
    }

    /// The panel moved or resized: rows are measured from its top, so the card goes with them.
    private func reposition() {
        guard isShown, let card = shownCard else { return }
        let f = frame(for: card, size: window.frame.size)
        if f != window.frame { window.setFrame(f, display: true) }
    }

    private func frame(for card: HoverCard, size: CGSize) -> CGRect {
        let screens = NSScreen.screens.map { ScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame) }
        let visible = PanelGeometry.screen(for: panel.frame, in: screens)?.visibleFrame ?? panel.frame
        return HoverCardGeometry.frame(size: size, row: card.rowFrame, panel: panel.frame, side: side(), visible: visible)
    }
}
