import AppKit

/// Keyboard on demand (`UIModel.panelKeyboard`): the panel normally never becomes key, so the keyboard stays
/// with Rex's terminal. While the sidebar edits a name inline it asks for the keyboard: the panel (a
/// non-activating panel) becomes key without activating rexside, so Rex stays the active app. When the
/// edit ends the keyboard goes back to where it was: Rex's window (by activating Rex), or the rexside
/// window that had it; if the panel is somehow still key after that, it is ordered out and in again, which
/// hands the keyboard to the active app's window. If the user already went elsewhere (clicked into Rex or
/// another app, so the panel isn't key any more), nothing is activated: that would pull them back.
@MainActor
final class PanelKeyboard {
    /// Where the keyboard was when the panel took it.
    enum Origin: Equatable {
        case rex
        /// One of rexside's own windows (its number).
        case ownWindow(Int)
        case elsewhere
    }

    /// The side effects, real (`live`) or faked in tests and headless runs.
    struct Effects {
        /// Lets the panel become key (`SidePanel.acceptsKeyboard`).
        var setAcceptsKeyboard: @MainActor (Bool) -> Void
        var makePanelKey: @MainActor () -> Void
        /// Makes sure the panel stops being key once the keyboard was handed on (AppKit has no "resign key"
        /// action: `resignKey()` is only a notification hook).
        var dropPanelKey: @MainActor () -> Void
        var panelIsKey: @MainActor () -> Bool
        /// Where the keyboard is now (asked before the panel takes it).
        var currentOrigin: @MainActor () -> Origin
        /// Gives the keyboard back to Rex.app's window.
        var activateRex: @MainActor () -> Void
        var makeOwnWindowKey: @MainActor (Int) -> Void
    }

    private let effects: Effects
    /// The sidebar holds the keyboard (between `set(true)` and `set(false)`).
    private(set) var taken = false
    private(set) var origin: Origin?

    init(effects: Effects) { self.effects = effects }

    func set(_ on: Bool) {
        if on { take() } else { giveBack() }
    }

    private func take() {
        // Asked again while still holding it (another rename): keep where it originally came from.
        if !(taken && effects.panelIsKey()) { origin = effects.currentOrigin() }
        taken = true
        effects.setAcceptsKeyboard(true)
        effects.makePanelKey()
        EventLog.log("panel keyboard taken from=\(origin.map { "\($0)" } ?? "-") key=\(effects.panelIsKey())")
    }

    private func giveBack() {
        guard taken else { return }
        taken = false
        let stillKey = effects.panelIsKey()
        effects.setAcceptsKeyboard(false)
        let from = origin
        origin = nil
        guard stillKey else {
            EventLog.log("panel keyboard released (already elsewhere)")
            return
        }
        switch from {
        case .rex: effects.activateRex()
        case .ownWindow(let n): effects.makeOwnWindowKey(n)
        case .elsewhere, nil: break
        }
        effects.dropPanelKey()
        EventLog.log("panel keyboard given back to=\(from.map { "\($0)" } ?? "-")")
    }

    /// The panel stopped being key on its own (the user clicked elsewhere): it can't become key again until
    /// asked, and nothing is activated when the edit ends.
    func panelResignedKey() {
        guard taken, !effects.panelIsKey() else { return }
        effects.setAcceptsKeyboard(false)
    }
}

extension PanelKeyboard.Effects {
    /// The real panel. `mayActivateRex` is false in headless runs and on isolated Rex servers, where rexside
    /// never activates the real Rex.app; `simulate` (headless) never makes the panel key at all, so an
    /// invisible dev panel can't take the keystrokes of whoever uses the screen: it only records the state.
    static func live(panel: SidePanel, mayActivateRex: Bool, simulate: Bool, activateRex: @escaping @MainActor () -> Void) -> Self {
        if simulate {
            let state = SimulatedKey()
            return Self(setAcceptsKeyboard: { panel.acceptsKeyboard = $0 },
                        makePanelKey: { if panel.acceptsKeyboard { state.key = true } },
                        dropPanelKey: { state.key = false },
                        panelIsKey: { state.key },
                        currentOrigin: { .rex },
                        activateRex: { EventLog.log("panel keyboard: would activate Rex (headless)") },
                        makeOwnWindowKey: { _ in })
        }
        return Self(
            setAcceptsKeyboard: { panel.acceptsKeyboard = $0 },
            makePanelKey: { panel.makeKey() },
            dropPanelKey: {
                // Give whoever was activated a moment to take the keyboard; if nobody did, ordering the panel
                // out hands it to the active app's key window. It comes straight back, no longer key.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    guard panel.isKeyWindow, !panel.acceptsKeyboard else { return }
                    let visible = panel.isVisible
                    panel.orderOut(nil)
                    if visible { panel.orderFrontRegardless() }
                    EventLog.log("panel keyboard: still key after handing it on; re-ordered the panel, key=\(panel.isKeyWindow)")
                }
            },
            panelIsKey: { panel.isKeyWindow },
            currentOrigin: {
                let front = NSWorkspace.shared.frontmostApplication
                if front?.processIdentifier == ProcessInfo.processInfo.processIdentifier,
                   let w = NSApp.keyWindow, w !== panel {
                    return .ownWindow(w.windowNumber)
                }
                return front?.bundleIdentifier == WindowFollower.rexBundleID ? .rex : .elsewhere
            },
            activateRex: { if mayActivateRex { activateRex() } },
            makeOwnWindowKey: { n in NSApp.window(withWindowNumber: n)?.makeKeyAndOrderFront(nil) })
    }

    @MainActor private final class SimulatedKey { var key = false }
}
