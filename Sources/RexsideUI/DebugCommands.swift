import AppKit
import Foundation

/// Dev-only commands, enabled with `REXSIDE_DEBUG=1`. Scripts post a distributed notification named
/// `dev.usefn.rexside.debug` whose `object` is a JSON string such as `{"cmd":"snapshot","dir":"/abs"}`.
/// `scripts/rexsidectl` sends them. Lets automation take screenshots without Screen Recording permission.
@MainActor
public final class DebugCommands {
    public static let name = Notification.Name("dev.usefn.rexside.debug")
    private var handlers: [String: @MainActor ([String: Any]) -> Void] = [:]
    private let instance: String

    public init(instance: String) { self.instance = instance }

    public func register(_ cmd: String, _ handler: @escaping @MainActor ([String: Any]) -> Void) {
        handlers[cmd] = handler
    }

    public func start() {
        DistributedNotificationCenter.default().addObserver(forName: Self.name, object: nil, queue: .main) { note in
            guard let text = note.object as? String else { return }
            MainActor.assumeIsolated { self.dispatch(text) }
        }
        register("snapshot") { args in
            let dir = (args["dir"] as? String) ?? NSTemporaryDirectory()
            let prefix = (args["name"] as? String) ?? "rexside"
            let hidden = (args["hidden"] as? Bool) ?? true
            // Glass can't be drawn into a bitmap: swap in its flat stand-in, let SwiftUI redraw, then capture.
            RexLook.shared.snapshotting = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                Self.snapshotWindows(to: URL(fileURLWithPath: dir), prefix: prefix, includeHiddenPanel: hidden)
                RexLook.shared.snapshotting = false
            }
        }
    }

    private func dispatch(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let cmd = obj["cmd"] as? String else { return }
        guard (obj["to"] as? String) == instance else { return }
        guard let h = handlers[cmd] else {
            NSLog("rexside debug: unknown command \(text)")
            return
        }
        h(obj)
    }

    /// Renders every visible window's content view in-process to `<dir>/<prefix>-<title>.png`.
    /// PNGs of the visible windows; with `includeHiddenPanel`, also the side panel while it is hidden
    /// (it hides whenever Rex.app isn't in front, e.g. while a script runs from another app).
    public static func snapshotWindows(to dir: URL, prefix: String, includeHiddenPanel: Bool = false) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var n = 0
        for w in NSApp.windows where w.isVisible || (includeHiddenPanel && w.identifier?.rawValue == "sidebar") {
            guard let view = w.contentView, let image = render(view) else { continue }
            let tag = w.identifier?.rawValue ?? (w.title.isEmpty ? "window\(n)" : w.title)
            let url = dir.appendingPathComponent("\(prefix)-\(tag).png")
            try? image.write(to: url)
            NSLog("rexside debug: wrote \(url.path)")
            n += 1
        }
    }

    public static func render(_ view: NSView) -> Data? {
        view.layoutSubtreeIfNeeded()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0, let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        // Composite on an opaque background so transparent panels read well in a PNG.
        let out = NSImage(size: bounds.size)
        out.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        NSRect(origin: .zero, size: bounds.size).fill()
        rep.draw(in: NSRect(origin: .zero, size: bounds.size))
        out.unlockFocus()
        guard let tiff = out.tiffRepresentation, let bmp = NSBitmapImageRep(data: tiff) else { return nil }
        return bmp.representation(using: .png, properties: [:])
    }
}
