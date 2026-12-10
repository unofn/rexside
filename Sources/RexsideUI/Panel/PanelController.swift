import AppKit
import ApplicationServices
import RexsideCore
import RexKit

/// Owns the side panel window: where it is (following Rex's window, or floating at a remembered frame) and
/// when it shows (only while Rex.app or rexside is frontmost); the detail card beside it and keyboard on
/// demand for inline edits.
@MainActor
final class PanelController {
    let panel: SidePanel
    private let env: RexsideEnvironment
    let settings: SettingsStore
    let ui: UIModel
    private var metrics = PanelGeometry.Metrics()
    private var follower: WindowFollower?
    private var trustTimer: Timer?
    /// Rebuilds the Accessibility notice when the language changes.
    private var noticeLoop: ObservationLoop<PanelNotice>?
    private var saveTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var placingProgrammatically = false
    /// The detail card beside the panel (`UIModel.hoverCard`).
    let hoverCards: HoverCardController
    /// Keyboard on demand for inline edits (`UIModel.panelKeyboard`).
    let keyboard: PanelKeyboard

    init(panel: SidePanel, env: RexsideEnvironment, settings: SettingsStore, ui: UIModel, width: CGFloat) {
        self.panel = panel; self.env = env; self.settings = settings; self.ui = ui
        metrics.width = width
        hoverCards = HoverCardController(panel: panel, model: ui, side: { [settings] in settings.settings.panelSide },
                                         headless: env.headless)
        // Rex.app is only ever activated for the user's own server, never from headless or isolated dev runs.
        let mayActivateRex = !env.headless && env.usesUsersRexServer
        keyboard = PanelKeyboard(effects: .live(panel: panel, mayActivateRex: mayActivateRex, simulate: env.headless,
                                                activateRex: { SystemRexApp().activate() }))
    }

    var isFollowing: Bool { follower != nil }

    func start() {
        let keyboard = self.keyboard
        ui.panelKeyboard = { keyboard.set($0) }
        hoverCards.start()
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { keyboard.panelResignedKey() }
        })
        placeFloating()
        let ws = NSWorkspace.shared.notificationCenter
        observers.append(ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.updateVisibility() }
        })
        observers.append(ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.updateVisibility() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { self.follower?.reposition() }
        })
        // One of rexside's own windows came to the front (the panel itself never becomes key): keep the
        // panel under it.
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                                                queue: .main) { _ in
            MainActor.assumeIsolated { self.updateLayer() }
        })
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: panel, queue: .main) { _ in
                MainActor.assumeIsolated { self.panelMoved() }
            })
        }

        if env.floatingPanel {
            ui.panelFloating = true
        } else if AXIsProcessTrusted() {
            startFollowing()
        } else {
            // The system's own prompt (opens 系统设置 › 辅助功能); the user decides there.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            ui.panelFloating = true
            ui.panelNotice = Self.trustNotice()
            // The loop can't be stopped, so it does nothing once following has started.
            let loop = ObservationLoop(value: Self.trustNotice) { [weak self] notice in
                guard let self, self.follower == nil else { return }
                self.ui.panelNotice = notice
            }
            loop.arm()
            noticeLoop = loop
            // The user grants it by hand; notice when they have.
            trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if AXIsProcessTrusted() { self.startFollowing() }
                }
            }
        }
        updateVisibility()
    }

    private static func trustNotice() -> PanelNotice {
        PanelNotice(
            text: L("To follow Rex's window, the sidebar needs Accessibility access. Allow Rexside in System Settings › Privacy & Security › Accessibility.",
                    zh: "侧栏要跟随 Rex 窗口，需要在「系统设置 › 隐私与安全性 › 辅助功能」里允许 Rexside。"),
            action: L("Following starts once it's allowed. Until then, drag the handle at the top of the sidebar to move it.",
                      zh: "授权后会自动开始跟随；现在可以拖动侧栏顶部的把手移动它。"))
    }

    private func startFollowing() {
        guard follower == nil else { return }
        let f = WindowFollower(panel: panel, metrics: metrics, side: { [settings] in settings.settings.panelSide },
                               yields: { [settings] in settings.settings.rexYields })
        guard f.start() else { return } // tap refused: keep polling
        trustTimer?.invalidate()
        trustTimer = nil
        follower = f
        EventLog.log("follow started")
        ui.panelFloating = false
        ui.panelNotice = nil
        f.reposition()
    }

    /// Settings changed (side, yielding).
    func settingsChanged() { follower?.reposition() }

    func updateVisibility() {
        let front = NSWorkspace.shared.frontmostApplication
        let show = env.alwaysShowPanel || front?.bundleIdentifier == WindowFollower.rexBundleID
            || front?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        if show {
            follower?.reposition()
            if !panel.isVisible {
                if env.panelBehind { panel.level = .normal; panel.orderBack(nil) } else { panel.orderFrontRegardless() }
                EventLog.log("panel shown front=\(front?.bundleIdentifier ?? "?") following=\(follower != nil) panel=\(EventLog.rect(panel.frame))")
            }
            updateLayer()
        } else if panel.isVisible {
            hoverCards.panelHidden()
            panel.orderOut(nil)
            EventLog.log("panel hidden front=\(front?.bundleIdentifier ?? "?")")
        }
        // Recent output is only read periodically while something shows it.
        ui.monitor.outputRefreshPaused = !panel.isVisible
    }

    /// Above Rex while Rex is in front (the panel may overlap its window's edge); an ordinary window just
    /// under rexside's own settings window while that is in front, so the panel never covers it.
    func updateLayer() {
        if env.panelBehind { return }
        let ours = NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        let front = ours ? NSApp.windows.first { $0 !== panel && $0.isVisible && ($0.isKeyWindow || $0.isMainWindow) } : nil
        let level: NSWindow.Level = front == nil ? .floating : .normal
        if panel.level != level { panel.level = level }
        if let front, panel.isVisible { panel.order(.below, relativeTo: front.windowNumber) }
    }

    // MARK: Floating

    private func placeFloating() {
        placingProgrammatically = true
        defer { placingProgrammatically = false }
        if let f = settings.settings.floatingFrame, f.count == 4 {
            let r = NSRect(x: f[0], y: f[1], width: f[2], height: f[3])
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) {
                panel.setFrame(r, display: true)
                return
            }
        }
        guard let screen = NSScreen.main else { return }
        panel.setFrame(PanelGeometry.defaultFloatingFrame(visible: screen.visibleFrame, side: settings.settings.panelSide,
                                                          metrics: metrics), display: true)
    }

    /// Sets the floating frame (debug command for tall screenshots); not remembered.
    func setFloatingFrame(_ r: NSRect) {
        placingProgrammatically = true
        panel.setFrame(r, display: true)
        placingProgrammatically = false
    }

    private func panelMoved() {
        guard follower == nil, !placingProgrammatically, !env.headless else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self else { return }
            let f = self.panel.frame
            self.settings.settings.floatingFrame = [f.minX, f.minY, f.width, f.height].map { Double($0.rounded()) }
        }
    }
}
