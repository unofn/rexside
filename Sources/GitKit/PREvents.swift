import Foundation
import RexsideCore

/// Turns successive `gh pr list` results into `PREvent`s (decisions「PR 通知」). Pure: the caller owns
/// persistence (`PRSeenFile`) and decides which PRs to show it (only those of checked-out branches).
///
/// - Keyed by (repo, branch, PR number). A key seen for the first time is only recorded, never reported.
/// - ciFailed: the PR is open or draft and its CI went to failure from anything else (success, pending, or
///   none: checks that fail quickly may never be seen running). Reported again only after CI has left
///   failure (fixed, re-run, or a new push), so a new failing run is news and a still-failing one isn't.
/// - merged / closed: the PR was open or draft, now merged / closed (without merging). Once per PR, ever.
public struct PREventDetector: Sendable, Equatable {
    public struct Key: Hashable, Sendable {
        public var repo: String
        public var branch: String
        public var number: Int
    }

    /// What was last seen of one PR (stored as raw values: `PRStatus.State` isn't Codable).
    public struct Seen: Codable, Sendable, Hashable {
        public var repo: String
        public var branch: String
        public var number: Int
        public var state: String
        public var ci: String
        /// Kinds already reported for this PR.
        public var notified: [PREvent.Kind]
        /// When state or CI last changed (or the PR was first seen); old entries are pruned.
        public var changedAt: Date

        var key: Key { Key(repo: repo, branch: branch, number: number) }
    }

    /// One PR on a checked-out branch, as the repo overview maps it.
    public struct Observation: Sendable, Hashable {
        public var worktree: String
        public var branch: String
        public var pr: PRStatus
        public init(worktree: String, branch: String, pr: PRStatus) {
            self.worktree = worktree; self.branch = branch; self.pr = pr
        }
    }

    public private(set) var seen: [Key: Seen] = [:]

    public init(entries: [Seen] = []) {
        for e in entries { seen[e.key] = e }
    }

    /// The baseline, in a stable order (for the file).
    public var entries: [Seen] {
        seen.values.sorted { ($0.repo, $0.branch, $0.number) < ($1.repo, $1.branch, $1.number) }
    }

    /// Compares one repo's current PRs with the baseline, records them, and returns what to report.
    /// `changed` is false when the baseline is exactly as before (nothing to save).
    public mutating func observe(repoPath: String, repoName: String, _ observations: [Observation],
                                 now: Date = Date()) -> (events: [PREvent], changed: Bool) {
        // Whole seconds, like the file keeps them: a reloaded baseline equals the one saved.
        let now = Date(timeIntervalSince1970: now.timeIntervalSince1970.rounded(.down))
        var events: [PREvent] = []
        var changed = false
        for o in observations {
            let key = Key(repo: repoPath, branch: o.branch, number: o.pr.number)
            guard var s = seen[key] else {
                seen[key] = Seen(repo: repoPath, branch: o.branch, number: o.pr.number, state: o.pr.state.rawValue,
                                 ci: o.pr.ci.rawValue, notified: [], changedAt: now)
                changed = true
                continue
            }
            let kinds = Self.kinds(from: s, to: o.pr)
            let before = s
            s.state = o.pr.state.rawValue
            s.ci = o.pr.ci.rawValue
            if s.state != before.state || s.ci != before.ci { s.changedAt = now }
            // Only merges and closes are once-ever; CI failures are bounded by the CI state itself.
            s.notified += kinds.filter { $0 != .ciFailed }
            if s != before {
                seen[key] = s
                changed = true
            }
            for k in kinds {
                events.append(PREvent(kind: k, repoName: repoName, repoPath: repoPath, worktree: o.worktree,
                                      branch: o.branch, pr: o.pr))
            }
        }
        return (events, changed)
    }

    /// What going from `previous` to `current` reports, leaving out kinds already reported.
    static func kinds(from previous: Seen, to current: PRStatus) -> [PREvent.Kind] {
        let wasOpen = previous.state == PRStatus.State.open.rawValue || previous.state == PRStatus.State.draft.rawValue
        let isOpen = current.state == .open || current.state == .draft
        var out: [PREvent.Kind] = []
        if isOpen, previous.ci != CIState.failure.rawValue, current.ci == .failure { out.append(.ciFailed) }
        if wasOpen, current.state == .merged { out.append(.merged) }
        if wasOpen, current.state == .closed { out.append(.closed) }
        return out.filter { $0 == .ciFailed || !previous.notified.contains($0) }
    }

    /// Drops entries whose state and CI haven't changed for `maxAge`, except `keep` (PRs still on screen).
    /// Returns whether anything was dropped.
    @discardableResult
    public mutating func prune(olderThan maxAge: TimeInterval, keep: Set<Key>, now: Date = Date()) -> Bool {
        let before = seen.count
        seen = seen.filter { k, s in keep.contains(k) || now.timeIntervalSince(s.changedAt) < maxAge }
        return seen.count != before
    }
}

/// `<data dir>/pr-seen.json`: the PR baseline, so a restart neither repeats an event nor misses one that
/// happened while rexside wasn't running.
public struct PRSeenFile: Codable, Sendable, Equatable {
    public var version = 1
    public var prs: [PREventDetector.Seen]

    public init(prs: [PREventDetector.Seen]) { self.prs = prs }

    public static func load(_ url: URL) -> PREventDetector {
        do {
            guard let f = try JSONFile<PRSeenFile>(url).load() else { return PREventDetector() }
            return PREventDetector(entries: f.prs)
        } catch {
            NSLog("rexside: ignoring unreadable \(url.path): \(error)")
            return PREventDetector()
        }
    }

    public static func save(_ detector: PREventDetector, to url: URL) {
        do {
            try JSONFile<PRSeenFile>(url).save(PRSeenFile(prs: detector.entries))
        } catch {
            NSLog("rexside: couldn't save \(url.path): \(error)")
        }
    }
}
