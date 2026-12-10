import Foundation
import Darwin
import Synchronization
import RexsideCore

/// Runs git with a prepared environment.
struct GitRunner: Sendable {
    let gitPath: String
    /// Inherited environment plus caller overrides, without variables that would redirect git.
    let baseEnvironment: [String: String]
    /// `baseEnvironment` plus git-only settings.
    let environment: [String: String]

    init(gitPath: String?, overrides: [String: String]) {
        var env = ProcessInfo.processInfo.environment
        for k in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_PREFIX", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY",
                  "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_NAMESPACE"] {
            env[k] = nil
        }
        env.merge(overrides) { $1 }
        baseEnvironment = env
        // Never prompt; never take optional locks (status must not rewrite .git/index: that would
        // retrigger our own file watcher and race with the agent's git commands).
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_PAGER"] = "cat"
        env.merge(overrides) { $1 }
        environment = env
        self.gitPath = gitPath ?? ProcessRunner.findExecutable("git", environment: env) ?? "/usr/bin/git"
    }

    @discardableResult
    func run(_ args: [String], in cwd: String, env extra: [String: String] = [:], input: Data? = nil,
             timeout: Duration = .seconds(120), check: Bool = true) async throws -> CommandOutput {
        guard Self.isDirectory(cwd) else { throw GitError.invalid(L("Folder doesn't exist: \(cwd)", zh: "目录不存在：\(cwd)")) }
        var env = environment
        env.merge(extra) { $1 }
        let out = try await ProcessRunner.run(gitPath, args, .init(cwd: cwd, environment: env, timeout: timeout, input: input))
        if check && out.status != 0 {
            throw GitError.commandFailed(command: Self.describe(args), status: out.status, message: out.message)
        }
        return out
    }

    /// stdout without the trailing newline.
    func text(_ args: [String], in cwd: String, env extra: [String: String] = [:], timeout: Duration = .seconds(120)) async throws -> String {
        try await run(args, in: cwd, env: extra, timeout: timeout).stdoutText.trimmingCharacters(in: .newlines)
    }

    /// True when git exits 0. Throws only when git can't run at all.
    func succeeds(_ args: [String], in cwd: String) async throws -> Bool {
        try await run(args, in: cwd, check: false).status == 0
    }

    static func describe(_ args: [String]) -> String {
        var words: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "-c" || args[i] == "-C" { i += 2; continue }
            words.append(args[i]); i += 1
            if words.count == 2 { break }
        }
        return (["git"] + words).joined(separator: " ")
    }

    static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

/// The git layer: every git command rexside runs. Stateless and Sendable.
public struct GitService: GitServicing {
    let git: GitRunner

    public init() {
        git = GitRunner(gitPath: nil, overrides: [:])
    }

    /// `environment` is merged over the inherited one for every git command and init script
    /// (tests isolate git config this way). `gitPath` nil finds git on PATH.
    public init(gitPath: String? = nil, environment: [String: String]) {
        git = GitRunner(gitPath: gitPath, overrides: environment)
    }

    // MARK: branches

    public func defaultBranch(repo: String) async throws -> String {
        let origin = try await git.run(["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"], in: repo, check: false)
        if origin.status == 0 {
            let name = origin.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("origin/"), name.count > 7 { return String(name.dropFirst(7)) }
        } else if origin.status != 1 {
            throw GitError.commandFailed(command: "git symbolic-ref", status: origin.status, message: origin.message)
        }
        for name in ["main", "master"] {
            if try await refExists("refs/heads/\(name)", in: repo) { return name }
        }
        for name in ["main", "master"] {
            if try await refExists("refs/remotes/origin/\(name)", in: repo) { return name }
        }
        let head = try await git.run(["symbolic-ref", "--quiet", "--short", "HEAD"], in: repo, check: false)
        let current = head.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        if head.status == 0, !current.isEmpty { return current }
        throw GitError.invalid(L("Can't find the default branch of \(repo)", zh: "找不到 \(repo) 的默认分支"))
    }

    /// The default base for new branches and comparisons: `origin/<default>` when it exists, else `<default>`.
    public func defaultBaseRef(repo: String) async throws -> String {
        let name = try await defaultBranch(repo: repo)
        if try await refExists("refs/remotes/origin/\(name)", in: repo) { return "origin/\(name)" }
        return name
    }

    /// nil = the default base. An explicit base is used as given, or `origin/<base>` when only that exists.
    func resolveBase(_ base: String?, in dir: String) async throws -> String? {
        guard let base, !base.isEmpty else {
            let ref = try await defaultBaseRef(repo: dir)
            return try await commitExists(ref, in: dir) ? ref : nil
        }
        if try await commitExists(base, in: dir) { return base }
        if !base.hasPrefix("origin/"), try await commitExists("origin/\(base)", in: dir) { return "origin/\(base)" }
        return nil
    }

    public func checkouts(repo: String) async throws -> [Checkout] {
        let out = try await git.run(["worktree", "list", "--porcelain", "-z"], in: repo)
        var result: [Checkout] = []
        for (i, r) in GitParsers.parseWorktreeList(out.stdout).enumerated() where !r.bare && !r.prunable {
            result.append(Checkout(path: r.path, branch: r.branch, head: r.head ?? "", isMain: i == 0))
        }
        let shas = Set(result.map(\.head).filter { !$0.isEmpty && $0.contains { $0 != "0" } })
        if !shas.isEmpty {
            let log = try await git.run(["log", "--no-walk=unsorted", "--format=%H%x00%ct%x00%s"] + shas.sorted(), in: repo, check: false)
            let info = GitParsers.parseCommitInfo(log.stdout)
            for i in result.indices {
                if let c = info[result[i].head] {
                    result[i].lastCommitAt = c.date
                    result[i].lastCommitSubject = c.subject
                }
            }
        }
        return result.sorted { a, b in
            if a.isMain != b.isMain { return a.isMain }
            let da = a.lastCommitAt ?? .distantPast, db = b.lastCommitAt ?? .distantPast
            return da != db ? da > db : a.path < b.path
        }
    }

    // MARK: status

    public func status(worktree: String, base: String?) async throws -> GitStatus {
        let out = try await git.run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], in: worktree)
        let st = GitParsers.parseStatusV2(out.stdout)
        let changes = st.entries.filter { $0.kind != .ignored }
        var s = GitStatus(branch: st.head, headShort: String((st.oid ?? "").prefix(7)), upstream: st.upstream,
                          ahead: st.ahead, behind: st.behind,
                          changedFiles: changes.count, conflicted: changes.filter { $0.kind == .unmerged }.count)
        if st.oid != nil, let ref = try? await resolveBase(base, in: worktree) {
            let c = try await git.run(["rev-list", "--left-right", "--count", "HEAD...\(ref)"], in: worktree, check: false)
            let n = c.stdoutText.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" }).compactMap { Int($0) }
            if c.status == 0, n.count == 2 {
                s.base = ref
                s.aheadOfBase = n[0]
                s.behindBase = n[1]
            }
        }
        return s
    }

    // MARK: helpers

    func refExists(_ ref: String, in dir: String) async throws -> Bool {
        try await git.succeeds(["show-ref", "--verify", "--quiet", ref], in: dir)
    }

    func commitExists(_ rev: String, in dir: String) async throws -> Bool {
        try await git.succeeds(["rev-parse", "--verify", "--quiet", "\(rev)^{commit}"], in: dir)
    }

    /// Paths `git check-ignore` reports as ignored, relative to `worktree` (used by the file watcher).
    func ignoredPaths(_ relative: [String], worktree: String) async throws -> Set<String> {
        guard !relative.isEmpty else { return [] }
        var input = Data()
        for p in relative { input.append(contentsOf: Array(p.utf8)); input.append(0) }
        let out = try await git.run(["check-ignore", "--stdin", "-z"], in: worktree, input: input, timeout: .seconds(30), check: false)
        guard out.status == 0 || out.status == 1 else {
            throw GitError.commandFailed(command: "git check-ignore", status: out.status, message: out.message)
        }
        return Set(GitParsers.splitNUL(out.stdout))
    }
}

enum Paths {
    static func standardize(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// True if `path` is `root` or inside it.
    static func isInside(_ path: String, _ root: String) -> Bool {
        let p = standardize(path), r = standardize(root)
        return p == r || p.hasPrefix(r.hasSuffix("/") ? r : r + "/")
    }

    /// The main checkout for a git common dir: `<repo>/.git` -> `<repo>`; a bare repo is itself.
    static func mainCheckout(commonDir: String) -> String {
        let c = standardize(commonDir)
        return c.hasSuffix("/.git") ? String(c.dropLast(5)) : c
    }

    /// The path with symlinks resolved (FSEvents reports real paths, e.g. /private/var/...).
    static func real(_ path: String) -> String {
        guard let r = realpath(path, nil) else { return standardize(path) }
        defer { free(r) }
        return String(cString: r)
    }
}
