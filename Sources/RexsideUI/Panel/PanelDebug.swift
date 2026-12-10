import AppKit
import RexsideCore

/// Dev-only commands for the panel's own parts (see `DebugCommands`, `scripts/rexsidectl`):
///
/// - `hover-card`: `{"index": 0}`, `{"tab": "<window id>"}` or `{"title": "Migrate the database"}` picks a tab, `"row": [x, y, w, h]`
///   the row's frame in the panel (top-left origin, default `[8, 100, 284, 44]`); `{"clear": true}` takes it away.
/// - `panel-keyboard`: `{"on": true}` / `{"on": false}`, what the sidebar's inline rename calls.
/// - `panel-visible`: `{"on": false}` hides the panel like another app coming to the front; `{"on": true}` shows it.
/// - `panel-side`: `{"side": "left"}` / `"right"` (the setting).
/// - `panel-layout`: `{"file": "/abs.json"}` writes the panel's and the card's frames and the keyboard state.
/// - `panel-composite`: `{"dir": "/abs", "name": "x"}` renders the panel and the card where they are on screen
///   into one PNG (`<name>-composite.png`) with the requested row outlined, to check placement.
extension PanelController {
    func registerDebugCommands(_ debug: DebugCommands) {
        debug.register("hover-card") { [weak self] a in
            guard let self else { return }
            if (a["clear"] as? Bool) == true { self.ui.hoverCard = nil; return }
            let tabs = self.ui.monitor.tabs
            let tab: TabItem? = if let id = a["tab"] as? String { tabs.first { $0.id == id } }
                else if let t = a["title"] as? String { tabs.first { $0.title == t || $0.agents.contains { $0.displayTitle == t } } }
                else if let i = a["index"] as? Int, tabs.indices.contains(i) { tabs[i] }
                else { nil }
            guard let tab else { NSLog("rexside debug: no such tab \(a)"); return }
            let r = (a["row"] as? [Double]).flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
                ?? CGRect(x: 8, y: 100, width: 284, height: 44)
            self.ui.hoverCard = HoverCard(tab: tab.id, rowFrame: r)
        }
        debug.register("panel-keyboard") { [weak self] a in
            self?.ui.panelKeyboard((a["on"] as? Bool) ?? false)
        }
        // {"on": false} hides the panel the way switching to another app does; {"on": true} shows it again.
        debug.register("panel-visible") { [weak self] a in
            guard let self else { return }
            if (a["on"] as? Bool) == true {
                self.updateVisibility()
            } else {
                self.hoverCards.panelHidden()
                self.panel.orderOut(nil)
            }
        }
        debug.register("panel-side") { [weak self] a in
            guard let self, let side = (a["side"] as? String).flatMap(PanelSide.init(rawValue:)) else { return }
            self.settings.settings.panelSide = side
        }
        debug.register("panel-layout") { [weak self] a in
            guard let self, let file = a["file"] as? String else { return }
            func rect(_ r: CGRect) -> [Double] { [r.minX, r.minY, r.width, r.height].map(Double.init) }
            let card = self.hoverCards.window
            let visible = (self.panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let out: [String: Any] = [
                "panel": rect(self.panel.frame),
                "panelVisible": self.panel.isVisible,
                "visibleFrame": rect(visible),
                "side": self.settings.settings.panelSide.rawValue,
                "card": rect(card.frame),
                "cardShown": self.hoverCards.isShown,
                "cardVisible": card.isVisible,
                "cardIsChild": card.parent === self.panel,
                "cardIgnoresMouse": card.ignoresMouseEvents,
                "cardCanBecomeKey": card.canBecomeKey,
                "cardTab": self.hoverCards.shownCard?.tab ?? NSNull(),
                "row": self.ui.hoverCard.map { rect($0.rowFrame) } ?? NSNull(),
                "keyboardTaken": self.keyboard.taken,
                "panelAcceptsKeyboard": self.panel.acceptsKeyboard,
                "panelCanBecomeKey": self.panel.canBecomeKey,
                "panelIsKey": self.panel.isKeyWindow,
                "appActive": NSApp.isActive,
                "frontmost": EventLog.frontmost,
            ]
            if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: file))
            }
        }
        debug.register("panel-composite") { [weak self] a in
            guard let self else { return }
            let dir = URL(fileURLWithPath: (a["dir"] as? String) ?? NSTemporaryDirectory())
            let name = (a["name"] as? String) ?? "panel"
            RexLook.shared.snapshotting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MainActor.assumeIsolated {
                    self.writeComposite(to: dir.appendingPathComponent("\(name)-composite.png"))
                    RexLook.shared.snapshotting = false
                }
            }
        }
    }

    /// The panel and (when shown) the card drawn at their screen positions over a plain backdrop, the
    /// requested row outlined in the panel.
    private func writeComposite(to url: URL) {
        let card = hoverCards.window
        var windows: [NSWindow] = [panel]
        if hoverCards.isShown { windows.append(card) }
        let margin: CGFloat = 24
        let bounds = windows.map(\.frame).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -margin, dy: -margin)
        let image = NSImage(size: bounds.size)
        image.lockFocus()
        NSColor(red: 0.20, green: 0.22, blue: 0.26, alpha: 1).setFill()
        CGRect(origin: .zero, size: bounds.size).fill()
        for w in windows {
            guard let view = w.contentView else { continue }
            view.layoutSubtreeIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            let at = CGRect(x: w.frame.minX - bounds.minX, y: w.frame.minY - bounds.minY, width: w.frame.width, height: w.frame.height)
            rep.draw(in: at, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        if let row = ui.hoverCard?.rowFrame {
            let r = CGRect(x: panel.frame.minX - bounds.minX + row.minX, y: panel.frame.maxY - bounds.minY - row.maxY,
                           width: row.width, height: row.height)
            NSColor.systemPink.withAlphaComponent(0.8).setStroke()
            let path = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            path.stroke()
        }
        image.unlockFocus()
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let tiff = image.tiffRepresentation, let bmp = NSBitmapImageRep(data: tiff),
              let png = bmp.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
        NSLog("rexside debug: wrote \(url.path)")
    }
}
