import CoreGraphics

/// The pure state machine behind window following ("method C" in requirements.md). The AppKit shell
/// (`WindowFollower`) feeds it mouse events from a listen-only event tap and one window-server read per
/// display frame; it answers with the Rex frame the panel should be placed for. All rects and points are
/// window-server (CG, top-left origin) coordinates; times are seconds on any monotonic clock.
///
/// - A mouse-down on a Rex window starts a tracker. Nothing moves until a read shows the window moving with
///   its size unchanged: then the user is dragging the window, and from then on every mouse event places the
///   panel at "window start + mouse delta" (`PanelGeometry.predictedRex`), ahead of the window server.
/// - Selecting text, dragging a split or a tab: the window never moves, so the panel never moves.
/// - Resizing (size changed): follow the per-frame reads instead.
/// - Correction: once the mouse has rested 0.25 s and reads are stable, or after mouse-up when the window
///   server has moved the window, snap to the real frame (menu-bar clamping, tiling...).
/// - Finished: 0.3 s after mouse-up with reads quiet for 0.25 s.
/// - Non-drag changes (AX notifications: keyboard moves, zoom, full screen): an `.accessibility` tracker,
///   which follows reads per frame until the window has been still for 0.25 s.
public struct FollowTracker: Sendable, Equatable {
    public enum Trigger: Sendable, Equatable { case mouse, accessibility }

    public static let settleDelay: Double = 0.25
    public static let readQuiet: Double = 0.12
    public static let finishAfterUp: Double = 0.3

    public let trigger: Trigger
    public let windowID: UInt32
    public let mouseStart: CGPoint
    public let startFrame: CGRect
    public let startedAt: Double

    public private(set) var lastMouse: CGPoint
    public private(set) var lastMouseAt: Double
    public private(set) var mouseUpAt: Double?
    /// The window is being dragged and the panel follows the mouse.
    public private(set) var engaged = false
    public private(set) var resized = false
    public private(set) var lastRead: CGRect
    public private(set) var lastReadChangeAt: Double
    public private(set) var changedSinceUp = false
    /// The Rex frame the panel was last placed for.
    public private(set) var placed: CGRect

    public init(mouseDown m: CGPoint, window: UInt32, frame: CGRect, at t: Double, placedFor current: CGRect? = nil) {
        trigger = .mouse; windowID = window; mouseStart = m; startFrame = frame; startedAt = t
        lastMouse = m; lastMouseAt = t; lastRead = frame; lastReadChangeAt = t
        placed = current ?? frame
    }

    /// A change seen through Accessibility (not a mouse drag we track): follow reads until settled.
    public init(accessibilityChangeOf window: UInt32, frame: CGRect, at t: Double, placedFor current: CGRect? = nil) {
        trigger = .accessibility; windowID = window; mouseStart = .zero; startFrame = frame; startedAt = t
        lastMouse = .zero; lastMouseAt = t; mouseUpAt = t; lastRead = frame; lastReadChangeAt = t
        placed = current ?? frame
    }

    /// A drag event. Returns the frame to place the panel for when the window is being dragged.
    public mutating func mouseDragged(to m: CGPoint, at t: Double, screens: [ScreenGeometry], primaryHeight: CGFloat) -> CGRect? {
        guard trigger == .mouse, mouseUpAt == nil else { return nil }
        lastMouse = m
        lastMouseAt = t
        guard engaged, !resized else { return nil }
        return place(predicted(screens: screens, primaryHeight: primaryHeight))
    }

    public mutating func mouseUp(at t: Double) {
        guard trigger == .mouse, mouseUpAt == nil else { return }
        mouseUpAt = t
    }

    public struct Tick: Sendable, Equatable {
        /// Place the panel for this Rex frame.
        public var place: CGRect?
        /// Tracking is over; the shell settles the final placement (side choice, animation).
        public var finished: Bool
    }

    /// One display frame with the window server's current frame of the window (nil if the read failed).
    public mutating func tick(read: CGRect?, at t: Double, screens: [ScreenGeometry], primaryHeight: CGFloat) -> Tick {
        var out: CGRect?
        if let s = read, s != lastRead {
            lastRead = s
            lastReadChangeAt = t
            if mouseUpAt != nil { changedSinceUp = true }
            if s.size != startFrame.size { resized = true; engaged = false }
            if trigger == .mouse, mouseUpAt == nil, !resized, !engaged {
                engaged = true
                out = place(predicted(screens: screens, primaryHeight: primaryHeight))
            }
        }
        if out == nil, let s = read, s != placed {
            if !engaged {
                out = place(s)
            } else {
                // Correct towards the window server only once it has settled, so a stale read never pulls
                // the panel back behind the mouse.
                let mouseIdle = t - (mouseUpAt ?? lastMouseAt)
                let quiet = t - lastReadChangeAt
                if (mouseUpAt != nil && changedSinceUp) || (mouseIdle > Self.settleDelay && quiet > Self.readQuiet) {
                    out = place(s)
                }
            }
        }
        let finished: Bool
        if let up = mouseUpAt {
            let wait = trigger == .mouse ? Self.finishAfterUp : Self.settleDelay
            finished = t - up > wait && t - lastReadChangeAt > Self.settleDelay
        } else {
            finished = false
        }
        return Tick(place: out, finished: finished)
    }

    public func predicted(screens: [ScreenGeometry], primaryHeight: CGFloat) -> CGRect {
        PanelGeometry.predictedRex(start: startFrame, mouseStart: mouseStart, mouse: lastMouse,
                                   screens: screens, primaryHeight: primaryHeight)
    }

    private mutating func place(_ r: CGRect) -> CGRect? {
        // Whole points: mouse events arrive ~550/s, most of them sub-point moves.
        let rounded = CGRect(x: r.minX.rounded(), y: r.minY.rounded(), width: r.width.rounded(), height: r.height.rounded())
        guard rounded != placed else { return nil }
        placed = rounded
        return rounded
    }
}
