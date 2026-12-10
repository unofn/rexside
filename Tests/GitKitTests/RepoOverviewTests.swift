import Foundation
import Testing
@testable import GitKit
import RexsideCore

/// A linked worktree on a new branch from origin/main, without an upstream (like rexside creates them).
private func addWorktree(_ sb: Sandbox, repo: String, path: String, branch: String, from start: String = "origin/main") async throws {
    try await sb.git(["worktree", "add", "-q", "--no-track", "-b", branch, path, start], in: repo)
}

private func noPRs() -> GHService {
    GHService(ghPath: TestEnv.fakeGH, environment: TestEnv.gitEnvironment.merging(["FAKE_GH_SCENARIO": "none"]) { $1 })
}

@MainActor
private func makeMonitor(_ store: RepoOverviewStore, pr: GHService = noPRs()) -> RepoOverviewMonitor {
    let m = RepoOverviewMonitor(git: TestEnv.gitService(), pr: pr, store: store)
    m.minRefreshGap = .milliseconds(200)
    return m
}

extension RepoOverviewStore {
    var allStatusesRead: Bool {
        !repos.isEmpty && repos.allSatisfy { r in !r.worktrees.isEmpty && r.worktrees.allSatisfy { $0.status != nil } }
    }
}

@Suite struct GitDirChangeTests {
    @Test func classifiesCommonDirPaths() {
        typealias C = GitDirChange
        #expect(C.classify("") == .everything)
        #expect(C.classify("HEAD") == .head(nil))
        #expect(C.classify("index") == .status(nil))
        #expect(C.classify("index.lock") == .irrelevant)
        #expect(C.classify("packed-refs") == .allRefs)
        #expect(C.classify("config") == .allStatus)
        #expect(C.classify("info/exclude") == .allStatus)
        #expect(C.classify("refs") == .allRefs)
        #expect(C.classify("refs/heads") == .ref(remote: false, ""))
        #expect(C.classify("refs/heads/feat/x") == .ref(remote: false, "feat/x"))
        #expect(C.classify("refs/heads/feat/x.lock") == .irrelevant)
        #expect(C.classify("refs/remotes/origin/main") == .ref(remote: true, "origin/main"))
        #expect(C.classify("refs/heads/logs") == .ref(remote: false, "logs"))
        #expect(C.classify("refs/tags/v1") == .irrelevant)
        #expect(C.classify("refs/stash") == .irrelevant)
        #expect(C.classify("objects/ab/cdef") == .irrelevant)
        #expect(C.classify("logs/HEAD") == .irrelevant)
        #expect(C.classify("lfs/tmp/x") == .irrelevant)
        #expect(C.classify("worktrees") == .worktreeList)
        #expect(C.classify("worktrees/feat-x") == .worktreeList)
        #expect(C.classify("worktrees/feat-x/HEAD") == .head("feat-x"))
        #expect(C.classify("worktrees/feat-x/index") == .status("feat-x"))
        #expect(C.classify("worktrees/feat-x/gitdir") == .worktreeList)
        #expect(C.classify("worktrees/feat-x/locked") == .worktreeList)
        #expect(C.classify("worktrees/feat-x/COMMIT_EDITMSG") == .irrelevant)
        #expect(C.classify("worktrees/feat-x/logs/HEAD") == .irrelevant)
        #expect(C.classify("worktrees/feat-x/modules/lib/index") == .status("feat-x"))
        #expect(C.classify("modules/lib/HEAD") == .status(nil))
        #expect(C.classify("modules/lib/objects/ab/cd") == .irrelevant)
        // Our own reads must not cause work: fsmonitor cookies and other unknown names are ignored.
        #expect(C.classify("fsmonitor--daemon/cookies/1-2") == .irrelevant)
        #expect(C.classify("FETCH_HEAD") == .irrelevant)
        #expect(C.classify("ORIG_HEAD") == .irrelevant)
        #expect(C.classify("gc.pid") == .irrelevant)
    }
}

/// `GHService.pullRequests` against scripts/fake-gh (fixed JSON, never the network).
@Suite struct GHPullRequestListTests {
    private func list(_ env: [String: String], in dir: String) async -> PRListLookup {
        await GHService(ghPath: TestEnv.fakeGH, environment: TestEnv.gitEnvironment.merging(env) { $1 }).pullRequests(repo: dir)
    }

    @Test func listsByHeadBranchPreferringOpenThenRecent() async throws {
        let sb = try Sandbox()
        let fixture = sb.path("fixture.txt")
        try sb.write(fixture, """
            feat/a merged 2026-11-03T00:00:00Z
            feat/a draft 2026-10-01T00:00:00Z
            feat/b closed 2026-11-01T00:00:00Z
            feat/b merged 2026-11-04T08:30:00Z
            feat/c none

            """)
        guard case .found(let map) = await list(["FAKE_GH_FIXTURE": fixture], in: sb.dir) else {
            Issue.record("expected a list"); return
        }
        #expect(Set(map.keys) == ["feat/a", "feat/b"])
        #expect(map["feat/a"]?.number == 46 && map["feat/a"]?.state == .draft && map["feat/a"]?.ci == .pending)
        #expect(map["feat/b"]?.number == 47 && map["feat/b"]?.state == .merged)
        // updatedAt is GitHub's, so two identical polls compare equal.
        #expect(map["feat/b"]?.updatedAt == (try Date("2026-11-04T08:30:00Z", strategy: .iso8601)))
        #expect(map["feat/b"]?.url == "https://github.invalid/rexside/demo/pull/47")
    }

    @Test func emptyListAndFailures() async throws {
        let sb = try Sandbox()
        let empty = sb.path("empty.txt")
        try sb.write(empty, "feat/x none\n")
        #expect(await list(["FAKE_GH_FIXTURE": empty], in: sb.dir) == .found([:]))
        guard case .failed(let unauth) = await list(["FAKE_GH_SCENARIO": "unauth"], in: sb.dir) else { Issue.record("unauth"); return }
        #expect(unauth.contains("gh auth login"))
        guard case .failed(let net) = await list(["FAKE_GH_SCENARIO": "error"], in: sb.dir) else { Issue.record("error"); return }
        #expect(net.contains("error connecting"))
        let missing = await GHService(ghPath: sb.path("no-such-gh")).pullRequests(repo: sb.dir)
        guard case .failed(let m) = missing else { Issue.record("missing gh"); return }
        #expect(m.contains("Can't find gh"))
        guard case .failed(let gone) = await list([:], in: sb.path("nope")) else { Issue.record("missing dir"); return }
        #expect(gone.contains("doesn't exist"))
    }

    @Test func checksComeOnlyWithOpenPRs() async throws {
        let sb = try Sandbox()
        let fixture = sb.path("fixture.txt")
        try sb.write(fixture, "feat/a open-failing\nfeat/b merged\nfeat/c closed\n")
        let log = sb.path("gh.log")
        guard case .found(let map) = await list(["FAKE_GH_FIXTURE": fixture, "FAKE_GH_LOG": log], in: sb.dir) else {
            Issue.record("expected a list"); return
        }
        #expect(map["feat/a"]?.state == .open && map["feat/a"]?.ci == .failure && map["feat/a"]?.checksFailed == 1)
        #expect(map["feat/a"]?.reviewDecision == "CHANGES_REQUESTED")
        // Finished PRs come from the light query: no checks asked for, none shown.
        #expect(map["feat/b"]?.state == .merged && map["feat/b"]?.ci == CIState.none && map["feat/b"]?.checksPassed == 0)
        #expect(map["feat/c"]?.state == .closed)
        let calls = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n")
        #expect(calls.count == 2)
        #expect(calls.last?.contains("--state all") == true && calls.last?.contains("statusCheckRollup") == false)
    }

    @Test func eitherCallFailingFailsTheLookup() async throws {
        let sb = try Sandbox()
        let fixture = sb.path("fixture.txt")
        try sb.write(fixture, "feat/a open-passing\nfeat/b merged\n")
        // The open PRs came back but the full list timed out: no partial answer (feat/b would read "no PR").
        guard case .failed(let m) = await list(["FAKE_GH_FIXTURE": fixture, "FAKE_GH_FAIL_STATE": "all"], in: sb.dir) else {
            Issue.record("expected a failure"); return
        }
        #expect(m.contains("504"))
        // The open call failing doesn't make the second call.
        let log = sb.path("gh.log")
        guard case .failed = await list(["FAKE_GH_FIXTURE": fixture, "FAKE_GH_FAIL_STATE": "open", "FAKE_GH_LOG": log], in: sb.dir) else {
            Issue.record("expected a failure"); return
        }
        #expect(try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n").count == 1)
    }

    @Test func noGitHubRemoteMeansNoPRsNotAFailure() async throws {
        let sb = try Sandbox()
        #expect(await list(["FAKE_GH_SCENARIO": "noremote"], in: sb.dir) == .found([:]))
        #expect(await list(["FAKE_GH_SCENARIO": "nogithub"], in: sb.dir) == .found([:]))
    }

    @Test func theOpenCallWinsForPRsInBothLists() {
        func listed(_ n: Int, _ state: PRStatus.State, _ ci: CIState) -> GHService.ListedPR {
            GHService.ListedPR(head: "feat/\(n)", status: PRStatus(number: n, title: "", url: "", state: state, ci: ci),
                               updatedAt: nil, isCrossRepository: false, headOwner: nil)
        }
        let open = [listed(1, .open, .failure)]
        // #1 again without checks; #2 opened between the two calls; #3 merged.
        let all = [listed(1, .open, .none), listed(2, .open, .none), listed(3, .merged, .none)]
        let merged = GHService.merge(open: open, all: all)
        #expect(merged.map(\.status.number) == [1, 2, 3])
        #expect(merged.first?.status.ci == .failure)
    }

    @Test func forkPRsAreKeptOnlyFromOwnersOfTheRemotes() throws {
        func pr(_ head: String, _ number: Int, cross: Bool, owner: String?) -> GHService.ListedPR {
            .init(head: head, status: PRStatus(number: number, title: "t", url: "u", state: .open, ci: .none),
                  updatedAt: nil, isCrossRepository: cross, headOwner: owner)
        }
        let prs = [pr("main", 1, cross: true, owner: "stranger"),
                   pr("feat/mine", 2, cross: true, owner: "me"),
                   pr("feat/local", 3, cross: false, owner: "org"),
                   pr("feat/unknown", 4, cross: true, owner: nil)]
        let picked = GHService.pick(prs, remoteOwners: ["me", "org"])
        #expect(Set(picked.keys) == ["feat/mine", "feat/local", "feat/unknown"])
        // Without known remote owners nothing is dropped (fail open).
        #expect(GHService.pick(prs, remoteOwners: []).count == 4)
        // Same state and date: the higher number wins.
        #expect(GHService.pick([pr("x", 5, cross: false, owner: nil), pr("x", 9, cross: false, owner: nil)],
                               remoteOwners: [])["x"]?.number == 9)
    }

    @Test func remoteOwnersFromURLs() async throws {
        #expect(GHService.owner(ofRemoteURL: "https://github.com/Owner/repo.git") == "owner")
        #expect(GHService.owner(ofRemoteURL: "https://github.com/owner/repo") == "owner")
        #expect(GHService.owner(ofRemoteURL: "ssh://git@github.com/owner/repo.git") == "owner")
        #expect(GHService.owner(ofRemoteURL: "git@github.com:owner/repo.git") == "owner")
        #expect(GHService.owner(ofRemoteURL: "file:///tmp/x/origin.git") == nil)
        #expect(GHService.owner(ofRemoteURL: "/Users/me/src/origin.git") == nil)
        #expect(GHService.owner(ofRemoteURL: "https://github.com/") == nil)

        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        try await sb.git("remote", "add", "fork", "git@github.invalid:Me/demo.git", in: r.path)
        try await sb.git("remote", "set-url", "--push", "fork", "https://github.invalid/pusher/demo.git", in: r.path)
        let gh = GHService(ghPath: TestEnv.fakeGH, environment: TestEnv.gitEnvironment)
        #expect(await gh.remoteOwners(r.path) == ["me", "pusher"])   // origin is a local path: no owner
    }
}

@Suite struct RepositoryResolutionTests {
    @Test func directoriesResolveToTheMainCheckout() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let wt = sb.path("worktrees/repo/feat-x")
        try await addWorktree(sb, repo: r.path, path: wt, branch: "feat/x")
        try FileManager.default.createDirectory(atPath: r.path + "/src/deep", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: wt + "/sub", withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: sb.path("plain"), withIntermediateDirectories: true)
        let git = TestEnv.gitService()
        #expect(try await git.repository(containing: r.path) == r.path)
        #expect(try await git.repository(containing: r.path + "/src/deep") == r.path)
        #expect(try await git.repository(containing: wt) == r.path)
        #expect(try await git.repository(containing: wt + "/sub") == r.path)
        #expect(try await git.repository(containing: sb.path("plain")) == nil)
        #expect(try await git.repository(containing: sb.path("missing")) == nil)
        #expect(try await git.repository(containing: r.path + "/.git") == nil)
    }
}

@MainActor
@Suite(.serialized) struct RepoOverviewMonitorTests {
    @Test func reposComeFromSourceDirectoriesSortedByName() async throws {
        let sb = try Sandbox()
        let zeta = try await sb.makeRepo(name: "zeta")
        let alpha = try await sb.makeRepo(name: "alpha")
        let wt = sb.path("worktrees/zeta/feat-x")
        try await addWorktree(sb, repo: zeta.path, path: wt, branch: "feat/x")
        try FileManager.default.createDirectory(atPath: zeta.path + "/src", withIntermediateDirectories: true)
        let plain = sb.path("plain")
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)

        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        // A subdirectory, a linked worktree (same repo), another repo with a trailing slash, a directory
        // outside any repo and one that doesn't exist.
        monitor.setSources([zeta.path + "/src", wt, alpha.path + "/", plain, sb.path("missing")])
        monitor.start()
        defer { monitor.stop() }

        #expect(await eventually { store.repos.map(\.name) == ["alpha", "zeta"] && store.allStatusesRead })
        #expect(store.repos.map(\.path) == [alpha.path, zeta.path])
        #expect(store.repos[1].worktrees.map(\.path) == [zeta.path, wt])
        #expect(store.repos.allSatisfy { $0.error == nil && $0.defaultBranch == "main" })
        #expect(store.worktree(at: wt)?.branch == "feat/x")

        // A repo goes when its last source directory does; the other stays as it was.
        monitor.setSources([wt, plain])
        #expect(await eventually { store.repos.map(\.name) == ["zeta"] })
        #expect(store.repos[0].worktrees.count == 2 && store.repos[0].worktrees.allSatisfy { $0.status != nil })
        monitor.setSources([plain])
        #expect(await eventually { store.repos.isEmpty })
        // And comes back.
        monitor.setSources([alpha.path])
        #expect(await eventually { store.repos.map(\.name) == ["alpha"] && store.allStatusesRead })
    }

    @Test func listsCheckoutsMainFirstWithStatusAndBase() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let old = sb.path("worktrees/repo/old")
        let new = sb.path("worktrees/repo/new")
        try await addWorktree(sb, repo: r.path, path: old, branch: "feat/old")
        try sb.write(old + "/old.txt", "old\n")
        try await sb.commit("old work", in: old, day: 2)
        try await addWorktree(sb, repo: r.path, path: new, branch: "feat/new")
        try sb.write(new + "/new.txt", "new\n")
        try await sb.commit("new work", in: new, day: 5)
        try sb.write(new + "/uncommitted.txt", "wip\n")
        try sb.write(r.path + "/local.txt", "local\n")
        try await sb.commit("unpushed on main", in: r.path, day: 3)

        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead })

        let repo = try #require(store.repos.first)
        #expect(repo.name == "repo" && repo.defaultBranch == "main")
        // Main first, then the most recent commit.
        #expect(repo.worktrees.map(\.path) == [r.path, new, old])
        #expect(repo.worktrees.map(\.isMain) == [true, false, false])
        #expect(repo.worktrees.map(\.branch) == ["main", "feat/new", "feat/old"])
        #expect(repo.worktrees[1].lastCommitAt! > repo.worktrees[2].lastCommitAt!)

        // Main: ahead of its upstream; no base (it is the base).
        let main = try #require(repo.worktrees[0].status)
        #expect(main.upstream == "origin/main" && main.ahead == 1 && main.behind == 0)
        #expect(main.base == nil && main.aheadOfBase == 0 && main.changedFiles == 0)
        // Linked worktrees: no upstream, compared with origin/main.
        let n = try #require(repo.worktrees[1].status)
        #expect(n.upstream == nil && n.base == "origin/main" && n.aheadOfBase == 1 && n.behindBase == 0 && n.changedFiles == 1)
        let o = try #require(repo.worktrees[2].status)
        #expect(o.base == "origin/main" && o.aheadOfBase == 1 && o.changedFiles == 0)
        // The PR lookup (two gh calls) may finish after the statuses.
        #expect(await eventually { store.repos.first?.worktrees.allSatisfy { $0.pr == .noPullRequest } == true })

        // The main checkout on another branch gets a base, and the switch shows up by itself.
        try await sb.git("checkout", "-q", "-b", "side", in: r.path)
        #expect(await eventually {
            let m = store.worktree(at: r.path)
            return m?.branch == "side" && m?.status?.branch == "side" && m?.status?.base == "origin/main"
                && m?.status?.aheadOfBase == 1
        })
    }

    @Test func withoutARemoteTheBaseIsTheDefaultBranch() async throws {
        let sb = try Sandbox()
        let repo = sb.path("local")
        try await sb.git("init", "-q", "-b", "main", repo, in: sb.dir)
        try sb.write(repo + "/a.txt", "a\n")
        try await sb.commit("init", in: repo, day: 1)
        let wt = sb.path("worktrees/local/feat-y")
        try await addWorktree(sb, repo: repo, path: wt, branch: "feat/y", from: "main")
        try sb.write(wt + "/b.txt", "b\n")
        try await sb.commit("y", in: wt, day: 2)

        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.setSources([wt])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead })
        let main = try #require(store.worktree(at: repo)?.status)
        #expect(main.upstream == nil && main.base == nil)
        let y = try #require(store.worktree(at: wt)?.status)
        #expect(y.base == "main" && y.aheadOfBase == 1 && y.behindBase == 0)

        // A commit on main moves the base: the worktree comparing with it refreshes.
        try sb.write(repo + "/c.txt", "c\n")
        try await sb.commit("main moves", in: repo, day: 3)
        #expect(await eventually { store.worktree(at: wt)?.status?.behindBase == 1 })
    }

    @Test func aFileEditRefreshesOnlyThatWorktree() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let a = sb.path("worktrees/repo/a")
        let b = sb.path("worktrees/repo/b")
        try await addWorktree(sb, repo: r.path, path: a, branch: "feat/a")
        try await addWorktree(sb, repo: r.path, path: b, branch: "feat/b")
        try sb.write(b + "/b.txt", "b\n")
        try await sb.commit("b work", in: b, day: 2)

        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead && monitor.isWatching(repo: r.path) })
        #expect(store.repos.first?.worktrees.map(\.path) == [r.path, b, a])
        try await Task.sleep(for: .milliseconds(1500))   // let setup events settle

        let before = monitor.statusReads
        let listed = monitor.listings[r.path]
        try sb.write(a + "/src/new.swift", "let x = 1\n")
        #expect(await eventually { store.worktree(at: a)?.status?.changedFiles == 1 })
        try await Task.sleep(for: .milliseconds(1500))
        #expect(monitor.statusReads[a]! > before[a]!)
        #expect(monitor.statusReads[b] == before[b])
        #expect(monitor.statusReads[r.path] == before[r.path])
        #expect(monitor.listings[r.path] == listed)

        // Writes in a directory git ignores don't count. (Creating it changes the worktree root, which
        // does; let that settle first.)
        try FileManager.default.createDirectory(atPath: a + "/build/out", withIntermediateDirectories: true)
        try await Task.sleep(for: .milliseconds(1500))
        let settled = monitor.statusReads
        try sb.write(a + "/build/out/a.o", "obj\n")
        try sb.write(a + "/build/out/b.o", "obj\n")
        try await Task.sleep(for: .milliseconds(1500))
        #expect(monitor.statusReads == settled)

        // Staging changes only the worktree's index (in the common dir's worktrees/<name>/): that checkout
        // is read again, the others aren't.
        try await sb.git("add", "src/new.swift", in: a)
        #expect(await eventually { (monitor.statusReads[a] ?? 0) > (settled[a] ?? 0) })
        try await Task.sleep(for: .milliseconds(1000))
        #expect(monitor.statusReads[b] == settled[b] && monitor.statusReads[r.path] == settled[r.path])

        // A commit in one worktree (its index and its branch ref) refreshes it and re-lists (new head,
        // new order); the others aren't touched.
        let listedBeforeCommit = monitor.listings[r.path] ?? 0
        try await sb.commit("a work", in: a, day: 4)
        #expect(await eventually {
            let s = store.worktree(at: a)?.status
            return s?.changedFiles == 0 && s?.aheadOfBase == 1 && store.repos.first?.worktrees.map(\.path) == [r.path, a, b]
        })
        try await Task.sleep(for: .milliseconds(1500))
        #expect(monitor.statusReads[b] == settled[b])
        #expect(monitor.statusReads[r.path] == settled[r.path])
        #expect((monitor.listings[r.path] ?? 0) > listedBeforeCommit)
        let head = try await sb.git("rev-parse", "HEAD", in: a)
        #expect(store.worktree(at: a)?.head == head)
    }

    @Test func addedAndRemovedWorktreesShowUp() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        try sb.write(r.path + "/.gitignore", "build/\n*.log\n.trees/\n")
        try await sb.commit("ignore nested worktrees", in: r.path, day: 2)

        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead && monitor.isWatching(repo: r.path) })

        let wt = sb.path("worktrees/repo/feat-new")
        try await addWorktree(sb, repo: r.path, path: wt, branch: "feat/new")
        #expect(await eventually {
            store.repos.first?.worktrees.count == 2 && store.worktree(at: wt)?.status?.branch == "feat/new"
        })

        // A worktree nested inside the main checkout: its edits are its own.
        let nested = r.path + "/.trees/nested"
        try await addWorktree(sb, repo: r.path, path: nested, branch: "feat/nested")
        #expect(await eventually { store.repos.first?.worktrees.count == 3 && store.worktree(at: nested)?.status != nil })
        try await Task.sleep(for: .milliseconds(1500))
        let before = monitor.statusReads
        try sb.write(nested + "/n.txt", "n\n")
        #expect(await eventually { store.worktree(at: nested)?.status?.changedFiles == 1 })
        try await Task.sleep(for: .milliseconds(1000))
        #expect(monitor.statusReads[r.path] == before[r.path])
        #expect(monitor.statusReads[wt] == before[wt])

        try await sb.git("worktree", "remove", wt, in: r.path)
        #expect(await eventually { store.repos.first?.worktrees.map(\.path) == [r.path, nested] })
        try await sb.git("worktree", "remove", "--force", nested, in: r.path)
        #expect(await eventually { store.repos.first?.worktrees.map(\.path) == [r.path] })
        #expect(store.repos.first?.error == nil)
    }

    @Test func anEditJustBeforeTheWatchedSetChangesIsNotLost() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let a = sb.path("worktrees/repo/a")
        try await addWorktree(sb, repo: r.path, path: a, branch: "feat/a")
        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.latency = 1.0   // a wide window between the edit and its delivery
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead && monitor.isWatching(repo: r.path) })
        try await Task.sleep(for: .milliseconds(2500))

        // Edit `a`, then add a worktree and re-list right away: the working-tree stream is replaced while
        // the edit is still waiting in the old stream's latency window.
        try sb.write(a + "/edit.txt", "e\n")
        let b = sb.path("worktrees/repo/b")
        try await addWorktree(sb, repo: r.path, path: b, branch: "feat/b")
        monitor.relist(r.path)
        #expect(await eventually { store.worktree(at: b)?.status != nil })
        #expect(await eventually { store.worktree(at: a)?.status?.changedFiles == 1 })
    }

    @Test func pullRequestsAreLookedUpAgainEveryInterval() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let log = sb.path("gh.log")
        let pr = GHService(ghPath: TestEnv.fakeGH,
                           environment: TestEnv.gitEnvironment.merging(["FAKE_GH_SCENARIO": "none", "FAKE_GH_LOG": log]) { $1 })
        let store = RepoOverviewStore()
        let monitor = makeMonitor(store, pr: pr)
        monitor.prInterval = .milliseconds(400)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually {
            ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").count >= 4
        })
        #expect(store.repos.first?.worktrees.first?.pr == .noPullRequest)
    }

    @Test func sourceDirectoriesResolveOnlyWhenNew() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let src = r.path + "/src"
        let plain = sb.path("plain")
        for d in [src, plain] { try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.setSources([r.path, plain])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead })
        try await Task.sleep(for: .milliseconds(300))
        #expect(monitor.resolutions == [r.path: 1, plain: 1])

        // A superset: only the new directory is resolved; the same set again costs nothing.
        monitor.setSources([r.path, plain, src])
        #expect(await eventually { monitor.resolutions[src] == 1 })
        monitor.setSources([r.path, plain, src])
        try await Task.sleep(for: .milliseconds(300))
        #expect(monitor.resolutions == [r.path: 1, plain: 1, src: 1])
        // A directory that left and came back is resolved again; refresh(nil) retries negative results.
        monitor.setSources([r.path])
        monitor.setSources([r.path, src])
        #expect(await eventually { monitor.resolutions[src] == 2 })
        monitor.setSources([r.path, src, plain])
        #expect(await eventually { monitor.resolutions[plain] == 2 })
        monitor.refresh(repo: nil)
        #expect(await eventually { monitor.resolutions[plain] == 3 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(monitor.resolutions[r.path] == 1 && monitor.resolutions[src] == 2)
        #expect(store.repos.map(\.path) == [r.path])
    }

    @Test func pullRequestsMapOntoWorktreesByBranch() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        for name in ["a", "b", "c"] {
            try await addWorktree(sb, repo: r.path, path: sb.path("worktrees/repo/\(name)"), branch: "feat/\(name)")
        }
        // A GitHub-style remote, so fork PRs can be told apart (nothing is ever fetched from it).
        try await sb.git("remote", "add", "mine", "https://github.invalid/rexside/demo.git", in: r.path)
        let fixture = sb.path("gh-fixture.txt")
        try sb.write(fixture, """
            feat/a closed 2026-11-01T00:00:00Z
            feat/a open-passing 2026-10-01T00:00:00Z
            feat/b merged 2026-11-02T00:00:00Z
            feat/b closed 2026-11-05T00:00:00Z
            main open-pending - stranger
            gone/branch draft

            """)
        let log = sb.path("gh.log")
        let pr = GHService(ghPath: TestEnv.fakeGH,
                           environment: TestEnv.gitEnvironment.merging(["FAKE_GH_FIXTURE": fixture, "FAKE_GH_LOG": log]) { $1 })
        let store = RepoOverviewStore()
        let monitor = makeMonitor(store, pr: pr)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }

        func badge(_ branch: String) -> PRLookup? {
            store.repos.first?.worktrees.first { $0.branch == branch }?.pr
        }
        #expect(await eventually { store.allStatusesRead && badge("feat/a") != .unknown })
        // Open beats a newer closed one; among finished ones the most recently updated wins.
        guard case .found(let a) = badge("feat/a"), case .found(let b) = badge("feat/b") else {
            Issue.record("expected PRs: \(String(describing: badge("feat/a"))) \(String(describing: badge("feat/b")))")
            return
        }
        #expect(a.number == 42 && a.state == .open && a.ci == .success)
        #expect(b.number == 48 && b.state == .closed)
        #expect(badge("feat/c") == .noPullRequest)
        // A stranger's fork PR from their `main` doesn't land on our main checkout.
        #expect(badge("main") == .noPullRequest)

        // One lookup per repo, not one per worktree: open PRs with checks, then all of them without.
        func calls() -> [String] {
            ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        #expect(calls() == ["\(r.path)\tpr list --state open --limit 100 --json \(GHService.openListFields)",
                            "\(r.path)\tpr list --state all --limit 100 --json \(GHService.allListFields)"])
        // A new worktree gets its badge from the last result without another gh call.
        try sb.write(fixture, "feat/d open-failing\n")
        let d = sb.path("worktrees/repo/d")
        try await addWorktree(sb, repo: r.path, path: d, branch: "feat/d")
        #expect(await eventually { store.worktree(at: d)?.status != nil })
        #expect(store.worktree(at: d)?.pr == .noPullRequest)
        #expect(calls().count == 2)
        // The refresh button asks gh again.
        monitor.refresh(repo: r.path)
        #expect(await eventually {
            if case .found(let p) = store.worktree(at: d)?.pr { return p.number == 43 && p.ci == .failure }
            return false
        })
        #expect(calls().count == 4)
        #expect(store.worktree(at: sb.path("worktrees/repo/a"))?.pr == .noPullRequest)
    }

    @Test func aFailedPRLookupMarksEveryWorktree() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        try await addWorktree(sb, repo: r.path, path: sb.path("worktrees/repo/a"), branch: "feat/a")
        let pr = GHService(ghPath: TestEnv.fakeGH, environment: TestEnv.gitEnvironment.merging(["FAKE_GH_SCENARIO": "error"]) { $1 })
        let store = RepoOverviewStore()
        let monitor = makeMonitor(store, pr: pr)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually {
            store.allStatusesRead && store.repos.first?.worktrees.allSatisfy {
                if case .failed(let m) = $0.pr { return m.contains("error connecting") }
                return false
            } == true
        })
        #expect(store.repos.first?.worktrees.count == 2)
    }

    @Test func gitCommandsAreBoundedAcrossRepos() async throws {
        let sb = try Sandbox()
        var paths: [String] = []
        for name in ["one", "two", "three"] {
            let r = try await sb.makeRepo(name: name)
            for i in 1...3 {
                try await addWorktree(sb, repo: r.path, path: sb.path("worktrees/\(name)/w\(i)"), branch: "feat/w\(i)")
            }
            paths.append(r.path)
        }
        // Measure real git processes: a wrapper that notes how many copies run when it starts.
        let counts = sb.path("git-count")
        try FileManager.default.createDirectory(atPath: counts + "/running", withIntermediateDirectories: true)
        let wrapper = sb.path("counting-git")
        try sb.write(wrapper, """
            #!/bin/sh
            f="$COUNT_DIR/running/$$"
            : > "$f"
            ls "$COUNT_DIR/running" | wc -l >> "$COUNT_DIR/seen"
            "$REAL_GIT" "$@"
            rc=$?
            rm -f "$f"
            exit $rc

            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper)
        let counting = GitService(gitPath: wrapper, environment: TestEnv.gitEnvironment.merging(
            ["COUNT_DIR": counts, "REAL_GIT": sb.runner.gitPath]) { $1 })

        let store = RepoOverviewStore()
        let monitor = RepoOverviewMonitor(git: counting, pr: noPRs(), store: store)
        monitor.minRefreshGap = .milliseconds(200)
        monitor.setSources(Set(paths))
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually(timeout: .seconds(30)) {
            store.repos.count == 3 && store.allStatusesRead && store.repos.allSatisfy { $0.worktrees.count == 4 }
        })
        let seen = try String(contentsOfFile: counts + "/seen", encoding: .utf8)
            .split(separator: "\n").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        #expect(seen.count > 40)          // every status alone is several git commands
        #expect(seen.max()! <= 4)
        #expect(seen.max()! >= 2)         // they do run in parallel
        #expect(monitor.peakConcurrentGit <= 4)

        let serial = RepoOverviewStore()
        let one = makeMonitor(serial)
        one.maxConcurrentGit = 1
        one.setSources([paths[0]])
        one.start()
        defer { one.stop() }
        #expect(await eventually { serial.allStatusesRead })
        #expect(one.peakConcurrentGit == 1)
    }

    @Test func aRepoThatGoesAwayReportsAnError() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let store = RepoOverviewStore()
        let monitor = makeMonitor(store)
        monitor.setSources([r.path])
        monitor.start()
        defer { monitor.stop() }
        #expect(await eventually { store.allStatusesRead })
        try FileManager.default.removeItem(atPath: r.path)
        monitor.refresh(repo: r.path)
        #expect(await eventually {
            store.repos.first?.error?.contains("doesn't exist") == true && store.repos.first?.worktrees.isEmpty == true
        })
    }
}
