import AppKit
import SwiftUI
import Testing
@testable import RexsideUI

/// A stand-in for the panel, the frontmost app and Rex.app. Never touches real windows: making a window key
/// in the test process could take the keystrokes of whoever is using the screen.
@MainActor
final class FakeKeyboardWorld {
    var accepts = false
    var panelKey = false
    var origin: PanelKeyboard.Origin = .rex
    var calls: [String] = []

    var effects: PanelKeyboard.Effects {
        .init(setAcceptsKeyboard: { self.accepts = $0; self.calls.append("accepts \($0)") },
              makePanelKey: { if self.accepts { self.panelKey = true }; self.calls.append("makeKey") },
              dropPanelKey: { self.panelKey = false; self.calls.append("dropKey") },
              panelIsKey: { self.panelKey },
              currentOrigin: { self.origin },
              activateRex: { self.calls.append("activateRex") },
              makeOwnWindowKey: { self.calls.append("ownWindow \($0)") })
    }
}

@MainActor
@Suite struct PanelKeyboardTests {
    @Test func takesTheKeyboardFromRexAndGivesItBack() {
        let w = FakeKeyboardWorld()
        let k = PanelKeyboard(effects: w.effects)
        k.set(true)
        #expect(w.accepts && w.panelKey && k.taken)
        #expect(k.origin == .rex)
        k.set(false)
        #expect(!w.accepts && !w.panelKey && !k.taken)
        // Rex is activated first (it takes the keyboard), then the panel makes sure it isn't key any more.
        #expect(w.calls == ["accepts true", "makeKey", "accepts false", "activateRex", "dropKey"])
    }

    @Test func givesItBackToRexsidesOwnWindow() {
        let w = FakeKeyboardWorld()
        w.origin = .ownWindow(42)
        let k = PanelKeyboard(effects: w.effects)
        k.set(true)
        k.set(false)
        #expect(w.calls.suffix(2) == ["ownWindow 42", "dropKey"])
        #expect(!w.calls.contains("activateRex"))
    }

    @Test func nothingIsActivatedWhenTheUserAlreadyLeft() {
        let w = FakeKeyboardWorld()
        let k = PanelKeyboard(effects: w.effects)
        k.set(true)
        // The user clicked into another app: the panel lost key on its own.
        w.panelKey = false
        k.panelResignedKey()
        #expect(!w.accepts) // can't become key again by accident
        k.set(false)
        #expect(!w.calls.contains("activateRex"))
        #expect(!w.calls.contains("dropKey"))
        #expect(!k.taken)
    }

    @Test func givingBackWithoutTakingDoesNothing() {
        let w = FakeKeyboardWorld()
        PanelKeyboard(effects: w.effects).set(false)
        #expect(w.calls.isEmpty)
    }

    @Test func askingAgainKeepsWhereItCameFrom() {
        let w = FakeKeyboardWorld()
        let k = PanelKeyboard(effects: w.effects)
        k.set(true)
        // Now the panel is key, so "where the keyboard is" would be rexside itself.
        w.origin = .ownWindow(7)
        k.set(true)
        #expect(k.origin == .rex)
        k.set(false)
        #expect(w.calls.suffix(2) == ["activateRex", "dropKey"])
    }

    @Test func elsewhereGetsNothingActivated() {
        let w = FakeKeyboardWorld()
        w.origin = .elsewhere
        let k = PanelKeyboard(effects: w.effects)
        k.set(true)
        k.set(false)
        #expect(w.calls.suffix(2) == ["accepts false", "dropKey"])
    }

    @Test func sidePanelBecomesKeyOnlyWhenAllowed() {
        // Never ordered in or made key: only the flag is checked.
        let panel = SidePanel(width: 100, height: 100) { EmptyView() }
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        panel.acceptsKeyboard = true
        #expect(panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
    }

    @Test func hoverCardWindowNeverTakesFocusOrClicks() {
        let card = HoverCardWindow()
        #expect(!card.canBecomeKey && !card.canBecomeMain)
        #expect(card.ignoresMouseEvents)
        #expect(card.styleMask.contains(.nonactivatingPanel))
        #expect(card.collectionBehavior.contains(.canJoinAllSpaces))
    }
}
