import Foundation
import Observation

/// One checkout of a repository, as the sidebar's repo section shows it.
public struct WorktreeEntry: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    /// nil when HEAD is detached.
    public var branch: String?
    public var head: String
    public var isMain: Bool
    public var lastCommitAt: Date?
    /// nil until first read.
    public var status: GitStatus?
    public var statusError: String?
    /// The PR whose head is this branch; `.unknown` until looked up.
    public var pr: PRLookup

    public init(path: String, branch: String?, head: String, isMain: Bool, lastCommitAt: Date? = nil,
                status: GitStatus? = nil, statusError: String? = nil, pr: PRLookup = .unknown) {
        self.path = path; self.branch = branch; self.head = head; self.isMain = isMain
        self.lastCommitAt = lastCommitAt; self.status = status; self.statusError = statusError; self.pr = pr
    }
}

/// A repository and all its checkouts (main first, then by most recent commit).
public struct RepoEntry: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var name: String
    public var defaultBranch: String?
    public var worktrees: [WorktreeEntry]
    /// Listing failed (not a git repo, path gone...).
    public var error: String?

    public init(path: String, name: String, defaultBranch: String? = nil, worktrees: [WorktreeEntry] = [],
                error: String? = nil) {
        self.path = path; self.name = name; self.defaultBranch = defaultBranch; self.worktrees = worktrees
        self.error = error
    }
}

/// Every configured repo (plus repos that have tasks) with all its worktrees, their git status and PRs.
/// The Git layer's `RepoOverviewMonitor` keeps it current; the UI only reads it.
@MainActor
@Observable
public final class RepoOverviewStore {
    public var repos: [RepoEntry] = []
    public init() {}

    public func worktree(at path: String) -> WorktreeEntry? {
        for r in repos { if let w = r.worktrees.first(where: { $0.path == path }) { return w } }
        return nil
    }
}
