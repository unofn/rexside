import AppKit

/// Lets rexside set the mouse pointer while it is in the background, which it always is (the side panel
/// never takes focus from Rex). The window server otherwise ignores pointer changes from an app that isn't
/// frontmost: the divider's resize pointer and the hand on PR numbers never showed (user 2026-12-10: "还是
/// 普通的鼠标样式"). This is the window server's `SetsCursorInBackground` connection property, which isn't
/// public API (decisions 5); without it everything still works, with the plain arrow.
@MainActor
enum BackgroundCursor {
    private typealias ConnectionFn = @convention(c) () -> Int32
    private typealias SetPropertyFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    /// Whether the property was set (false: the symbols are gone, the pointer stays an arrow).
    private(set) static var enabled = false

    static func enable() {
        let any = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let c = dlsym(any, "_CGSDefaultConnection"), let s = dlsym(any, "CGSSetConnectionProperty") else {
            EventLog.log("background cursor: window server symbols not found")
            return
        }
        let conn = unsafeBitCast(c, to: ConnectionFn.self)()
        let err = unsafeBitCast(s, to: SetPropertyFn.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
        enabled = err == 0
        EventLog.log("background cursor: \(enabled ? "on" : "failed (\(err))")")
    }

    /// Logs once per kind of pointer whether setting it took, to check on the real screen.
    static func check(_ cursor: NSCursor, _ name: String) {
        guard !checked.contains(name) else { return }
        checked.insert(name)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let took = NSCursor.currentSystem?.hotSpot == cursor.hotSpot
            EventLog.log("background cursor: \(name) \(took ? "shown" : "not shown") (active=\(NSApp.isActive))")
        }
    }

    private static var checked: Set<String> = []
}
