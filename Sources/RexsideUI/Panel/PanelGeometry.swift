import CoreGraphics
import RexsideCore

/// A screen as the geometry functions see it, in Cocoa coordinates (origin bottom-left of the primary screen).
public struct ScreenGeometry: Sendable, Equatable {
    public var frame: CGRect
    /// The frame minus the menu bar and Dock.
    public var visibleFrame: CGRect
    public init(frame: CGRect, visibleFrame: CGRect) { self.frame = frame; self.visibleFrame = visibleFrame }
}

/// Where the panel sits relative to Rex's window: which edge, and outside it or overlaid on it.
public struct PanelPlacement: Sendable, Equatable {
    public var side: PanelSide
    /// True when there is no room outside the window, so the panel covers the window's edge.
    public var overlay: Bool
    public init(side: PanelSide, overlay: Bool) { self.side = side; self.overlay = overlay }
}

/// Pure placement math for the side panel. Two coordinate systems meet here:
/// - window-server ("CG") rects from `CGWindowListCopyWindowInfo` and mouse locations from event taps:
///   origin at the top-left of the primary screen, y grows downward;
/// - Cocoa rects (`NSWindow.frame`, `NSScreen.frame`): origin at the bottom-left of the primary screen, y up.
public enum PanelGeometry {
    public struct Metrics: Sendable, Equatable {
        public var width: CGFloat = 300
        /// Space between Rex's window and the panel (and the panel's inset from the window's top and bottom).
        public var gap: CGFloat = 6
        /// When overlaid, keep clear of Rex's title/tab bar so it can still be dragged.
        public var overlayTopInset: CGFloat = 40
        public var minHeight: CGFloat = 260
        /// "让 Rex 窗口让位" never shrinks Rex below this width.
        public var minRexWidth: CGFloat = 480
        public init() {}
    }

    // MARK: Coordinates

    /// CG (top-left origin) rect -> Cocoa (bottom-left origin) rect. `primaryHeight` is the primary screen's height.
    public static func cocoa(fromCG r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func cg(fromCocoa r: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    public static func cocoa(fromCGPoint p: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: primaryHeight - p.y)
    }

    // MARK: Screens

    /// The screen showing most of `rect` (Cocoa); the first screen when it's off all screens.
    public static func screen(for rect: CGRect, in screens: [ScreenGeometry]) -> ScreenGeometry? {
        var best: (ScreenGeometry, CGFloat)?
        for s in screens {
            let i = s.frame.intersection(rect)
            let area = i.isNull ? 0 : i.width * i.height
            if best == nil || area > best!.1 { best = (s, area) }
        }
        return best?.0
    }

    /// The screen containing the Cocoa point, if any.
    public static func screen(containing p: CGPoint, in screens: [ScreenGeometry]) -> ScreenGeometry? {
        screens.first { $0.frame.contains(p) }
    }

    // MARK: Side choice

    /// Outside the window on the configured side when it fits on the window's screen, else overlaid on that
    /// side's edge. The side itself never flips.
    public static func placement(rex: CGRect, visible: CGRect, side: PanelSide, metrics m: Metrics) -> PanelPlacement {
        let fits: Bool
        switch side {
        case .right: fits = rex.maxX + m.gap + m.width <= visible.maxX + 0.5
        case .left: fits = rex.minX - m.gap - m.width >= visible.minX - 0.5
        }
        return PanelPlacement(side: side, overlay: !fits)
    }

    // MARK: Frame

    /// The panel's frame (Cocoa) for Rex's window frame (Cocoa). Vertically it spans the window minus the gap,
    /// clamped into the screen's visible area, at least `minHeight` tall; positions are whole points.
    public static func panelFrame(rex: CGRect, placement p: PanelPlacement, visible: CGRect, metrics m: Metrics) -> CGRect {
        let x: CGFloat
        switch (p.side, p.overlay) {
        case (.right, false): x = rex.maxX + m.gap
        case (.right, true): x = rex.maxX - m.width - m.gap
        case (.left, false): x = rex.minX - m.gap - m.width
        case (.left, true): x = rex.minX + m.gap
        }
        var top = rex.maxY - m.gap - (p.overlay ? m.overlayTopInset : 0)
        var bottom = rex.minY + m.gap
        top = min(top, visible.maxY)
        bottom = max(bottom, visible.minY)
        let h = max(top - bottom, m.minHeight)
        var y = top - h
        // A short window near the bottom: shift the panel up so it stays on screen.
        if y < visible.minY { y = visible.minY }
        return CGRect(x: x.rounded(), y: y.rounded(), width: m.width, height: h.rounded())
    }

    /// Placement and frame together, picking the screen from Rex's frame.
    public static func layout(rex: CGRect, side: PanelSide, screens: [ScreenGeometry], metrics m: Metrics,
                              placement fixed: PanelPlacement? = nil) -> (PanelPlacement, CGRect) {
        let visible = screen(for: rex, in: screens)?.visibleFrame ?? rex
        let p = fixed ?? placement(rex: rex, visible: visible, side: side, metrics: m)
        return (p, panelFrame(rex: rex, placement: p, visible: visible, metrics: m))
    }

    // MARK: Floating

    /// Where the floating panel (no Accessibility, nothing remembered yet) first appears: at the configured
    /// side's edge of the screen, near the top, at most 760 tall.
    public static func defaultFloatingFrame(visible v: CGRect, side: PanelSide, metrics m: Metrics) -> CGRect {
        let inset: CGFloat = 20
        let h = min(760, v.height - 2 * inset)
        let x = side == .left ? v.minX + inset : v.maxX - m.width - inset
        return CGRect(x: x, y: v.maxY - h - inset, width: m.width, height: h)
    }

    // MARK: Drag prediction

    /// Where the window server has Rex's window while the user drags its title bar: the window moves 1:1 with
    /// the mouse, but its top never goes above the menu bar of the screen under the mouse.
    /// All CG coordinates; `screens` are Cocoa and converted with `primaryHeight`.
    public static func predictedRex(start r0: CGRect, mouseStart m0: CGPoint, mouse m: CGPoint,
                                    screens: [ScreenGeometry], primaryHeight: CGFloat) -> CGRect {
        var r = r0.offsetBy(dx: m.x - m0.x, dy: m.y - m0.y)
        let c = cocoa(fromCGPoint: m, primaryHeight: primaryHeight)
        if let s = screen(containing: c, in: screens) {
            let top = primaryHeight - s.visibleFrame.maxY
            if r.minY < top { r.origin.y = top }
        }
        return r
    }

    // MARK: Rex yields

    /// "让 Rex 窗口让位": the narrower Rex frame (Cocoa) that leaves room for the panel outside on `side`,
    /// or nil when the panel already fits or Rex would get narrower than `minRexWidth`.
    public static func yieldedRex(rex: CGRect, visible: CGRect, side: PanelSide, metrics m: Metrics) -> CGRect? {
        switch side {
        case .right:
            let needed = rex.maxX + m.gap + m.width - visible.maxX
            guard needed > 0.5, rex.width - needed >= m.minRexWidth else { return nil }
            return CGRect(x: rex.minX, y: rex.minY, width: (rex.width - needed).rounded(.down), height: rex.height)
        case .left:
            let needed = visible.minX - (rex.minX - m.gap - m.width)
            guard needed > 0.5, rex.width - needed >= m.minRexWidth else { return nil }
            let n = needed.rounded(.up)
            return CGRect(x: rex.minX + n, y: rex.minY, width: rex.width - n, height: rex.height)
        }
    }
}
