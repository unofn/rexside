import Foundation

/// Git state of one worktree.
public struct GitStatus: Sendable, Hashable {
    /// nil when HEAD is detached.
    public var branch: String?
    public var headShort: String
    public var upstream: String?
    /// Relative to the upstream when there is one.
    public var ahead: Int
    public var behind: Int
    /// The base the worktree is compared against (e.g. origin/main) and the counts relative to it.
    public var base: String?
    public var aheadOfBase: Int
    public var behindBase: Int
    /// Uncommitted changes: staged, unstaged and untracked paths.
    public var changedFiles: Int
    public var conflicted: Int
    public var updatedAt: Date

    public init(branch: String?, headShort: String, upstream: String? = nil, ahead: Int = 0, behind: Int = 0,
                base: String? = nil, aheadOfBase: Int = 0, behindBase: Int = 0, changedFiles: Int = 0, conflicted: Int = 0,
                updatedAt: Date = Date()) {
        self.branch = branch; self.headShort = headShort; self.upstream = upstream; self.ahead = ahead; self.behind = behind
        self.base = base; self.aheadOfBase = aheadOfBase; self.behindBase = behindBase; self.changedFiles = changedFiles
        self.conflicted = conflicted; self.updatedAt = updatedAt
    }
}

public enum CIState: String, Sendable, Hashable, Codable {
    case none, pending, success, failure
}

/// A pull request and its checks, from `gh pr view --json ...`.
public struct PRStatus: Sendable, Hashable {
    public enum State: String, Sendable, Hashable { case open, draft, merged, closed }
    public var number: Int
    public var title: String
    public var url: String
    public var state: State
    public var ci: CIState
    public var checksPassed: Int
    public var checksFailed: Int
    public var checksPending: Int
    /// APPROVED, CHANGES_REQUESTED, REVIEW_REQUIRED or nil.
    public var reviewDecision: String?
    public var updatedAt: Date

    public init(number: Int, title: String, url: String, state: State, ci: CIState, checksPassed: Int = 0,
                checksFailed: Int = 0, checksPending: Int = 0, reviewDecision: String? = nil, updatedAt: Date = Date()) {
        self.number = number; self.title = title; self.url = url; self.state = state; self.ci = ci
        self.checksPassed = checksPassed; self.checksFailed = checksFailed; self.checksPending = checksPending
        self.reviewDecision = reviewDecision; self.updatedAt = updatedAt
    }
}

/// A PR change rexside notifies about: Rex.app doesn't know about PRs, so these are the only
/// notifications rexside sends (decisions 8). Only real transitions seen while running or since the
/// last run (a persisted baseline), never on first sight.
public struct PREvent: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable, Codable {
        /// CI went from passing or running to failing.
        case ciFailed
        case merged
        /// Closed without merging.
        case closed
    }
    public var kind: Kind
    public var repoName: String
    public var repoPath: String
    /// The worktree whose branch the PR is for.
    public var worktree: String
    public var branch: String
    public var pr: PRStatus

    public init(kind: Kind, repoName: String, repoPath: String, worktree: String, branch: String, pr: PRStatus) {
        self.kind = kind; self.repoName = repoName; self.repoPath = repoPath; self.worktree = worktree
        self.branch = branch; self.pr = pr
    }
}

/// What `gh` said about a branch.
public enum PRLookup: Sendable, Hashable {
    case unknown
    case noPullRequest
    case found(PRStatus)
    /// gh missing, not logged in, no GitHub remote, network...
    case failed(String)
}

/// A checkout of a repository (`git worktree list`).
public struct Checkout: Sendable, Hashable, Identifiable {
    public var id: String { path }
    public var path: String
    public var branch: String?
    public var head: String
    public var isMain: Bool
    public var lastCommitAt: Date?
    public var lastCommitSubject: String?
    public init(path: String, branch: String?, head: String, isMain: Bool, lastCommitAt: Date? = nil, lastCommitSubject: String? = nil) {
        self.path = path; self.branch = branch; self.head = head; self.isMain = isMain
        self.lastCommitAt = lastCommitAt; self.lastCommitSubject = lastCommitSubject
    }
}
