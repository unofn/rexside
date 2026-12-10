import CoreGraphics
import Testing
@testable import RexsideUI

@Suite struct FollowTrackerTests {
    let r0 = CGRect(x: 100, y: 100, width: 800, height: 600) // window-server coordinates
    let m0 = CGPoint(x: 300, y: 110)                          // on the title bar
    let screens = [screen]

    func drag(_ t: inout FollowTracker, _ dx: CGFloat, _ dy: CGFloat, at time: Double) -> CGRect? {
        t.mouseDragged(to: CGPoint(x: m0.x + dx, y: m0.y + dy), at: time, screens: screens, primaryHeight: 900)
    }

    func tick(_ t: inout FollowTracker, _ read: CGRect?, at time: Double) -> FollowTracker.Tick {
        t.tick(read: read, at: time, screens: screens, primaryHeight: 900)
    }

    @Test func nothingMovesUntilTheWindowIsSeenMoving() {
        var t = FollowTracker(mouseDown: m0, window: 7, frame: r0, at: 0)
        #expect(drag(&t, 10, 0, at: 0.01) == nil)
        #expect(tick(&t, r0, at: 0.016) == .init(place: nil, finished: false))
        #expect(!t.engaged)
    }

    @Test func engagesOnFirstMoveThenFollowsTheMouseAhead() {
        var t = FollowTracker(mouseDown: m0, window: 7, frame: r0, at: 0)
        _ = drag(&t, 10, 0, at: 0.01)
        // The window server reports the first move: place for where the mouse says it is.
        let first = tick(&t, r0.offsetBy(dx: 4, dy: 0), at: 0.08)
        #expect(t.engaged)
        #expect(first.place == r0.offsetBy(dx: 10, dy: 0))
        // Every mouse event moves the panel now, without waiting for reads.
        #expect(drag(&t, 60, 20, at: 0.09) == r0.offsetBy(dx: 60, dy: 20))
        // A stale read while the mouse moves doesn't pull the panel back.
        #expect(tick(&t, r0.offsetBy(dx: 30, dy: 10), at: 0.1).place == nil)
        // Sub-point mouse moves are coalesced.
        #expect(t.mouseDragged(to: CGPoint(x: m0.x + 60.2, y: m0.y + 20.1), at: 0.11, screens: screens, primaryHeight: 900) == nil)
    }

    @Test func correctsToTheRealFrameOnceTheMouseRests() {
        var t = FollowTracker(mouseDown: m0, window: 7, frame: r0, at: 0)
        _ = drag(&t, 10, 0, at: 0.01)
        _ = tick(&t, r0.offsetBy(dx: 5, dy: 0), at: 0.08)
        _ = drag(&t, 50, -95, at: 0.1) // predicted top (y 5) gets clamped under the menu bar (y 25)
        let real = CGRect(x: 150, y: 25, width: 800, height: 600)
        #expect(tick(&t, real, at: 0.15).place == nil)       // mouse idle only 0.05 s
        #expect(tick(&t, real, at: 0.30).place == nil)       // idle 0.2 s
        #expect(tick(&t, real, at: 0.40).place == nil)       // the prediction already matches (clamped)
        // A different real frame (window manager snapped it) after rest is adopted.
        let snapped = CGRect(x: 160, y: 25, width: 800, height: 600)
        #expect(tick(&t, snapped, at: 0.45).place == nil)    // just changed: reads not quiet yet
        #expect(tick(&t, snapped, at: 0.60).place == snapped)
    }

    @Test func selectingTextNeverMovesThePanel() {
        var t = FollowTracker(mouseDown: m0, window: 7, frame: r0, at: 0)
        for i in 1...20 {
            #expect(drag(&t, CGFloat(i * 5), CGFloat(i * 3), at: Double(i) * 0.01) == nil)
            #expect(tick(&t, r0, at: Double(i) * 0.01 + 0.005).place == nil)
        }
        t.mouseUp(at: 0.3)
        #expect(tick(&t, r0, at: 0.4).finished == false)
        #expect(tick(&t, r0, at: 0.65).finished == true)
        #expect(!t.engaged)
    }

    @Test func resizingFollowsReadsPerFrame() {
        var t = FollowTracker(mouseDown: CGPoint(x: 900, y: 400), window: 7, frame: r0, at: 0)
        let bigger = CGRect(x: 100, y: 100, width: 840, height: 600)
        #expect(tick(&t, bigger, at: 0.05).place == bigger)
        #expect(t.resized && !t.engaged)
        #expect(t.mouseDragged(to: CGPoint(x: 990, y: 400), at: 0.06, screens: screens, primaryHeight: 900) == nil)
        let biggest = CGRect(x: 100, y: 100, width: 890, height: 600)
        #expect(tick(&t, biggest, at: 0.07).place == biggest)
    }

    @Test func clickingAnotherRexWindowMovesThePanelThere() {
        let other = CGRect(x: 0, y: 0, width: 500, height: 400)
        var t = FollowTracker(mouseDown: m0, window: 9, frame: r0, at: 0, placedFor: other)
        #expect(tick(&t, r0, at: 0.016).place == r0)
    }

    @Test func finishesAfterMouseUpAndQuietReads() {
        var t = FollowTracker(mouseDown: m0, window: 7, frame: r0, at: 0)
        _ = drag(&t, 10, 0, at: 0.01)
        _ = tick(&t, r0.offsetBy(dx: 10, dy: 0), at: 0.08)
        t.mouseUp(at: 0.1)
        // After mouse-up the window server's final frame is adopted right away.
        let final = r0.offsetBy(dx: 12, dy: 0)
        #expect(tick(&t, final, at: 0.12) == .init(place: final, finished: false))
        #expect(tick(&t, final, at: 0.3).finished == false)
        #expect(tick(&t, final, at: 0.41).finished == true)
    }

    @Test func accessibilityChangesFollowUntilSettled() {
        var t = FollowTracker(accessibilityChangeOf: 7, frame: r0, at: 0)
        let zooming = CGRect(x: 50, y: 50, width: 1000, height: 700)
        #expect(tick(&t, zooming, at: 0.016).place == zooming)
        let zoomed = CGRect(x: 0, y: 25, width: 1440, height: 805)
        #expect(tick(&t, zoomed, at: 0.032).place == zoomed)
        #expect(tick(&t, zoomed, at: 0.2).finished == false)
        #expect(tick(&t, zoomed, at: 0.3).finished == true)
        // Mouse events don't affect it.
        #expect(t.mouseDragged(to: .zero, at: 0.31, screens: screens, primaryHeight: 900) == nil)
    }

    @Test func failedReadsChangeNothing() {
        var t = FollowTracker(mouseDown: m0, window: 7, frame: r0, at: 0)
        #expect(tick(&t, nil, at: 0.016) == .init(place: nil, finished: false))
    }
}
