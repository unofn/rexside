import CoreGraphics
import Testing
import RexsideCore
@testable import RexsideUI

/// One 1440×900 screen: menu bar 25 pt, Dock 70 pt at the bottom (Cocoa coordinates).
let screen = ScreenGeometry(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                            visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805))
/// A second screen to the right, same size, no Dock.
let screen2 = ScreenGeometry(frame: CGRect(x: 1440, y: 0, width: 1440, height: 900),
                             visibleFrame: CGRect(x: 1440, y: 0, width: 1440, height: 875))

@Suite struct PanelGeometryTests {
    let m = PanelGeometry.Metrics() // width 300, gap 6, overlay inset 40, min height 260

    @Test func convertsBetweenWindowServerAndCocoaCoordinates() {
        let cg = CGRect(x: 100, y: 50, width: 800, height: 600)
        let cocoa = PanelGeometry.cocoa(fromCG: cg, primaryHeight: 900)
        #expect(cocoa == CGRect(x: 100, y: 250, width: 800, height: 600))
        #expect(PanelGeometry.cg(fromCocoa: cocoa, primaryHeight: 900) == cg)
        #expect(PanelGeometry.cocoa(fromCGPoint: CGPoint(x: 10, y: 0), primaryHeight: 900) == CGPoint(x: 10, y: 900))
    }

    @Test func outsideOnTheRightWhenThereIsRoom() {
        let rex = CGRect(x: 100, y: 200, width: 900, height: 600)
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
        #expect(p == PanelPlacement(side: .right, overlay: false))
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        #expect(f == CGRect(x: 1006, y: 206, width: 300, height: 588))
    }

    @Test func overlaysTheRightEdgeWhenTheWindowFillsTheScreen() {
        let rex = screen.visibleFrame
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
        #expect(p == PanelPlacement(side: .right, overlay: true))
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        // Inside the window's right edge, clear of the title bar.
        #expect(f.maxX == rex.maxX - 6)
        #expect(f.maxY == rex.maxY - 6 - 40)
        #expect(f.minY == rex.minY + 6)
    }

    @Test func exactFitStaysOutside() {
        let rex = CGRect(x: 0, y: 100, width: 1440 - 306, height: 500)
        #expect(!PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m).overlay)
        let wider = CGRect(x: 0, y: 100, width: 1440 - 305, height: 500)
        #expect(PanelGeometry.placement(rex: wider, visible: screen.visibleFrame, side: .right, metrics: m).overlay)
    }

    @Test func leftSide() {
        let rex = CGRect(x: 400, y: 200, width: 900, height: 600)
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .left, metrics: m)
        #expect(p == PanelPlacement(side: .left, overlay: false))
        #expect(PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m).minX == 94)
        let near = CGRect(x: 100, y: 200, width: 900, height: 600)
        let q = PanelGeometry.placement(rex: near, visible: screen.visibleFrame, side: .left, metrics: m)
        #expect(q == PanelPlacement(side: .left, overlay: true))
        #expect(PanelGeometry.panelFrame(rex: near, placement: q, visible: screen.visibleFrame, metrics: m).minX == 106)
    }

    // MARK: Left (the default since decisions 9)

    @Test func leftIsTheDefaultSide() {
        #expect(AppSettings().panelSide == .left)
    }

    @Test func leftExactFitStaysOutside() {
        let rex = CGRect(x: 306, y: 100, width: 900, height: 500)
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .left, metrics: m)
        #expect(p == PanelPlacement(side: .left, overlay: false))
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        #expect(f.minX == 0 && f.maxX == rex.minX - 6)
        let closer = CGRect(x: 305, y: 100, width: 900, height: 500)
        #expect(PanelGeometry.placement(rex: closer, visible: screen.visibleFrame, side: .left, metrics: m).overlay)
    }

    @Test func leftOverlayKeepsClearOfTheTitleBar() {
        let rex = screen.visibleFrame
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .left, metrics: m)
        #expect(p == PanelPlacement(side: .left, overlay: true))
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        // Inside the window's left edge, below Rex's traffic lights and tab bar.
        #expect(f.minX == rex.minX + 6)
        #expect(f.maxY == rex.maxY - 6 - 40)
        #expect(f.minY == rex.minY + 6)
    }

    @Test func leftNeverFlipsToTheRight() {
        // Plenty of room on the right, none on the left: still the left side, overlaid.
        let rex = CGRect(x: 0, y: 200, width: 800, height: 600)
        #expect(PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .left, metrics: m)
                == PanelPlacement(side: .left, overlay: true))
    }

    @Test func leftOnASecondScreenUsesThatScreensEdge() {
        // Outside: room between screen 2's left edge (x 1440) and the window.
        let far = CGRect(x: 1840, y: 100, width: 800, height: 600)
        let (p, f) = PanelGeometry.layout(rex: far, side: .left, screens: [screen, screen2], metrics: m)
        #expect(p == PanelPlacement(side: .left, overlay: false))
        #expect(f.minX == 1534)
        // No room on screen 2 (the panel would spill onto screen 1): overlaid instead.
        let near = CGRect(x: 1600, y: 100, width: 800, height: 600)
        let (q, g) = PanelGeometry.layout(rex: near, side: .left, screens: [screen, screen2], metrics: m)
        #expect(q == PanelPlacement(side: .left, overlay: true))
        #expect(g.minX == 1606)
    }

    @Test func leftYieldOnASecondScreenAndRefusals() {
        let full = screen2.visibleFrame
        #expect(PanelGeometry.yieldedRex(rex: full, visible: full, side: .left, metrics: m)
                == CGRect(x: 1440 + 306, y: 0, width: 1440 - 306, height: 875))
        // Already fits: nothing to do.
        #expect(PanelGeometry.yieldedRex(rex: CGRect(x: 1800, y: 0, width: 800, height: 600), visible: full,
                                         side: .left, metrics: m) == nil)
        // Would leave Rex narrower than 480.
        #expect(PanelGeometry.yieldedRex(rex: CGRect(x: 1540, y: 0, width: 540, height: 600), visible: full,
                                         side: .left, metrics: m) == nil)
    }

    @Test func defaultFloatingFrameSitsAtTheConfiguredEdge() {
        let v = screen.visibleFrame // x 0...1440, y 70...875
        let left = PanelGeometry.defaultFloatingFrame(visible: v, side: .left, metrics: m)
        #expect(left == CGRect(x: 20, y: 875 - 760 - 20, width: 300, height: 760))
        let right = PanelGeometry.defaultFloatingFrame(visible: v, side: .right, metrics: m)
        #expect(right == CGRect(x: 1440 - 300 - 20, y: 875 - 760 - 20, width: 300, height: 760))
        // A short screen: as tall as fits.
        let short = CGRect(x: 1440, y: 0, width: 1280, height: 600)
        #expect(PanelGeometry.defaultFloatingFrame(visible: short, side: .left, metrics: m)
                == CGRect(x: 1460, y: 20, width: 300, height: 560))
    }

    @Test func neverFlipsToTheOtherSide() {
        // No room on the right but plenty on the left: still the right side, overlaid.
        let rex = CGRect(x: 600, y: 200, width: 840, height: 600)
        #expect(PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
                == PanelPlacement(side: .right, overlay: true))
    }

    @Test func clampsIntoTheVisibleAreaVertically() {
        // Window taller than the visible area (under the menu bar and the Dock).
        let rex = CGRect(x: 100, y: 0, width: 800, height: 900)
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        #expect(f.maxY == screen.visibleFrame.maxY)
        #expect(f.minY == screen.visibleFrame.minY)
    }

    @Test func shortWindowsGetTheMinimumHeight() {
        let rex = CGRect(x: 100, y: 500, width: 600, height: 150)
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        #expect(f.height == 260)
        #expect(f.maxY == rex.maxY - 6) // top-aligned, extends downward
        // Near the bottom it shifts up to stay on screen.
        let low = CGRect(x: 100, y: 80, width: 600, height: 150)
        let g = PanelGeometry.panelFrame(rex: low, placement: p, visible: screen.visibleFrame, metrics: m)
        #expect(g.minY == screen.visibleFrame.minY)
    }

    @Test func framesAreWholePoints() {
        let rex = CGRect(x: 100.4, y: 200.6, width: 900.3, height: 600.2)
        let p = PanelGeometry.placement(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
        let f = PanelGeometry.panelFrame(rex: rex, placement: p, visible: screen.visibleFrame, metrics: m)
        #expect(f.minX == f.minX.rounded() && f.minY == f.minY.rounded() && f.height == f.height.rounded())
    }

    @Test func picksTheScreenShowingMostOfTheWindow() {
        let rex = CGRect(x: 1300, y: 100, width: 800, height: 600) // mostly on screen 2
        #expect(PanelGeometry.screen(for: rex, in: [screen, screen2]) == screen2)
        let (p, f) = PanelGeometry.layout(rex: rex, side: .right, screens: [screen, screen2], metrics: m)
        #expect(p == PanelPlacement(side: .right, overlay: false))
        #expect(f.minX == 2106)
    }

    @Test func layoutKeepsAFixedPlacement() {
        let rex = screen.visibleFrame // would overlay
        let fixed = PanelPlacement(side: .right, overlay: false)
        let (p, f) = PanelGeometry.layout(rex: rex, side: .right, screens: [screen], metrics: m, placement: fixed)
        #expect(p == fixed)
        #expect(f.minX == rex.maxX + 6)
    }

    // MARK: Drag prediction

    @Test func predictionMovesOneToOneWithTheMouse() {
        let r0 = CGRect(x: 100, y: 100, width: 800, height: 600) // CG
        let r = PanelGeometry.predictedRex(start: r0, mouseStart: CGPoint(x: 300, y: 110), mouse: CGPoint(x: 350, y: 180),
                                           screens: [screen], primaryHeight: 900)
        #expect(r == CGRect(x: 150, y: 170, width: 800, height: 600))
    }

    @Test func predictionKeepsTheTitleBarBelowTheMenuBar() {
        let r0 = CGRect(x: 100, y: 40, width: 800, height: 600)
        let r = PanelGeometry.predictedRex(start: r0, mouseStart: CGPoint(x: 300, y: 50), mouse: CGPoint(x: 320, y: 5),
                                           screens: [screen], primaryHeight: 900)
        #expect(r.minY == 25) // menu bar bottom in CG = 900 - 875
        #expect(r.minX == 120)
    }

    @Test func predictionUsesTheScreenUnderTheMouse() {
        let tall = ScreenGeometry(frame: CGRect(x: 1440, y: -200, width: 1440, height: 1100),
                                  visibleFrame: CGRect(x: 1440, y: -200, width: 1440, height: 1075))
        // On the second screen the menu bar bottom is at CG y = 900 - 875 = 25 (top of that screen is higher).
        let r0 = CGRect(x: 1600, y: 300, width: 800, height: 600)
        let r = PanelGeometry.predictedRex(start: r0, mouseStart: CGPoint(x: 1700, y: 310), mouse: CGPoint(x: 1700, y: 10),
                                           screens: [screen, tall], primaryHeight: 900)
        #expect(r.minY == 25)
    }

    // MARK: Rex yields

    @Test func yieldingShrinksRexJustEnough() {
        let rex = screen.visibleFrame
        let y = PanelGeometry.yieldedRex(rex: rex, visible: screen.visibleFrame, side: .right, metrics: m)
        #expect(y == CGRect(x: 0, y: 70, width: 1440 - 306, height: 805))
        let l = PanelGeometry.yieldedRex(rex: rex, visible: screen.visibleFrame, side: .left, metrics: m)
        #expect(l == CGRect(x: 306, y: 70, width: 1440 - 306, height: 805))
    }

    @Test func noYieldWhenItFitsOrRexWouldGetTooNarrow() {
        #expect(PanelGeometry.yieldedRex(rex: CGRect(x: 0, y: 70, width: 800, height: 600), visible: screen.visibleFrame,
                                         side: .right, metrics: m) == nil)
        #expect(PanelGeometry.yieldedRex(rex: CGRect(x: 900, y: 70, width: 540, height: 600), visible: screen.visibleFrame,
                                         side: .right, metrics: m) == nil)
    }
}
