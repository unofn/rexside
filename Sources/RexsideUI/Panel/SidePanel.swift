import AppKit
import SwiftUI

/// The side panel: normally never becomes key, so clicks leave the keyboard with Rex's terminal
/// (verified on the real Rex.app, see requirements.md). The one exception is an inline edit in the sidebar
/// (renaming a tab): then `PanelKeyboard` sets `acceptsKeyboard` and makes it key for the edit's duration,
/// without activating rexside (it is a non-activating panel).
public final class SidePanel: NSPanel {
    /// Set only by `PanelKeyboard`, while the sidebar holds the keyboard.
    var acceptsKeyboard = false
    override public var canBecomeKey: Bool { acceptsKeyboard }
    override public var canBecomeMain: Bool { false }

    public init<Content: View>(width: CGFloat, height: CGFloat, @ViewBuilder content: () -> Content) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        // rexside is never the active app (Rex is), and AppKit shows tooltips (`.help`) only for the
        // active app unless the window allows it.
        allowsToolTipsWhenApplicationIsInactive = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        animationBehavior = .none
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: content())
        host.sizingOptions = []
        contentView = host
    }
}

/// A grip that moves its (borderless) window when dragged, for the floating panel.
struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            // The open hand under the pointer comes from `onHoverAlways` (cursor rects don't work while
            // rexside isn't the active app, which it never is); a closed one while the window moves.
            NSCursor.closedHand.set()
            window?.performDrag(with: event)
            NSCursor.openHand.set()
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.tertiaryLabelColor.setFill()
            let dot: CGFloat = 2.5
            for row in 0..<3 {
                for col in 0..<2 {
                    let x = bounds.midX - 3.5 + CGFloat(col) * 5
                    let y = bounds.midY - 6 + CGFloat(row) * 5
                    NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dot, height: dot)).fill()
                }
            }
        }
    }
}

/// Shows windows without ever disturbing the user's screen in headless dev runs: there they are fully
/// transparent, ignore the mouse, are ordered front without becoming key, and the app is never activated.
@MainActor
enum WindowPresenter {
    static func show(_ window: NSWindow, headless: Bool, activateApp: Bool) {
        if headless {
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
            return
        }
        if activateApp { NSApp.activate() }
        window.makeKeyAndOrderFront(nil)
    }
}
