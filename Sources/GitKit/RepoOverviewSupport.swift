import Foundation
import RexsideCore

/// Git reads the repo overview needs beyond `GitServicing`. `GitService` provides them; with any other
/// `GitServicing` no source directory resolves to a repository and every file change counts.
protocol OverviewGitReading: Sendable {
    /// The main checkout of the repository containing `directory`; nil when it's in none (or the
    /// directory is gone, or it's inside a `.git` directory).
    func repository(containing directory: String) async throws -> String?
    /// Paths `git check-ignore` reports as ignored, relative to `worktree`.
    func ignoredPaths(_ relative: [String], worktree: String) async throws -> Set<String>
}

extension GitService: OverviewGitReading {
    func repository(containing directory: String) async throws -> String? {
        guard GitRunner.isDirectory(directory) else { return nil }
        let out = try await git.run(["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-common-dir"],
                                    in: directory, check: false)
        guard out.status == 0 else { return nil }
        let lines = out.stdoutText.split(separator: "\n").map(String.init)
        guard lines.count == 2 else { return nil }
        let common = Paths.standardize(lines[1])
        // The usual layout: <main checkout>/.git.
        if (common as NSString).lastPathComponent == ".git" { return (common as NSString).deletingLastPathComponent }
        // A separate git dir or a submodule: the first `worktree list` entry is the main worktree.
        let list = try await git.run(["worktree", "list", "--porcelain", "-z"], in: directory, check: false)
        if list.status == 0, let first = GitParsers.parseWorktreeList(list.stdout).first {
            return first.bare ? common : Paths.standardize(first.path)
        }
        return Paths.standardize(lines[0])
    }
}

/// What a change inside a repository's git common dir means for the overview (file-level events).
enum GitDirChange: Equatable, Sendable {
    case irrelevant
    /// The common dir itself changed or events were dropped: re-read everything.
    case everything
    /// Worktrees were added, removed, moved or (un)locked: re-list.
    case worktreeList
    /// A checkout's HEAD changed (nil = the main checkout; else its `worktrees/<name>` admin dir).
    case head(String?)
    /// A checkout's index (or its submodules' git dirs) changed.
    case status(String?)
    /// A branch ref moved: `refs/heads/<name>` (local) or `refs/remotes/<name>`; "" = all of them.
    case ref(remote: Bool, String)
    /// packed-refs: any ref may have moved.
    case allRefs
    /// config or info/ (upstreams, ignore rules): every checkout's status may differ.
    case allStatus

    /// `relative` is the path inside the common dir ("" for the common dir itself).
    static func classify(_ relative: String) -> GitDirChange {
        if relative.isEmpty { return .everything }
        let parts = relative.split(separator: "/").map(String.init)
        guard let first = parts.first, let last = parts.last else { return .everything }
        // Lock files come and go around every write; the renamed result has its own event.
        if last.hasSuffix(".lock") { return .irrelevant }
        if first != "refs", parts.contains("objects") || parts.contains("logs") || parts.contains("lfs") { return .irrelevant }
        switch first {
        case "HEAD": return parts.count == 1 ? .head(nil) : .irrelevant
        case "index": return parts.count == 1 ? .status(nil) : .irrelevant
        case "packed-refs": return parts.count == 1 ? .allRefs : .irrelevant
        case "config": return parts.count == 1 ? .allStatus : .irrelevant
        case "info": return .allStatus
        case "modules": return .status(nil)
        case "refs":
            guard parts.count >= 2 else { return .allRefs }
            let name = parts.dropFirst(2).joined(separator: "/")
            switch parts[1] {
            case "heads": return .ref(remote: false, name)
            case "remotes": return .ref(remote: true, name)
            default: return .irrelevant   // tags, notes, stash: no effect on status
            }
        case "worktrees":
            guard parts.count >= 3 else { return .worktreeList }
            let name = parts[1]
            switch parts[2] {
            case "HEAD": return parts.count == 3 ? .head(name) : .irrelevant
            case "index": return parts.count == 3 ? .status(name) : .irrelevant
            case "gitdir", "locked", "commondir": return parts.count == 3 ? .worktreeList : .irrelevant
            case "modules": return .status(name)
            default: return .irrelevant   // COMMIT_EDITMSG, ORIG_HEAD, FETCH_HEAD, rebase state...
            }
        default:
            // Unknown names (fsmonitor cookies, gc.pid, hooks, FETCH_HEAD...) never trigger work.
            return .irrelevant
        }
    }
}

/// Bounds how many operations run at once (each runs its git commands one after another, so this
/// bounds the git processes). `close()` releases every waiter with `false`.
@MainActor
final class AsyncLimiter {
    let limit: Int
    private(set) var active = 0
    private(set) var peak = 0
    private var waiters: [CheckedContinuation<Bool, Never>] = []
    private var closed = false

    init(limit: Int) { self.limit = max(1, limit) }

    func acquire() async -> Bool {
        if closed { return false }
        if active < limit {
            active += 1
            peak = max(peak, active)
            return true
        }
        return await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if !closed, !waiters.isEmpty {
            waiters.removeFirst().resume(returning: true)   // the slot passes straight on
        } else {
            active = max(0, active - 1)
        }
    }

    func close() {
        closed = true
        let w = waiters
        waiters = []
        for c in w { c.resume(returning: false) }
    }
}

/// Runs `action` on request, coalescing requests: one run at a time (a request during a run queues
/// exactly one more), runs at least `gap` apart unless a request is `immediate`.
@MainActor
final class Coalescer {
    private let gap: Duration
    private let action: @MainActor () async -> Void
    private var running = false
    private var pending = false
    private var scheduled: Task<Void, Never>?
    private var last: ContinuousClock.Instant?
    private var stopped = false

    init(gap: Duration, action: @escaping @MainActor () async -> Void) {
        self.gap = gap
        self.action = action
    }

    func request(immediate: Bool = false) {
        guard !stopped else { return }
        if running {
            pending = true
            return
        }
        if immediate {
            scheduled?.cancel()
            scheduled = nil
        } else if scheduled != nil {
            return
        }
        var delay = Duration.zero
        if !immediate, let last {
            let since = ContinuousClock.now - last
            if since < gap { delay = gap - since }
        }
        scheduled = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, !self.stopped else { return }
            self.scheduled = nil
            await self.fire()
        }
    }

    private func fire() async {
        running = true
        await action()
        last = .now
        running = false
        if pending, !stopped {
            pending = false
            request()
        }
    }

    func stop() {
        stopped = true
        pending = false
        scheduled?.cancel()
        scheduled = nil
    }
}

enum OverviewPaths {
    /// The path with symlinks resolved (FSEvents reports real paths, e.g. /private/var/...).
    static func real(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return Paths.standardize(path) }
        defer { free(r) }
        return String(cString: r)
    }

    /// The checkout's git dir and the repository's common dir, read from `.git` without running git.
    /// A bare repository (or a git dir given directly) is its own common dir.
    static func gitDirs(worktree: String) -> (gitDir: String, commonDir: String)? {
        let dotGit = (worktree as NSString).appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit, isDirectory: &isDir) else {
            let fm = FileManager.default
            if fm.fileExists(atPath: (worktree as NSString).appendingPathComponent("HEAD")),
               GitRunner.isDirectory((worktree as NSString).appendingPathComponent("objects")) {
                return (worktree, worktree)
            }
            return nil
        }
        if isDir.boolValue { return (dotGit, dotGit) }
        guard let text = try? String(contentsOfFile: dotGit, encoding: .utf8),
              let line = text.split(separator: "\n").first(where: { $0.hasPrefix("gitdir:") }) else { return nil }
        var gitDir = line.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
        if !gitDir.hasPrefix("/") { gitDir = (worktree as NSString).appendingPathComponent(gitDir) }
        gitDir = Paths.standardize(gitDir)
        var common = gitDir
        if let c = try? String(contentsOfFile: (gitDir as NSString).appendingPathComponent("commondir"), encoding: .utf8) {
            let t = c.trimmingCharacters(in: .whitespacesAndNewlines)
            common = Paths.standardize(t.hasPrefix("/") ? t : (gitDir as NSString).appendingPathComponent(t))
        }
        return (gitDir, common)
    }

    /// The paths without those inside another one of them.
    static func roots(_ paths: [String]) -> [String] {
        let sorted = Set(paths).sorted { $0.count < $1.count }
        var out: [String] = []
        for p in sorted where !out.contains(where: { p == $0 || p.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) {
            out.append(p)
        }
        return out.sorted()
    }
}
