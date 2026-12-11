import Foundation
import RexsideCore

/// Keeps `RepoOverviewStore` current: every repository that has a source directory (the working
/// directories of Rex terminals), with all its checkouts, their git status and their pull requests.
///
/// - Sources: each directory resolves once (cached, negative results too, while it stays a source) to
///   its repository's main checkout. Repos are sorted by name; one disappears when its last source
///   directory does.
/// - Listing (`checkouts` + default branch): when a repo appears, when worktrees are added, removed or
///   switch branches, when a checked-out branch moves, on `refresh`, and every `prInterval` for repos
///   whose listing failed or that aren't watched. Entries are merged in place, so nothing flickers.
/// - Status, per checkout: when it first shows up; when its files change (one directory-level FSEvents
///   stream over all the repo's checkouts; changes in directories git ignores don't count); when its
///   index or HEAD changes, or a ref it depends on moves (its branch, upstream or base), seen by a
///   file-level stream over the git common dir. Refreshes of one checkout are `minRefreshGap` apart
///   while files keep changing; an unchanged checkout isn't refreshed.
/// - Base: `GitService.status(worktree:base: nil)`, i.e. `origin/<default>` when it exists, else the
///   default branch. A checkout on that branch itself (the main checkout, usually) shows no base.
/// - PRs: one `pullRequests(repo:)` per repo when it appears, on `refresh`, right after a push (a ref under
///   `refs/remotes/` or `packed-refs` changed; at most once per `minRefreshGap`), and then every
///   `pendingPRInterval` while an open PR of a checked-out branch has CI running, else every `prInterval`;
///   one lookup (its gh calls one after another) at a time across all repos. The last result is re-mapped
///   onto the checkouts whenever the listing changes.
/// - PR events: whenever PRs are mapped onto checkouts, `PREventDetector` compares those of checked-out
///   branches with the baseline (kept in `prSeenFile`) and reports CI failures, merges and closes through
///   `onPREvent`.
/// - Cost: at most `maxConcurrentGit` git commands run at once across all repos.
/// - Reads only: no fetch, no writes; every git command runs with GIT_OPTIONAL_LOCKS=0 (`GitRunner`).
@MainActor
public final class RepoOverviewMonitor {
    private let git: GitServicing
    private let pr: PRServicing
    private let store: RepoOverviewStore

    /// How often PRs are looked up again (and failed listings retried).
    public var prInterval: Duration = .seconds(60)
    /// How often a repo's PRs are looked up again while an open PR of a checked-out branch has CI pending.
    public var pendingPRInterval: Duration = .seconds(15)
    /// PR events (CI failed, merged, closed) for worktrees in the overview. Set before `start()`.
    public var onPREvent: (@MainActor (PREvent) -> Void)?
    /// Where the PR baseline is kept between runs (`<data dir>/pr-seen.json`); nil: memory only. Set
    /// before `start()`.
    public var prSeenFile: URL?
    /// Minimum gap between two refreshes of one checkout (or listings of one repo) while things keep changing.
    public var minRefreshGap: Duration = .seconds(1)
    /// FSEvents coalescing latency in seconds (the debounce).
    public var latency: TimeInterval = 0.3
    /// Git commands running at once, across all repos.
    public var maxConcurrentGit = 4

    private var sources: Set<String> = []
    /// Source directory -> main checkout (nil: not in a git repository). Only for current sources.
    private var resolved: [String: String?] = [:]
    private var resolving: Set<String> = []
    private var repos: [String: Repo] = [:]
    private var running = false
    private var generation = 0
    private var limiter = AsyncLimiter(limit: 4)
    private var tick: Task<Void, Never>?
    private var prQueue: [String] = []
    private var prWorker: Task<Void, Never>?
    private var prEvents = PREventDetector()
    private var prEventsLoaded = false

    public init(git: GitServicing, pr: PRServicing, store: RepoOverviewStore) {
        self.git = git
        self.pr = pr
        self.store = store
    }

    // MARK: public API

    public func start() {
        guard !running else { return }
        running = true
        generation += 1
        limiter = AsyncLimiter(limit: maxConcurrentGit)
        if !prEventsLoaded, let url = prSeenFile { prEvents = PRSeenFile.load(url) }
        prEventsLoaded = true
        resolveNew()
        syncRepos()
        tick = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.prInterval ?? .seconds(60)
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self, self.running else { return }
                self.periodic()
            }
        }
    }

    public func stop() {
        running = false
        generation += 1
        tick?.cancel()
        tick = nil
        prWorker?.cancel()
        prWorker = nil
        prQueue = []
        limiter.close()
        for r in repos.values { r.stop() }
        repos = [:]
        resolving = []
    }

    /// The working directories of Rex terminals. Cheap when nothing changed.
    public func setSources(_ directories: Set<String>) {
        let dirs = Set(directories.filter { !$0.isEmpty }.map { Paths.standardize($0) })
        guard dirs != sources else { return }
        sources = dirs
        for d in Array(resolved.keys) where !dirs.contains(d) { resolved.removeValue(forKey: d) }
        guard running else { return }
        resolveNew()
        syncRepos()
    }

    /// Re-lists one repo (nil: all), refreshes every checkout's status and looks its PRs up again.
    /// With nil, source directories that weren't in a repository are resolved again too.
    public func refresh(repo: String?) {
        guard running else { return }
        let targets: [Repo]
        if let repo {
            targets = repos[Paths.standardize(repo)].map { [$0] } ?? []
        } else {
            for (d, r) in resolved where r == nil { resolved.removeValue(forKey: d) }
            resolveNew()
            targets = sortedRepos()
        }
        for r in targets {
            r.lister?.request(immediate: true)
            for t in r.trees.values { t.refresher?.request(immediate: true) }
        }
        enqueuePRs(targets.map(\.path), first: true)
    }

    // MARK: test hooks

    /// The most git operations that ran at once since `start`.
    var peakConcurrentGit: Int { limiter.peak }
    /// Status reads per checkout path and listings per repo path, as they start; resolutions per source directory,
    /// once their result is in (never reset).
    private(set) var statusReads: [String: Int] = [:]
    private(set) var listings: [String: Int] = [:]
    private(set) var resolutions: [String: Int] = [:]
    /// gh lookups started per repo path (never reset).
    private(set) var prLookups: [String: Int] = [:]
    /// Re-lists a repo now, without refreshing statuses or PRs.
    func relist(_ repo: String) { repos[Paths.standardize(repo)]?.lister?.request(immediate: true) }
    /// True while the repo's git dir and checkouts are watched.
    func isWatching(repo: String) -> Bool {
        guard let r = repos[Paths.standardize(repo)] else { return false }
        return r.gitWatcher?.isRunning == true && r.treeWatcher?.isRunning == true
    }

    // MARK: state

    @MainActor
    final class Repo {
        let path: String
        var entry: RepoEntry
        var lister: Coalescer?
        var trees: [String: Tree] = [:]
        var realCommon: String?
        var mainPath: String?
        /// `worktrees/<name>` admin dir -> checkout path.
        var adminNames: [String: String] = [:]
        var gitWatcher: FileWatcher?
        var treeWatcher: FileWatcher?
        /// Replaced working-tree streams, kept until their pending events are delivered.
        var retiring: [FileWatcher] = []
        var prs: PRListLookup?
        /// The next periodic PR lookup: one per repo, replaced by every result, dropped when the repo is queued.
        var prTimer: Task<Void, Never>?
        /// Whether `prTimer` waits `pendingPRInterval` (CI running) rather than `prInterval`.
        var prTimerFast = false
        /// Looks PRs up again after a push, at most once per `minRefreshGap`.
        var prPush: Coalescer?

        init(path: String, seed: RepoEntry?) {
            self.path = path
            entry = seed ?? RepoEntry(path: path, name: (path as NSString).lastPathComponent)
        }

        /// The PRs of checked-out branches (one per branch); empty unless the last lookup worked.
        var checkedOutPRs: [PREventDetector.Observation] {
            guard case .found(let map)? = prs else { return [] }
            var branches: Set<String> = []
            var out: [PREventDetector.Observation] = []
            for w in entry.worktrees {
                guard let b = w.branch, let pr = map[b], branches.insert(b).inserted else { continue }
                out.append(PREventDetector.Observation(worktree: w.path, branch: b, pr: pr))
            }
            return out
        }

        /// An open PR of a checked-out branch has CI running. (Other people's PRs in a busy repo always
        /// have something running; they don't count.)
        var hasPendingCI: Bool {
            checkedOutPRs.contains { ($0.pr.state == .open || $0.pr.state == .draft) && $0.pr.ci == .pending }
        }

        func prLookup(branch: String?) -> PRLookup {
            switch prs {
            case nil: return .unknown
            case .failed(let m)?: return .failed(m)
            case .found(let map)?: return branch.flatMap { map[$0] }.map { .found($0) } ?? .noPullRequest
            }
        }

        func update(_ path: String, _ change: (inout WorktreeEntry) -> Void) {
            guard let i = entry.worktrees.firstIndex(where: { $0.path == path }) else { return }
            change(&entry.worktrees[i])
        }

        func worktree(_ path: String) -> WorktreeEntry? { entry.worktrees.first { $0.path == path } }

        func stopWatchers() {
            gitWatcher?.stop()
            gitWatcher = nil
            treeWatcher?.stop()
            treeWatcher = nil
            for w in retiring { w.stop() }
            retiring = []
        }

        func stop() {
            lister?.stop()
            prPush?.stop()
            prTimer?.cancel()
            prTimer = nil
            for t in trees.values { t.stop() }
            stopWatchers()
        }
    }

    @MainActor
    final class Tree {
        let path: String
        var real: String
        var refresher: Coalescer?
        /// Branch, upstream and base from the last status: the refs whose moves change it.
        var refNames: [String] = []
        /// Worktree-relative directory -> ignored by git, with when we asked.
        var ignored: [String: (ignored: Bool, at: ContinuousClock.Instant)] = [:]

        init(path: String) {
            self.path = path
            real = OverviewPaths.real(path)
        }

        func dependsOn(_ name: String, branch: String?) -> Bool {
            if name.isEmpty { return true }
            return (refNames + [branch].compactMap { $0 }).contains { $0 == name || $0.hasPrefix(name + "/") }
        }

        func stop() {
            refresher?.stop()
        }
    }

    private func alive(_ r: Repo) -> Bool { running && repos[r.path] === r }
    private func alive(_ t: Tree, _ r: Repo) -> Bool { alive(r) && r.trees[t.path] === t }

    private func sortedRepos() -> [Repo] {
        repos.values.sorted { a, b in
            let c = a.entry.name.localizedStandardCompare(b.entry.name)
            return c != .orderedSame ? c == .orderedAscending : a.path < b.path
        }
    }

    private func publish() {
        let list = sortedRepos().map(\.entry)
        if store.repos != list { store.repos = list }
    }

    /// Runs `body` (off the main actor) once a git slot is free.
    private func limited<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let l = limiter
        guard await l.acquire() else { throw CancellationError() }
        defer { l.release() }
        return try await body()
    }

    private func periodic() {
        resolveNew()
        for r in sortedRepos() where r.entry.error != nil || r.gitWatcher == nil || r.treeWatcher == nil {
            r.lister?.request()
        }
        // PRs: each repo's lookup schedules its next one (`schedulePRs`).
    }

    // MARK: sources

    private func resolveNew() {
        guard running else { return }
        let gen = generation
        for d in sources where !resolved.keys.contains(d) && !resolving.contains(d) {
            resolving.insert(d)
            Task { await self.resolve(d, gen) }
        }
    }

    private func resolve(_ dir: String, _ gen: Int) async {
        var repo: String?
        var ok = false
        if let reader = git as? OverviewGitReading {
            do {
                repo = try await limited { try await reader.repository(containing: dir) }
                ok = true
            } catch {
                // Not cached: tried again on the next tick or refresh.
            }
        } else {
            ok = true
        }
        guard running, generation == gen else { return }
        resolving.remove(dir)
        resolutions[dir, default: 0] += 1
        if ok, sources.contains(dir) { resolved[dir] = .some(repo.map { Paths.standardize($0) }) }
        syncRepos()
    }

    private func syncRepos() {
        guard running else { return }
        let wanted = Set(sources.compactMap { resolved[$0] ?? nil })
        // While a directory is still being resolved it may belong to a repo that would otherwise go:
        // keep repos until resolution settles (a shell moving between two folders of one repo).
        if resolving.isEmpty {
            for (path, r) in repos where !wanted.contains(path) {
                r.stop()
                repos[path] = nil
            }
        }
        var added: [String] = []
        for path in wanted.sorted() where repos[path] == nil {
            let r = Repo(path: path, seed: store.repos.first { $0.path == path })
            r.lister = Coalescer(gap: minRefreshGap) { [weak self, weak r] in
                guard let self, let r else { return }
                await self.list(r)
            }
            r.prPush = Coalescer(gap: minRefreshGap) { [weak self, weak r] in
                guard let self, let r, self.alive(r) else { return }
                self.enqueuePRs([r.path], first: true)
            }
            repos[path] = r
            r.lister?.request(immediate: true)
            added.append(path)
        }
        enqueuePRs(added)
        publish()
    }

    // MARK: listing

    private func list(_ r: Repo) async {
        guard alive(r) else { return }
        guard GitRunner.isDirectory(r.path) else {
            r.entry.error = L("Folder doesn't exist: \(r.path)", zh: "目录不存在：\(r.path)")
            r.entry.worktrees = []
            for t in r.trees.values { t.stop() }
            r.trees = [:]
            r.stopWatchers()
            publish()
            return
        }
        let path = r.path
        listings[path, default: 0] += 1
        let result: (checkouts: [Checkout], defaultBranch: String?)
        do {
            result = try await limited { [git] in
                let c = try await git.checkouts(repo: path)
                let d = try? await git.defaultBranch(repo: path)
                return (c, d)
            }
        } catch is CancellationError {
            return
        } catch {
            guard alive(r) else { return }
            r.entry.error = "\(error)"
            publish()
            return
        }
        guard alive(r) else { return }
        apply(result.checkouts, defaultBranch: result.defaultBranch, to: r)
    }

    private func apply(_ checkouts: [Checkout], defaultBranch: String?, to r: Repo) {
        let previousDefault = r.entry.defaultBranch
        let old = Dictionary(r.entry.worktrees.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var entries: [WorktreeEntry] = []
        var fresh: [Tree] = []
        var moved: [Tree] = []
        for c in checkouts {
            let p = Paths.standardize(c.path)
            guard !entries.contains(where: { $0.path == p }) else { continue }
            var e = old[p] ?? WorktreeEntry(path: p, branch: c.branch, head: c.head, isMain: c.isMain)
            let headMoved = e.head != c.head
            e.branch = c.branch
            e.head = c.head
            e.isMain = c.isMain
            e.lastCommitAt = c.lastCommitAt
            e.pr = r.prLookup(branch: c.branch)
            entries.append(e)
            if let t = r.trees[p] {
                let known = e.status.map { !$0.headShort.isEmpty && c.head.hasPrefix($0.headShort) } ?? false
                if headMoved && !known { moved.append(t) }
            } else {
                let t = makeTree(p, in: r)
                r.trees[p] = t
                fresh.append(t)
            }
        }
        let keep = Set(entries.map(\.path))
        for (p, t) in r.trees where !keep.contains(p) {
            t.stop()
            r.trees[p] = nil
        }
        r.entry.worktrees = entries
        r.entry.defaultBranch = defaultBranch
        r.entry.error = nil
        r.mainPath = entries.first(where: \.isMain)?.path
        attachWatchers(r)
        if previousDefault != nil, previousDefault != defaultBranch {
            for t in r.trees.values { t.refresher?.request() }
        } else {
            for t in moved { t.refresher?.request() }
        }
        for t in fresh { t.refresher?.request(immediate: true) }
        publish()
        // The PRs gh found before this listing may only now have a checkout: report them, and poll faster
        // if one of them has CI running.
        detectPREvents(r)
        if r.prTimer != nil, r.prTimerFast != r.hasPendingCI { schedulePRs(r) }
    }

    private func makeTree(_ path: String, in r: Repo) -> Tree {
        let t = Tree(path: path)
        t.refresher = Coalescer(gap: minRefreshGap) { [weak self, weak r, weak t] in
            guard let self, let r, let t else { return }
            await self.refreshStatus(t, in: r)
        }
        return t
    }

    // MARK: status

    private func refreshStatus(_ t: Tree, in r: Repo) async {
        guard alive(t, r) else { return }
        guard GitRunner.isDirectory(t.path) else {
            r.update(t.path) { $0.status = nil; $0.statusError = L("Worktree folder doesn't exist: \(t.path)", zh: "worktree 目录不存在：\(t.path)") }
            r.lister?.request()   // probably removed; the listing drops it
            publish()
            return
        }
        let path = t.path
        statusReads[path, default: 0] += 1
        do {
            let s = try await limited { [git] in try await git.status(worktree: path, base: nil) }
            guard alive(t, r) else { return }
            t.refNames = [s.branch, s.upstream, s.base].compactMap { $0 }
            var shown = s
            if let base = s.base, let branch = s.branch, base == branch || base == "origin/" + branch {
                // Comparing a branch with itself (or its origin twin) says nothing the upstream doesn't.
                shown.base = nil
                shown.aheadOfBase = 0
                shown.behindBase = 0
            }
            let listed = r.worktree(path)
            r.update(path) { $0.status = shown; $0.statusError = nil }
            if let listed, listed.branch != s.branch || !listed.head.hasPrefix(s.headShort) {
                r.lister?.request()   // HEAD moved under us; the listing catches up
            }
        } catch is CancellationError {
            return
        } catch {
            guard alive(t, r) else { return }
            r.update(path) { $0.statusError = "\(error)" }
        }
        publish()
    }

    // MARK: watching

    private func attachWatchers(_ r: Repo) {
        if r.gitWatcher == nil {
            let candidates = [r.mainPath, r.path].compactMap { $0 }
            if let dirs = candidates.lazy.compactMap({ OverviewPaths.gitDirs(worktree: $0) }).first {
                let common = OverviewPaths.real(dirs.commonDir)
                r.realCommon = common
                let w = FileWatcher(paths: [common], latency: latency, fileEvents: true) { [weak self, weak r] events in
                    guard let self, let r else { return }
                    self.handleGitDir(events, r)
                }
                r.gitWatcher = w.isRunning ? w : nil
            }
        }
        var names: [String: String] = [:]
        if let common = r.realCommon {
            for t in r.trees.values where t.path != r.mainPath {
                guard let dirs = OverviewPaths.gitDirs(worktree: t.path) else { continue }
                let admin = OverviewPaths.real(dirs.gitDir)
                if (admin as NSString).deletingLastPathComponent == common + "/worktrees" {
                    names[(admin as NSString).lastPathComponent] = t.path
                }
            }
        }
        r.adminNames = names
        for t in r.trees.values { t.real = OverviewPaths.real(t.path) }
        let roots = OverviewPaths.roots(r.trees.values.filter { GitRunner.isDirectory($0.path) }.map(\.real))
        if roots != r.treeWatcher?.paths ?? [] {
            // The new stream only sees events from now on, while the old one may still hold some in its
            // latency window: keep the old one a little longer (duplicates coalesce).
            if let old = r.treeWatcher {
                r.retiring.append(old)
                let linger = Duration.milliseconds(Int(latency * 1000) + 500)
                Task { [weak r, weak old] in
                    try? await Task.sleep(for: linger)
                    old?.stop()
                    r?.retiring.removeAll { $0 === old }
                }
            }
            r.treeWatcher = nil
            if !roots.isEmpty {
                let w = FileWatcher(paths: roots, latency: latency) { [weak self, weak r] events in
                    guard let self, let r else { return }
                    self.handleTrees(events, r)
                }
                r.treeWatcher = w.isRunning ? w : nil
            }
        }
    }

    private static func trimmed(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private func handleGitDir(_ events: [FileWatcher.Event], _ r: Repo) {
        guard alive(r), let common = r.realCommon else { return }
        var relist = false
        var all = false
        var pushed = false
        var targets: Set<String> = []
        for e in events {
            if e.mustRescan { relist = true; all = true; continue }
            let p = Self.trimmed(e.path)
            guard p == common || p.hasPrefix(common + "/") else { continue }
            let rel = p == common ? "" : String(p.dropFirst(common.count + 1))
            switch GitDirChange.classify(rel) {
            case .irrelevant:
                continue
            case .everything:
                relist = true
                all = true
            case .allRefs:
                relist = true
                all = true
                pushed = true
            case .worktreeList:
                relist = true
            case .head(let name):
                relist = true
                if let name {
                    if let p = r.adminNames[name] { targets.insert(p) }
                } else if let m = r.mainPath {
                    targets.insert(m)
                }
            case .status(let name):
                if let name {
                    if let p = r.adminNames[name] { targets.insert(p) } else { relist = true }
                } else if let m = r.mainPath {
                    targets.insert(m)
                }
            case .ref(let remote, let name):
                if remote { pushed = true }   // a push (or fetch): a PR or its CI may have moved
                if remote && (name == "HEAD" || name.hasSuffix("/HEAD")) {
                    relist = true   // the default branch may have changed
                    all = true
                    continue
                }
                for t in r.trees.values where t.dependsOn(name, branch: r.worktree(t.path)?.branch) {
                    targets.insert(t.path)
                    // A checked-out branch moved: new head and maybe a new order.
                    if !remote, r.worktree(t.path)?.branch.map({ name.isEmpty || $0 == name || $0.hasPrefix(name + "/") }) == true {
                        relist = true
                    }
                }
            case .allStatus:
                all = true
            }
        }
        if relist { r.lister?.request() }
        for t in r.trees.values where all || targets.contains(t.path) { t.refresher?.request() }
        if pushed { r.prPush?.request() }
    }

    private func handleTrees(_ events: [FileWatcher.Event], _ r: Repo) {
        guard alive(r) else { return }
        let trees = r.trees.values.sorted { $0.real.count > $1.real.count }   // deepest first
        var direct: Set<String> = []
        var candidates: [String: Set<String>] = [:]
        var relist = false
        for e in events {
            let p = Self.trimmed(e.path)
            if e.mustRescan {
                relist = true
                for t in trees { direct.insert(t.path) }
                continue
            }
            if let c = r.realCommon, p == c || p.hasPrefix(c + "/") { continue }   // the git dir stream has it
            guard let t = trees.first(where: { p == $0.real || p.hasPrefix($0.real + "/") }) else {
                // Above a checkout: its directory itself was moved or deleted.
                if trees.contains(where: { $0.real.hasPrefix(p + "/") }) { relist = true }
                continue
            }
            if p == t.real { direct.insert(t.path); continue }
            let rel = String(p.dropFirst(t.real.count + 1))
            if rel == ".git" || rel.hasPrefix(".git/") { continue }
            candidates[t.path, default: []].insert(rel)
        }
        if relist { r.lister?.request() }
        for p in direct { r.trees[p]?.refresher?.request() }
        for (p, rels) in candidates where !direct.contains(p) {
            guard let t = r.trees[p] else { continue }
            Task { [weak self, weak t, weak r] in
                guard let self, let t, let r else { return }
                if await self.anyNotIgnored(rels, t), self.alive(t, r) { t.refresher?.request() }
            }
        }
    }

    /// False only when every directory is one git ignores (cached for 10 s per directory).
    private func anyNotIgnored(_ rels: Set<String>, _ t: Tree) async -> Bool {
        guard let reader = git as? OverviewGitReading else { return true }
        let now = ContinuousClock.now
        var unknown: [String] = []
        for rel in rels {
            if let c = t.ignored[rel], now - c.at < .seconds(10) {
                if !c.ignored { return true }
            } else {
                unknown.append(rel)
            }
        }
        guard !unknown.isEmpty else { return false }
        let ask = unknown
        let path = t.path
        guard let ignored = try? await limited({ try await reader.ignoredPaths(ask, worktree: path) }) else { return true }
        let stamp = ContinuousClock.now
        if t.ignored.count > 2000 { t.ignored.removeAll() }
        var any = false
        for rel in ask {
            let i = ignored.contains(rel)
            t.ignored[rel] = (i, stamp)
            if !i { any = true }
        }
        return any
    }

    // MARK: pull requests

    /// Queues PR lookups (one gh at a time across all repos). A queued repo's periodic timer is dropped:
    /// the lookup's result schedules the next one.
    private func enqueuePRs(_ paths: [String], first: Bool = false) {
        guard running, !paths.isEmpty else { return }
        for p in paths {
            if let r = repos[p] {
                r.prTimer?.cancel()
                r.prTimer = nil
            }
            if first {
                prQueue.removeAll { $0 == p }
                prQueue.insert(p, at: 0)
            } else if !prQueue.contains(p) {
                prQueue.append(p)
            }
        }
        guard prWorker == nil else { return }
        let gen = generation
        prWorker = Task { [weak self] in
            while true {
                guard let self, self.running, self.generation == gen else { return }
                guard !self.prQueue.isEmpty else {
                    self.prWorker = nil
                    return
                }
                let path = self.prQueue.removeFirst()
                guard let r = self.repos[path] else { continue }
                self.prLookups[path, default: 0] += 1
                let result = await self.pr.pullRequests(repo: path)
                guard self.alive(r), self.generation == gen else { continue }
                r.prs = result
                for i in r.entry.worktrees.indices {
                    r.entry.worktrees[i].pr = r.prLookup(branch: r.entry.worktrees[i].branch)
                }
                self.publish()
                self.detectPREvents(r)
                self.schedulePRs(r)
            }
        }
    }

    /// The repo's next periodic lookup: sooner while CI runs on an open PR of one of its checked-out branches.
    private func schedulePRs(_ r: Repo) {
        r.prTimer?.cancel()
        r.prTimer = nil
        // Queued again meanwhile (a push, refresh): that lookup's result schedules the next one.
        guard alive(r), !prQueue.contains(r.path) else { return }
        r.prTimerFast = r.hasPendingCI
        let wait = r.prTimerFast ? pendingPRInterval : prInterval
        let gen = generation
        r.prTimer = Task { [weak self, weak r] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, let r, self.alive(r), self.generation == gen else { return }
            r.prTimer = nil
            self.enqueuePRs([r.path])
        }
    }

    /// Reports PR events of the repo's checked-out branches (nothing when the last lookup failed). The
    /// baseline is saved before anything is reported, and only when it changed.
    private func detectPREvents(_ r: Repo) {
        let observed = r.checkedOutPRs
        guard !observed.isEmpty else { return }
        let (events, changed) = prEvents.observe(repoPath: r.path, repoName: r.entry.name, observed)
        if changed, let url = prSeenFile {
            let keep = Set(repos.values.flatMap { repo in
                repo.checkedOutPRs.map { PREventDetector.Key(repo: repo.path, branch: $0.branch, number: $0.pr.number) }
            })
            prEvents.prune(olderThan: 90 * 86_400, keep: keep)
            PRSeenFile.save(prEvents, to: url)
        }
        for e in events { onPREvent?(e) }
    }
}
