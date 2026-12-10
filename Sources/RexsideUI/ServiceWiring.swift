import Foundation
import RexsideCore
import RexKit
import GitKit

// Lead-owned: the only place that names concrete service types. Workers don't edit this file.

/// Everything the UI needs, built once at launch.
@MainActor
public struct AppServices {
    public var env: RexsideEnvironment
    public var monitor: RexMonitor
    public var settings: SettingsStore
    public var rex: RexControlling
    /// Called once after the UI is up (starts monitors and watchers).
    public var start: @MainActor () -> Void
    /// All worktrees of every repo with git status and PRs (kept current by the Git layer).
    public var repoOverview = RepoOverviewStore()
    /// Which block created which session or window (kept by the Rex layer).
    public var lineage = LineageStore(dataDirectory: nil)
    /// The directories terminals in Rex are working in; the repo overview lists the repos they're in.
    public var setRepoSources: (@MainActor (Set<String>) -> Void)?
    /// Sets who hears PR events (CI failed, merged, closed) from the repo overview; call before `start`.
    public var setPREventHandler: (@MainActor (@escaping @MainActor (PREvent) -> Void) -> Void)?

    public init(env: RexsideEnvironment, monitor: RexMonitor, settings: SettingsStore, rex: RexControlling,
                start: @escaping @MainActor () -> Void) {
        self.env = env; self.monitor = monitor; self.settings = settings; self.rex = rex
        self.start = start
    }
}

public enum ServiceWiring {
    @MainActor
    public static func make(env: RexsideEnvironment) -> AppServices {
        try? env.ensureDataDirectory()
        let monitor = RexMonitor(socketPath: env.rexSocketPath)
        let settings = SettingsStore(dataDirectory: env.dataDirectory)
        let rex = RexService(monitor: monitor)
        let git = GitService()
        let pr = GHService(ghPath: env.ghPath)
        let repoOverview = RepoOverviewStore()
        let overview = RepoOverviewMonitor(git: git, pr: pr, store: repoOverview)
        overview.prSeenFile = env.dataDirectory.appendingPathComponent("pr-seen.json")
        let lineage = LineageStore(dataDirectory: env.dataDirectory)
        monitor.lineage = lineage // must be set before monitor.start()
        var services = AppServices(env: env, monitor: monitor, settings: settings, rex: rex,
                                   start: {
                                       monitor.start()
                                       overview.start()
                                   })
        services.repoOverview = repoOverview
        services.lineage = lineage
        services.setRepoSources = { overview.setSources($0) }
        services.setPREventHandler = { overview.onPREvent = $0 }
        return services
    }
}
