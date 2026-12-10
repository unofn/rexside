import AppKit
import Observation
import RexsideCore
import RexKit

/// Shared UI state over the services: jumping, opening PRs, the banner.
/// Views only read this and the stores; writes to Rex (jumps, and the tab list's changes through `commands`)
/// happen only on an explicit click.
@MainActor
@Observable
public final class UIModel {
    /// A short message at the bottom of the panel (jump failures and the like).
    public private(set) var banner: String?
    /// Shown in the panel, e.g. "following needs Accessibility".
    public var panelNotice: PanelNotice?
    /// The panel floats at a remembered frame (no following): show a drag handle.
    public var panelFloating = true

    @ObservationIgnored public let services: AppServices
    @ObservationIgnored public var openSettings: @MainActor () -> Void = {}
    @ObservationIgnored private var bannerTask: Task<Void, Never>?

    // MARK: Tab sidebar (decisions 9)

    /// Changes in Rex: new, close, rename, move tabs and sessions; mute, unread; Rex's command palette.
    /// The rex-tabs worker supplies the real one; `run` reports failures in the banner.
    @ObservationIgnored public var commands: any RexCommanding = UnavailableRexCommands()
    /// The row under the pointer that the panel shows a detail card for (like Rex's activity popover):
    /// the tab and the row's frame in the panel window's coordinates (top-left origin). Set by the
    /// sidebar, shown by the panel controller.
    public var hoverCard: HoverCard?
    /// Lets the panel take the keyboard while the sidebar edits a name inline (true), and gives it back
    /// to Rex afterwards (false). Set by the panel controller.
    @ObservationIgnored public var panelKeyboard: @MainActor (Bool) -> Void = { _ in }
    /// The tab list's inline rename and close confirmation (one at a time for the whole list).
    @ObservationIgnored let tabsUI = TabsUIState()

    public init(services: AppServices) {
        self.services = services
        // Every start and end of an inline rename takes the keyboard for the panel and gives it back.
        tabsUI.onEditing = { [weak self] editing in
            guard let self else { return }
            self.hoverCard = nil
            self.panelKeyboard(editing)
        }
    }

    public var monitor: RexMonitor { services.monitor }
    /// The pane Rex.app is showing (its focused session's active tab), highlighted like Rex's selected tab.
    var focusedBlock: BlockID? {
        RexLook.focusedBlock(in: monitor.sessions, session: RexLook.shared.focusedSessionID)
    }
    public var settings: SettingsStore { services.settings }

    // MARK: Actions

    public func jump(_ loc: BlockLocation) {
        EventLog.log("jump \(loc.sessionID) \(loc.windowID ?? "-") \(loc.blockID) front=\(EventLog.frontmost)")
        Task {
            do {
                try await services.rex.jump(to: loc)
                try? await Task.sleep(for: .milliseconds(400))
                EventLog.log("jump ok front=\(EventLog.frontmost)")
            } catch {
                EventLog.log("jump failed: \(error)")
                show(L("Couldn't go to the tab: \(error)", zh: "跳转失败：\(error)"))
            }
        }
    }

    public func openPR(_ pr: PRStatus) {
        guard let url = URL(string: pr.url), url.scheme == "https" || url.scheme == "http" else {
            show(L("Invalid PR URL: \(pr.url)", zh: "PR 地址不对：\(pr.url)")); return
        }
        NSWorkspace.shared.open(url)
    }

    public func show(_ message: String) {
        banner = message
        bannerTask?.cancel()
        bannerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.banner = nil
        }
    }

    public func dismissBanner() { banner = nil }

    /// Performs a change in Rex; failures go to the banner.
    public func run(_ command: RexCommand, onFailure: (@MainActor () -> Void)? = nil) {
        EventLog.log("command \(command)")
        Task {
            do { try await commands.perform(command) } catch {
                show(L("That didn't work: \(error)", zh: "没做成：\(error)"))
                onFailure?()
            }
        }
    }
}
