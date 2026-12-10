import AppKit
import Testing
@testable import RexsideUI

/// The side panel's hover (`AlwaysHover`): only what is under the pointer is lit, even when AppKit's exit
/// events go missing.
@MainActor
@Suite(.serialized) struct HoverTests {
    typealias Tracking = AlwaysHover.TrackingView

    /// A window far off screen (nothing shows) with two 100×30 rows, one above the other.
    func rows() -> (NSWindow, Tracking, Tracking, NSRect) {
        let frame = NSRect(x: -20000, y: -20000, width: 100, height: 60)
        let w = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        let top = Tracking(frame: NSRect(x: 0, y: 30, width: 100, height: 30))
        let bottom = Tracking(frame: NSRect(x: 0, y: 0, width: 100, height: 30))
        w.contentView?.addSubview(top)
        w.contentView?.addSubview(bottom)
        w.orderFrontRegardless()
        return (w, top, bottom, w.frame)
    }

    func event() -> NSEvent {
        NSEvent.enterExitEvent(with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                               context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
    }

    /// Views don't clip to their bounds, so a row's `visibleRect` is the parent's whole visible part.
    @Test func onlyTheRowUnderThePointerIsLit() {
        let (w, top, bottom, f) = rows()
        defer { w.close(); Tracking.pointer = { NSEvent.mouseLocation }; Tracking.buttonDown = { NSEvent.pressedMouseButtons != 0 } }
        Tracking.buttonDown = { false }
        Tracking.pointer = { NSPoint(x: f.minX + 50, y: f.minY + 45) }
        top.mouseEntered(with: event())
        #expect(top.visibleRect.height > top.bounds.height) // why the check intersects with bounds
        #expect(top.isLit && !bottom.isLit)
    }

    @Test func aMissedExitDoesNotLeaveARowLit() {
        let (w, top, bottom, f) = rows()
        defer { w.close(); Tracking.pointer = { NSEvent.mouseLocation }; Tracking.buttonDown = { NSEvent.pressedMouseButtons != 0 } }
        Tracking.buttonDown = { false }

        Tracking.pointer = { NSPoint(x: f.minX + 50, y: f.minY + 45) }
        top.mouseEntered(with: event())
        #expect(top.isLit && !bottom.isLit)

        // The pointer goes to the bottom row; the top row's exit never comes.
        Tracking.pointer = { NSPoint(x: f.minX + 50, y: f.minY + 15) }
        bottom.mouseEntered(with: event())
        #expect(!top.isLit && bottom.isLit)

        // It leaves the panel with no event at all: the poll puts it right.
        Tracking.pointer = { NSPoint(x: f.maxX + 300, y: f.minY + 15) }
        Tracking.pollTick()
        #expect(!top.isLit && !bottom.isLit)
    }

    @Test func nothingNewLightsUpWhileAButtonIsHeld() {
        let (w, top, bottom, f) = rows()
        defer { w.close(); Tracking.pointer = { NSEvent.mouseLocation }; Tracking.buttonDown = { NSEvent.pressedMouseButtons != 0 } }
        Tracking.buttonDown = { false }
        Tracking.pointer = { NSPoint(x: f.minX + 50, y: f.minY + 45) }
        top.mouseEntered(with: event())
        // Pressed: the row under the pointer stays lit, a row the drag passes over doesn't light up.
        Tracking.buttonDown = { true }
        top.mouseMoved(with: event())
        #expect(top.isLit)
        Tracking.pointer = { NSPoint(x: f.minX + 50, y: f.minY + 15) }
        bottom.mouseMoved(with: event())
        #expect(!top.isLit && !bottom.isLit)
    }

    @Test func aHiddenPanelHasNothingLit() {
        let (w, top, _, f) = rows()
        defer { w.close(); Tracking.pointer = { NSEvent.mouseLocation }; Tracking.buttonDown = { NSEvent.pressedMouseButtons != 0 } }
        Tracking.buttonDown = { false }
        Tracking.pointer = { NSPoint(x: f.minX + 50, y: f.minY + 45) }
        top.mouseEntered(with: event())
        #expect(top.isLit)
        w.orderOut(nil)
        Tracking.pollTick()
        #expect(!top.isLit)
    }
}
