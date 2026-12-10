import Foundation
import RexsideCore

/// Pull request and CI state through the GitHub CLI: `gh pr view <branch> --json ...` in the worktree.
public struct GHService: PRServicing {
    /// nil = find `gh` on PATH (and the usual Homebrew locations).
    let ghPath: String?
    let environment: [String: String]
    let timeout: Duration

    static let fields = "number,title,url,state,isDraft,reviewDecision,statusCheckRollup"

    /// `environment` is merged over the inherited one (tests pass the fake gh's scenario this way).
    public init(ghPath: String?, environment: [String: String] = [:], timeout: Duration = .seconds(30)) {
        self.ghPath = ghPath
        self.environment = environment
        self.timeout = timeout
    }

    /// What gh says when there can't be any PRs: none for the branch, no remotes at all, or no remote on a
    /// GitHub host ("none of the git remotes configured for this repository point to a known GitHub host").
    /// Not failures: nothing to show and nothing to retry sooner.
    static let noPRMessages = ["no pull requests found", "no git remotes found", "none of the git remotes"]

    static func lookupFailure(_ out: CommandOutput) -> PRLookup {
        let message = out.message
        let lower = message.lowercased()
        if noPRMessages.contains(where: { lower.contains($0) }) { return .noPullRequest }
        let first = message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return .failed(first.map { L("gh: \($0)", zh: "gh：\($0)") }
            ?? L("gh failed (exit code \(out.status))", zh: "gh 失败（退出码 \(out.status)）"))
    }

    // MARK: JSON

    private struct PR: Decodable {
        var number: Int
        var title: String
        var url: String
        var state: String
        var isDraft: Bool?
        var reviewDecision: String?
        var statusCheckRollup: [Check]?
        // `gh pr list` only:
        var headRefName: String?
        var updatedAt: String?
        var isCrossRepository: Bool?
        var headRepositoryOwner: Owner?
    }

    private struct Owner: Decodable {
        var login: String?
    }

    /// A CheckRun (status + conclusion) or a StatusContext (state).
    private struct Check: Decodable {
        var status: String?
        var conclusion: String?
        var state: String?
    }

    enum Outcome { case passed, failed, pending }

    static func parse(_ data: Data) throws -> PRStatus {
        status(of: try JSONDecoder().decode(PR.self, from: data))
    }

    private static func status(of pr: PR, updatedAt: Date = Date()) -> PRStatus {
        let state: PRStatus.State
        switch pr.state.uppercased() {
        case "MERGED": state = .merged
        case "CLOSED": state = .closed
        default: state = pr.isDraft == true ? .draft : .open
        }
        var passed = 0, failed = 0, pending = 0
        for c in pr.statusCheckRollup ?? [] {
            switch outcome(c) {
            case .passed: passed += 1
            case .failed: failed += 1
            case .pending: pending += 1
            }
        }
        let ci: CIState = failed > 0 ? .failure : pending > 0 ? .pending : passed > 0 ? .success : .none
        let review = pr.reviewDecision.flatMap { $0.isEmpty ? nil : $0 }
        return PRStatus(number: pr.number, title: pr.title, url: pr.url, state: state, ci: ci, checksPassed: passed,
                        checksFailed: failed, checksPending: pending, reviewDecision: review, updatedAt: updatedAt)
    }

    private static func outcome(_ c: Check) -> Outcome {
        if let s = c.state?.uppercased(), c.status == nil {
            // StatusContext
            switch s {
            case "SUCCESS": return .passed
            case "FAILURE", "ERROR": return .failed
            default: return .pending   // PENDING, EXPECTED
            }
        }
        // CheckRun: not completed yet -> pending; then by conclusion.
        guard (c.status ?? "COMPLETED").uppercased() == "COMPLETED" else { return .pending }
        switch (c.conclusion ?? "").uppercased() {
        case "SUCCESS", "NEUTRAL", "SKIPPED", "STALE": return .passed
        case "FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE": return .failed
        default: return .pending
        }
    }
}

// MARK: - all of a repo's PRs (the repo overview)

extension GHService {
    /// Every PR (merged and closed too), without checks: asking GitHub for the checks of 100 PRs of any
    /// state times out (HTTP 504 on a repo with 32 open PRs), and CI only matters while a PR is open.
    static let allListFields = "number,title,url,state,isDraft,headRefName,updatedAt,isCrossRepository,headRepositoryOwner"
    /// Open (and draft) PRs with their checks and review decision.
    static let openListFields = allListFields + ",statusCheckRollup,reviewDecision"

    /// The repo's PRs in two `gh pr list` calls, one after another: `--state open` with checks, then
    /// `--state all` without (the merged or closed PR of a branch that has no open one). Keyed by head
    /// branch: the open PR when there is one, else the most recently updated. PRs from forks are dropped
    /// when their owner is known and owns none of the repo's remotes (a stranger's `main` must not land on
    /// the main checkout); a fork the user pushes to (one of the remotes) is kept, and so is anything we
    /// can't tell. Either call failing fails the lookup (a partial answer would show finished PRs as
    /// "none"); no remote on GitHub is an empty list, not a failure.
    public func pullRequests(repo: String) async -> PRListLookup {
        var env = ProcessInfo.processInfo.environment
        env.merge(environment) { $1 }
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["NO_COLOR"] = "1"
        env["CLICOLOR"] = "0"
        let gh: String
        if let p = ghPath, !p.isEmpty {
            guard FileManager.default.isExecutableFile(atPath: p) else { return .failed(L("Can't find gh at \(p)", zh: "找不到 gh：\(p)")) }
            gh = p
        } else {
            guard let found = ProcessRunner.findExecutable("gh", environment: env) else { return .failed(L("Can't find the gh command", zh: "找不到 gh 命令")) }
            gh = found
        }
        guard GitRunner.isDirectory(repo) else { return .failed(L("Folder doesn't exist: \(repo)", zh: "目录不存在：\(repo)")) }
        let open: [ListedPR]
        switch await list(gh, env: env, repo: repo, state: "open", fields: Self.openListFields) {
        case .listed(let prs): open = prs
        case .none: return .found([:])
        case .failed(let m): return .failed(m)
        }
        let all: [ListedPR]
        switch await list(gh, env: env, repo: repo, state: "all", fields: Self.allListFields) {
        case .listed(let prs): all = prs
        case .none: return .found([:])
        case .failed(let m): return .failed(m)
        }
        return .found(Self.pick(Self.merge(open: open, all: all), remoteOwners: await remoteOwners(repo)))
    }

    private enum ListResult {
        case listed([ListedPR])
        /// gh says there can't be PRs here (no GitHub remote).
        case none
        case failed(String)
    }

    private func list(_ gh: String, env: [String: String], repo: String, state: String, fields: String) async -> ListResult {
        let out: CommandOutput
        do {
            out = try await ProcessRunner.run(gh, ["pr", "list", "--state", state, "--limit", "100", "--json", fields],
                                              .init(cwd: repo, environment: env, timeout: timeout))
        } catch {
            return .failed("\(error)")
        }
        guard out.status == 0 else {
            if case .failed(let m) = Self.lookupFailure(out) { return .failed(m) }
            return .none
        }
        do {
            return .listed(try Self.parseList(out.stdout))
        } catch {
            return .failed(L("Couldn't parse gh's output: \(error.localizedDescription)", zh: "看不懂 gh 的输出：\(error.localizedDescription)"))
        }
    }

    /// The open PRs (with checks) plus everything else the full list has. A PR in both keeps its open-call
    /// version; one only the full list has (opened between the two calls, or past the 100 open ones) comes
    /// without checks.
    static func merge(open: [ListedPR], all: [ListedPR]) -> [ListedPR] {
        let numbers = Set(open.map(\.status.number))
        return open + all.filter { !numbers.contains($0.status.number) }
    }

    struct ListedPR: Sendable {
        var head: String
        var status: PRStatus
        var updatedAt: Date?
        var isCrossRepository: Bool
        var headOwner: String?
    }

    static func parseList(_ data: Data) throws -> [ListedPR] {
        try JSONDecoder().decode([PR].self, from: data).compactMap { pr in
            guard let head = pr.headRefName, !head.isEmpty else { return nil }
            let updated = pr.updatedAt.flatMap { try? Date($0, strategy: .iso8601) }
            return ListedPR(head: head, status: status(of: pr, updatedAt: updated ?? Date()), updatedAt: updated,
                            isCrossRepository: pr.isCrossRepository ?? false,
                            headOwner: pr.headRepositoryOwner?.login.flatMap { $0.isEmpty ? nil : $0.lowercased() })
        }
    }

    /// One PR per head branch: open (or draft) beats merged/closed, then the most recently updated, then
    /// the higher number.
    static func pick(_ prs: [ListedPR], remoteOwners: Set<String>) -> [String: PRStatus] {
        func isOpen(_ p: ListedPR) -> Bool { p.status.state == .open || p.status.state == .draft }
        func better(_ a: ListedPR, _ b: ListedPR) -> Bool {
            if isOpen(a) != isOpen(b) { return isOpen(a) }
            let da = a.updatedAt ?? .distantPast, db = b.updatedAt ?? .distantPast
            return da != db ? da > db : a.status.number > b.status.number
        }
        var best: [String: ListedPR] = [:]
        for p in prs {
            if p.isCrossRepository, !remoteOwners.isEmpty, let owner = p.headOwner, !remoteOwners.contains(owner) { continue }
            if let current = best[p.head], !better(p, current) { continue }
            best[p.head] = p
        }
        return best.mapValues(\.status)
    }

    /// Owners of the repo's remotes (`owner` in host/owner/name URLs), lowercased. Empty when unknown.
    func remoteOwners(_ repo: String) async -> Set<String> {
        let runner = GitRunner(gitPath: nil, overrides: environment)
        guard let out = try? await runner.run(["config", "--local", "--get-regexp", #"^remote\..*\.(url|pushurl)$"#],
                                              in: repo, timeout: .seconds(10), check: false), out.status == 0 else { return [] }
        var owners: Set<String> = []
        for line in out.stdoutText.split(separator: "\n") {
            guard let space = line.firstIndex(of: " ") else { continue }
            let url = line[line.index(after: space)...].trimmingCharacters(in: .whitespaces)
            if let o = Self.owner(ofRemoteURL: url) { owners.insert(o) }
        }
        return owners
    }

    /// `https://host/owner/name(.git)`, `ssh://git@host/owner/name`, `git@host:owner/name` -> `owner`;
    /// local paths and file:// URLs -> nil.
    static func owner(ofRemoteURL url: String) -> String? {
        let path: Substring
        if let r = url.range(of: "://") {
            guard url[..<r.lowerBound].lowercased() != "file" else { return nil }
            let rest = url[r.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            path = rest[rest.index(after: slash)...]
        } else if let colon = url.firstIndex(of: ":"), !url[..<colon].contains("/") {
            path = url[url.index(after: colon)...]
        } else {
            return nil
        }
        let parts = path.split(separator: "/").filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        return parts[parts.count - 2].lowercased()
    }
}
