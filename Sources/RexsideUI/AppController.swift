import AppKit
import SwiftUI
import Observation
import RexsideCore
import RexKit

/// Wires the app: services, side panel, settings window, debug commands. Services come from
/// `ServiceWiring.make` (lead-owned).
@MainActor
public final class AppController: NSObject, NSApplicationDelegate {
    public let env = RexsideEnvironment()
    public private(set) var services: AppServices!
    public private(set) var ui: UIModel!
    private var panelController: PanelController!
    private var settingsWindow: SettingsWindowController?
    private var prNotifier: PRNotifier?
    private lazy var debug = DebugCommands(instance: env.instance)
    private var observationLoops: [AnyObject] = []
    private let panelWidth: CGFloat = 300

    override public init() { super.init() }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        services = ServiceWiring.make(env: env)
        applyLanguage()
        EventLog.configure(dataDirectory: env.dataDirectory)
        EventLog.log("launch server=\(env.rexServer) trusted=\(AXIsProcessTrusted()) front=\(EventLog.frontmost)")
        BackgroundCursor.enable()
        let ui = UIModel(services: services)
        ui.commands = RexCommands(monitor: services.monitor)
        self.ui = ui
        ui.openSettings = { [weak self] in self?.openSettings() }

        setUpPanel()
        observeChanges()
        RexLook.shared.start()
        // PR notifications (CI failed, merged, closed): Rex.app can't know about PRs.
        let notifier = PRNotifier.live(env: env, ui: ui)
        prNotifier = notifier
        services.setPREventHandler? { notifier.notify($0) }
        services.start()
        if env.debugCommands { registerDebugCommands() }
    }

    // MARK: Panel

    private func setUpPanel() {
        let ui = self.ui!
        let panel = SidePanel(width: panelWidth, height: 720) { SidebarView(model: ui) }
        panel.identifier = NSUserInterfaceItemIdentifier("sidebar")
        if env.headless {
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
        }
        panelController = PanelController(panel: panel, env: env, settings: services.settings, ui: ui, width: panelWidth)
        panelController.start()
    }

    // MARK: Windows

    private func openSettings() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(store: services.settings, headless: env.headless)
        }
        settingsWindow?.show()
    }

    // MARK: Reacting to store changes

    private func applyLanguage() {
        Localization.shared.language = Localization.resolve(services.settings.settings.language)
    }

    private func observeChanges() {
        let s = services!
        let ui = self.ui!
        observe({ s.settings.settings.language }) { [weak self] _ in self?.applyLanguage() }
        observe({ PanelPrefs(side: s.settings.settings.panelSide, yields: s.settings.settings.rexYields) }) { [weak self] _ in
            self?.panelController.settingsChanged()
        }
        // Repos come from where Rex's terminals are.
        observe({ Set(s.monitor.cwds.values) }) { dirs in s.setRepoSources?(dirs) }
        // Pins of panes that no longer exist in Rex are dropped (only with a full, connected view of Rex).
        observe({ s.monitor.connectionState.isConnected ? Set(s.monitor.sessions.flatMap { $0.allBlocks.map(\.1.id) }) : nil }) { blocks in
            guard let blocks, !blocks.isEmpty else { return }
            let pins = s.settings.settings.pinnedAgents
            let kept = pins.filter(blocks.contains)
            if kept != pins { s.settings.settings.pinnedAgents = kept }
        }
        // Likewise pinned tabs that Rex closed, once a close can't be undone any more.
        observe({
            s.monitor.connectionState.isConnected
                ? Set(s.monitor.sessions.flatMap { $0.windows.map(\.id) } + ui.commands.reopenable.flatMap(\.windows)) : nil
        }) { windows in
            guard let windows, !windows.isEmpty else { return }
            let pins = s.settings.settings.pinnedTabs
            let kept = pins.filter(windows.contains)
            if kept != pins { s.settings.settings.pinnedTabs = kept }
        }
    }

    private struct PanelPrefs: Equatable { var side: PanelSide; var yields: Bool }

    /// Calls `onChange` whenever the observable value read by `value` changes.
    private func observe<T: Equatable>(_ value: @escaping @MainActor () -> T, onChange: @escaping @MainActor (T) -> Void) {
        let loop = ObservationLoop(value: value, onChange: onChange)
        loop.arm()
        observationLoops.append(loop)
    }

    // MARK: Debug commands

    private func registerDebugCommands() {
        debug.start()
        debug.register("quit") { _ in NSApp.terminate(nil) }
        debug.register("settings") { [weak self] _ in self?.openSettings() }
        // {"value": "system" | "en" | "zh-Hans"}
        debug.register("language") { [weak self] a in
            guard let self, let lang = (a["value"] as? String).flatMap(AppLanguage.init(rawValue:)) else { return }
            self.services.settings.settings.language = lang
        }
        panelController.registerDebugCommands(debug)
        // {"file": path}: the repo section's data (worktrees, git status, PR lookups) as JSON, for diagnosis.
        debug.register("repos") { [weak self] a in
            guard let self, let file = a["file"] as? String else { return }
            let repos = self.services.repoOverview.repos.map { r -> [String: Any] in
                ["path": r.path, "error": r.error ?? NSNull(), "worktrees": r.worktrees.map { w -> [String: Any] in
                    ["path": w.path, "branch": w.branch ?? NSNull(), "pr": String(describing: w.pr),
                     "status": w.status.map { String(describing: $0) } ?? NSNull()]
                }]
            }
            if let data = try? JSONSerialization.data(withJSONObject: repos, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: file))
            }
        }
        debug.register("panel-frame") { [weak self] a in
            guard let self else { return }
            let f = self.panelController.panel.frame
            let r = NSRect(x: (a["x"] as? Double) ?? f.minX, y: (a["y"] as? Double) ?? f.minY,
                           width: (a["w"] as? Double) ?? f.width, height: (a["h"] as? Double) ?? f.height)
            self.panelController.setFloatingFrame(r)
        }
        // {"theme": "merino-light", "chrome": "useTheme"}: preview a Rex theme; {} goes back to Rex.app's.
        debug.register("rexlook") { a in
            RexLook.shared.forcedChrome = (a["chrome"] as? String).flatMap(RexChrome.init(rawValue:))
            RexLook.shared.forcedTheme = a["theme"] as? String
        }
        debug.register("appearance") { a in
            switch a["mode"] as? String {
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            default: NSApp.appearance = nil
            }
        }
        debug.register("close") { [weak self] a in
            guard let self else { return }
            switch a["window"] as? String {
            case "settings": self.settingsWindow?.window.close()
            default: break
            }
        }
    }
}

/// Re-arms `withObservationTracking` after every change and reports the new value when it differs.
@MainActor
final class ObservationLoop<T: Equatable> {
    private let value: @MainActor () -> T
    private let onChange: @MainActor (T) -> Void
    private var last: T?

    init(value: @escaping @MainActor () -> T, onChange: @escaping @MainActor (T) -> Void) {
        self.value = value
        self.onChange = onChange
    }

    func arm() {
        last = withObservationTracking { value() } onChange: {
            Task { @MainActor in self.fire() }
        }
    }

    private func fire() {
        let old = last
        arm()
        if let new = last, new != old { onChange(new) }
    }
}
