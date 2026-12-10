import AppKit
import ApplicationServices
import QuartzCore
import RexsideCore

/// Keeps the side panel next to Rex's frontmost main window ("method C" in requirements.md; dialogs and the
/// settings window are never followed, see `RexWindowFilter`). Needs Accessibility
/// permission (event tap and AX observer); the caller only creates it once `AXIsProcessTrusted()` is true.
///
/// - A listen-only event tap sees left mouse down/drag/up anywhere. A mouse-down on a Rex window starts a
///   `FollowTracker` and a per-frame `CADisplayLink` that reads that one window from the window server.
/// - The tracker decides when the window is being dragged and where to put the panel; this class only does
///   the I/O: reads, `setFrameOrigin` for moves, an animated `setFrame` when the side changes at the end.
/// - Changes not caused by a tracked mouse drag (keyboard moves, zoom, full screen, window switches) arrive
///   as AX notifications and start a per-frame follow until the window settles.
@MainActor
final class WindowFollower {
    nonisolated static let rexBundleID = "com.superlogical.rex"

    private let panel: NSWindow
    private let side: @MainActor () -> PanelSide
    private let yields: @MainActor () -> Bool
    var metrics: PanelGeometry.Metrics

    private var rexPID: pid_t = 0
    private var axApp: AXUIElement?
    private var axObserver: AXObserver?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var link: CADisplayLink?
    private var linkProxy: DisplayLinkProxy?
    private var activity: NSObjectProtocol?
    private var workspaceObservers: [NSObjectProtocol] = []

    private var tracker: FollowTracker?
    /// Decided when tracking starts; kept until it ends (the side never switches mid-drag).
    private var trackerPlacement: PanelPlacement?
    /// The Rex frame (CG) the panel is placed for.
    private var placedFor: CGRect?
    private var lastYield: (window: CGWindowID, frame: CGRect)?
    /// Rex's windows that AX confirmed as main session windows (`RexWindowFilter`).
    private var mainWindows: Set<CGWindowID> = []

    init(panel: NSWindow, metrics: PanelGeometry.Metrics, side: @escaping @MainActor () -> PanelSide,
         yields: @escaping @MainActor () -> Bool) {
        self.panel = panel; self.metrics = metrics; self.side = side; self.yields = yields
    }

    // MARK: Lifecycle

    /// False when the event tap can't be created (no permission).
    @discardableResult
    func start() -> Bool {
        guard installTap() else { return false }
        attachRex()
        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { n in
            let isRex = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == Self.rexBundleID
            MainActor.assumeIsolated { if isRex { self.attachRex() } }
        })
        workspaceObservers.append(nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { n in
            let isRex = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == Self.rexBundleID
            MainActor.assumeIsolated { if isRex { self.detachRex() } }
        })
        return true
    }

    func stop() {
        finishTracking(settle: false)
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil; tapSource = nil
        detachRex()
        for o in workspaceObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        workspaceObservers = []
    }

    /// Places the panel next to Rex's front window now (activation, space or screen change, settings change).
    func reposition() {
        guard tracker == nil else { return }
        if rexPID == 0 { attachRex() }
        guard let (wid, r) = frontRexWindow() else { return }
        let p = layout(r).0
        if !maybeYield(wid, r, placement: p) { place(r, placement: p, animate: false) }
    }

    // MARK: Rex app and AX

    private func attachRex() {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: Self.rexBundleID).first else { return }
        if app.processIdentifier == rexPID, axObserver != nil { return }
        detachRex()
        rexPID = app.processIdentifier
        let ax = AXUIElementCreateApplication(rexPID)
        // AX calls are synchronous IPC on the main thread (some on mouse-down): never wait long. Set on the
        // system-wide element, so it covers the window elements too (rexside uses AX only here).
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
        axApp = ax
        var obs: AXObserver?
        let cb: AXObserverCallback = { _, _, note, refcon in
            guard let refcon else { return }
            let name = note as String
            let me = Unmanaged<WindowFollower>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.axChanged(name) }
        }
        guard AXObserverCreate(rexPID, cb, &obs) == .success, let obs else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        for n in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXFocusedWindowChangedNotification,
                  kAXMainWindowChangedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
                  kAXWindowCreatedNotification] {
            AXObserverAddNotification(obs, ax, n as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        axObserver = obs
    }

    private func detachRex() {
        if let obs = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        axObserver = nil
        axApp = nil
        rexPID = 0
        mainWindows = []
    }

    private func axChanged(_ name: String) {
        guard tracker == nil, panel.isVisible else { return }
        guard let (wid, r) = frontRexWindow() else { return }
        // Follow per frame until the window has been still for a moment.
        let p = layout(r).0
        tracker = FollowTracker(accessibilityChangeOf: wid, frame: r, at: CACurrentMediaTime(), placedFor: placedFor)
        trackerPlacement = p
        place(r, placement: p, animate: false)
        startTicking()
    }

    // MARK: Event tap

    private func installTap() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
        let cb: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let loc = event.location
            let me = Unmanaged<WindowFollower>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { me.onTap(type, loc) }
            return Unmanaged.passUnretained(event)
        }
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask), callback: cb,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let src = CFMachPortCreateRunLoopSource(nil, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t
        tapSource = src
        return true
    }

    private func onTap(_ type: CGEventType, _ m: CGPoint) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .leftMouseDown: mouseDown(m)
        case .leftMouseDragged: mouseDragged(m)
        case .leftMouseUp: tracker?.mouseUp(at: CACurrentMediaTime())
        default: break
        }
    }

    private func mouseDown(_ m: CGPoint) {
        if tracker != nil { finishTracking(settle: true) }
        guard panel.isVisible else { return }
        let ph = primaryHeight
        if PanelGeometry.cg(fromCocoa: panel.frame, primaryHeight: ph).contains(m) { return }
        if rexPID == 0 { attachRex() }
        guard let (wid, r) = rexWindow(under: m) else { return }
        tracker = FollowTracker(mouseDown: m, window: wid, frame: r, at: CACurrentMediaTime(), placedFor: placedFor)
        trackerPlacement = layout(r).0
        startTicking()
    }

    private func mouseDragged(_ m: CGPoint) {
        guard var t = tracker else { return }
        let r = t.mouseDragged(to: m, at: CACurrentMediaTime(), screens: screens, primaryHeight: primaryHeight)
        tracker = t
        if let r { place(r, placement: trackerPlacement, animate: false) }
    }

    // MARK: Per-frame reads

    private func startTicking() {
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "follow Rex window")
        }
        guard link == nil else { return }
        let proxy = DisplayLinkProxy { [weak self] in self?.tick() }
        let l = panel.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        linkProxy = proxy
    }

    private func stopTicking() {
        link?.invalidate()
        link = nil
        linkProxy = nil
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
    }

    private func tick() {
        guard var t = tracker else { stopTicking(); return }
        let now = CACurrentMediaTime()
        let out = t.tick(read: Self.windowRect(t.windowID), at: now, screens: screens, primaryHeight: primaryHeight)
        tracker = t
        if let r = out.place { place(r, placement: trackerPlacement, animate: false) }
        // A lost mouse-up (tap disabled) must not keep the display link running forever.
        let stale = now - max(t.lastMouseAt, t.lastReadChangeAt) > 5
        if out.finished || stale { finishTracking(settle: true) }
    }

    private func finishTracking(settle: Bool) {
        stopTicking()
        guard let t = tracker else { return }
        tracker = nil
        let old = trackerPlacement
        trackerPlacement = nil
        guard settle, let r = Self.windowRect(t.windowID) else { return }
        let p = layout(r).0
        if maybeYield(t.windowID, r, placement: p) { return }
        place(r, placement: p, animate: old != nil && old != p)
        if r != t.startFrame {
            EventLog.log("follow settled rex=\(EventLog.rect(r)) (cg) panel=\(EventLog.rect(layout(r, placement: p).1)) (cocoa) placement=\(p)")
        }
    }

    // MARK: Placement

    private var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private var screens: [ScreenGeometry] {
        NSScreen.screens.map { ScreenGeometry(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    private func layout(_ rexCG: CGRect, placement: PanelPlacement? = nil) -> (PanelPlacement, CGRect) {
        let cocoa = PanelGeometry.cocoa(fromCG: rexCG, primaryHeight: primaryHeight)
        return PanelGeometry.layout(rex: cocoa, side: side(), screens: screens, metrics: metrics, placement: placement)
    }

    private func place(_ rexCG: CGRect, placement: PanelPlacement?, animate: Bool) {
        let (_, frame) = layout(rexCG, placement: placement)
        placedFor = rexCG
        guard frame != panel.frame else { return }
        if animate {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().setFrame(frame, display: true)
            }
        } else if frame.size == panel.frame.size {
            panel.setFrameOrigin(frame.origin)
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    /// "让 Rex 窗口让位": when on and there's no room outside, narrow Rex's window through AX. The resize comes
    /// back as an AX notification, which places the panel. True if a resize was requested.
    private func maybeYield(_ wid: CGWindowID, _ r: CGRect, placement p: PanelPlacement) -> Bool {
        guard yields(), p.overlay, let ax = axApp else { return false }
        if let last = lastYield, last.window == wid, last.frame == r { return false } // Rex refused last time
        let ph = primaryHeight
        let cocoa = PanelGeometry.cocoa(fromCG: r, primaryHeight: ph)
        guard let screen = PanelGeometry.screen(for: cocoa, in: screens),
              let target = PanelGeometry.yieldedRex(rex: cocoa, visible: screen.visibleFrame, side: p.side, metrics: metrics),
              let win = Self.axWindow(of: ax, matching: r) else { return false }
        var fs: CFTypeRef?
        if AXUIElementCopyAttributeValue(win, "AXFullScreen" as CFString, &fs) == .success, (fs as? Bool) == true { return false }
        lastYield = (wid, r)
        let cg = PanelGeometry.cg(fromCocoa: target, primaryHeight: ph)
        var pos = cg.origin
        var size = cg.size
        // Size first: on the left the window also moves right, and shrinking first keeps it on screen.
        if let v = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, v) }
        if let v = AXValueCreate(.cgPoint, &pos) { AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, v) }
        return true
    }

    // MARK: Window server reads

    /// One window's frame from the window server (CG coordinates). ~0.06 ms.
    static func windowRect(_ id: CGWindowID) -> CGRect? {
        guard id != 0, let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let info = list.first, (info[kCGWindowNumber as String] as? CGWindowID) == id else { return nil }
        return rect(info)
    }

    private static func rect(_ info: [String: Any]) -> CGRect? {
        guard let b = info[kCGWindowBounds as String] else { return nil }
        return CGRect(dictionaryRepresentation: b as! CFDictionary)
    }

    private static func onScreenWindows() -> [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    /// Rex's front-most main window on the current space (dialogs and the settings window are skipped).
    private func frontRexWindow() -> (CGWindowID, CGRect)? {
        guard rexPID != 0 else { return nil }
        for w in Self.onScreenWindows() where (w[kCGWindowOwnerPID as String] as? pid_t) == rexPID
            && (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, let r = Self.rect(w),
                  isMainRexWindow(id, r) else { continue }
            return (id, r)
        }
        return nil
    }

    /// The front-most normal window under the mouse, if it is one of Rex's main windows (edges widened for
    /// resize handles). A Rex dialog under the mouse covers whatever is behind it, so that's nil too.
    private func rexWindow(under m: CGPoint) -> (CGWindowID, CGRect)? {
        guard rexPID != 0 else { return nil }
        for w in Self.onScreenWindows() where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let r = Self.rect(w) else { continue }
            let isRex = (w[kCGWindowOwnerPID as String] as? pid_t) == rexPID
            if isRex, r.insetBy(dx: -6, dy: -6).contains(m), let id = w[kCGWindowNumber as String] as? CGWindowID {
                return isMainRexWindow(id, r) ? (id, r) : nil
            }
            if r.contains(m) { return nil }
        }
        return nil
    }

    /// `RexWindowFilter` on this window. Once AX has confirmed a main window it isn't asked again (its role
    /// and identifier never change); anything else is asked again next time, since a window queried right as
    /// it is created may not report its subrole yet.
    private func isMainRexWindow(_ id: CGWindowID, _ r: CGRect) -> Bool {
        if mainWindows.contains(id) { return true }
        let ax = axInfo(matching: r)
        let main = RexWindowFilter.isMainWindow(size: r.size, ax: ax)
        if main, case .found = ax {
            if mainWindows.count > 64 { mainWindows = [] }
            mainWindows.insert(id)
        }
        return main
    }

    private func axInfo(matching r: CGRect) -> RexWindowAX {
        guard let axApp, let windows = Self.axWindows(of: axApp) else { return .unavailable }
        guard let w = Self.axWindow(in: windows, matching: r) else {
            let listsSession = windows.contains {
                RexWindowFilter.isSessionWindow(subrole: Self.string($0, kAXSubroleAttribute), identifier: Self.string($0, "AXIdentifier"))
            }
            return .notFound(listsSessionWindow: listsSession)
        }
        return .found(subrole: Self.string(w, kAXSubroleAttribute), identifier: Self.string(w, "AXIdentifier"))
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &v) == .success else { return nil }
        return v as? String
    }

    private static func axWindows(of app: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    private static func axWindow(of app: AXUIElement, matching r: CGRect) -> AXUIElement? {
        axWindows(of: app).flatMap { axWindow(in: $0, matching: r) }
    }

    private static func axWindow(in windows: [AXUIElement], matching r: CGRect) -> AXUIElement? {
        for w in windows {
            var pv: CFTypeRef?, sv: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv) == .success,
                  AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv) == .success,
                  let pv, let sv else { continue }
            var p = CGPoint.zero, s = CGSize.zero
            AXValueGetValue(pv as! AXValue, .cgPoint, &p)
            AXValueGetValue(sv as! AXValue, .cgSize, &s)
            if abs(p.x - r.minX) < 2, abs(p.y - r.minY) < 2, abs(s.width - r.width) < 2, abs(s.height - r.height) < 2 { return w }
        }
        return nil
    }
}

/// CADisplayLink needs an Objective-C target; this one forwards to a closure without retaining the owner.
/// The link is added to the main run loop, so it fires on the main thread.
@MainActor
final class DisplayLinkProxy: NSObject {
    private let handler: @MainActor () -> Void
    init(_ handler: @escaping @MainActor () -> Void) { self.handler = handler }
    @objc func tick(_ link: CADisplayLink) { handler() }
}
