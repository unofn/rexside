import Foundation

// Module boundaries. RexKit implements `RexControlling`; GitKit implements `GitServicing` and `PRServicing`;
// RexsideUI only talks to these protocols plus the observable stores (`RexMonitor`, `SettingsStore`,
// `RepoOverviewStore`, `LineageStore`). The lead wires concrete types in `RexsideUI/ServiceWiring.swift`.
// See docs/decisions.md.
//
// rexside is Rex's enhanced console: it only does what Rex can't. It reads Rex and jumps when the user
// clicks; it never creates or deletes worktrees.

public enum ServiceError: Error, Sendable, CustomStringConvertible, Equatable {
    case notConnected
    case rexAppNotRunning
    case notFound(String)
    case failed(String)
    case cancelled

    public var description: String {
        switch self {
        case .notConnected: L("Not connected to Rex", zh: "没有连上 Rex")
        case .rexAppNotRunning: L("Rex.app isn't running", zh: "Rex.app 没在运行")
        case .notFound(let s): L("Can't find \(s)", zh: "找不到 \(s)")
        case .failed(let s): s
        case .cancelled: L("Canceled", zh: "已取消")
        }
    }
}

/// Everything rexside asks of Rex besides reading state (which `RexMonitor` publishes).
@MainActor
public protocol RexControlling: AnyObject {
    /// Makes Rex.app show the block's session and window, focuses the block, and brings Rex.app to the
    /// front (launching it if needed). Keyboard focus ends up in that terminal.
    func jump(to location: BlockLocation) async throws
}

/// Git plumbing for one repository or worktree. Stateless; safe to call from anywhere.
public protocol GitServicing: Sendable {
    func defaultBranch(repo: String) async throws -> String
    /// Main checkout first, then the others by most recent commit.
    func checkouts(repo: String) async throws -> [Checkout]
    func status(worktree: String, base: String?) async throws -> GitStatus
}

public protocol PRServicing: Sendable {
    /// The repo's pull requests keyed by head branch, in one `gh pr list` call (open ones, plus recently
    /// merged or closed ones so a finished branch still shows its PR).
    func pullRequests(repo: String) async -> PRListLookup
}

public enum PRListLookup: Sendable, Hashable {
    case found([String: PRStatus])
    /// gh missing, not logged in, no GitHub remote, network...
    case failed(String)
}


