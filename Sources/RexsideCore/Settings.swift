import Foundation
import Observation

public enum PanelSide: String, Codable, Sendable, CaseIterable { case right, left }

/// Which of Rex's two sidebar views the tab list shows (Rex's eye button): every tab by session, or
/// the tabs with agent activity by priority (decisions 9).
public enum SidebarView: String, Codable, Sendable, CaseIterable { case allTabs, activity }

/// Everything the user can configure. Stored as `settings.json` in the data directory.
/// No notification settings: rexside posts no notifications of its own; Rex.app notifies for agent states
/// (the user's call after the real-app check: no duplicate notifications, no option to have them).
public struct AppSettings: Codable, Sendable, Equatable {
    /// Left by default: where Rex's own sidebar was, which the user turns off (decisions 9).
    public var panelSide: PanelSide = .left
    /// "让 Rex 窗口让位": when Rex fills the screen, shrink it so the panel doesn't cover it. Off by default.
    public var rexYields = false
    /// Remembered floating-panel frame (used without Accessibility permission), Cocoa coordinates.
    public var floatingFrame: [Double]?
    /// Pins of the old Agents section (Rex block IDs), read once to pin their tabs (`pinnedTabs`).
    public var pinnedAgents: [String] = []
    /// The repo section's height as a share of the sidebar's list area, set by dragging the divider above
    /// the tab list; nil: fit the repos, at most 45%.
    public var reposShare: Double?
    /// Repos whose worktrees are folded away in the repo section (main checkout paths).
    public var collapsedRepos: [String] = []
    /// The tab list's view (decisions 9).
    public var sidebarView: SidebarView = .allTabs
    /// Tabs pinned to the top of the tab list, by Rex window ID.
    public var pinnedTabs: [String] = []
    /// Sessions folded away in the tab list, by session ID.
    public var collapsedSessions: [String] = []
    public var language: AppLanguage = .system

    public init() {}

    // Tolerate missing keys so older settings files keep loading; keys no longer used (`repos`, `hotkey`,
    // `submitReviewWithEnter`...) are ignored.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        panelSide = try c.decodeIfPresent(PanelSide.self, forKey: .panelSide) ?? d.panelSide
        rexYields = try c.decodeIfPresent(Bool.self, forKey: .rexYields) ?? d.rexYields
        floatingFrame = try c.decodeIfPresent([Double].self, forKey: .floatingFrame)
        pinnedAgents = try c.decodeIfPresent([String].self, forKey: .pinnedAgents) ?? d.pinnedAgents
        reposShare = try c.decodeIfPresent(Double.self, forKey: .reposShare)
        collapsedRepos = try c.decodeIfPresent([String].self, forKey: .collapsedRepos) ?? d.collapsedRepos
        sidebarView = (try? c.decodeIfPresent(SidebarView.self, forKey: .sidebarView)) ?? d.sidebarView
        pinnedTabs = try c.decodeIfPresent([String].self, forKey: .pinnedTabs) ?? d.pinnedTabs
        collapsedSessions = try c.decodeIfPresent([String].self, forKey: .collapsedSessions) ?? d.collapsedSessions
        language = (try? c.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? d.language
    }
}

/// How worktree folders are usually named: the branch with `/` replaced by `-`.
public enum WorktreeLayout {
    public static func directoryName(forBranch branch: String) -> String {
        branch.replacingOccurrences(of: "/", with: "-")
    }
}

/// Observable settings, persisted to `<data dir>/settings.json` on every change.
@MainActor
@Observable
public final class SettingsStore {
    public var settings: AppSettings {
        didSet { if settings != oldValue { persist() } }
    }
    @ObservationIgnored private let file: JSONFile<AppSettings>
    public private(set) var lastError: String?

    public init(dataDirectory: URL) {
        file = JSONFile(dataDirectory.appendingPathComponent("settings.json"))
        settings = (try? file.load()) ?? AppSettings()
    }

    private func persist() {
        do { try file.save(settings); lastError = nil } catch { lastError = "\(error)" }
    }
}
