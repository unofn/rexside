import Foundation
import Testing
@testable import GitKit
import RexsideCore

@Suite struct GitServiceTests {
    let git = TestEnv.gitService()

    // MARK: default branch, branches, checkouts

    @Test func defaultBranchPrefersOriginHEADThenMainMasterThenCurrent() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        #expect(try await git.defaultBranch(repo: r.path) == "main")
        #expect(try await git.defaultBaseRef(repo: r.path) == "origin/main")

        // origin/HEAD pointing elsewhere wins.
        try await sb.git("checkout", "-q", "-b", "trunk", in: r.path)
        try await sb.git("push", "-q", "origin", "trunk", in: r.path)
        try await sb.git("remote", "set-head", "origin", "trunk", in: r.path)
        #expect(try await git.defaultBranch(repo: r.path) == "trunk")

        // Without origin/HEAD: local main.
        try await sb.git("remote", "set-head", "origin", "-d", in: r.path)
        #expect(try await git.defaultBranch(repo: r.path) == "main")

        // master only.
        let m = sb.path("m")
        try await sb.git("init", "-q", "-b", "master", m, in: sb.dir)
        try await sb.commit("x", in: m)
        #expect(try await git.defaultBranch(repo: m) == "master")
        #expect(try await git.defaultBaseRef(repo: m) == "master")

        // Neither: the current branch.
        let d = sb.path("d")
        try await sb.git("init", "-q", "-b", "dev", d, in: sb.dir)
        try await sb.commit("x", in: d)
        #expect(try await git.defaultBranch(repo: d) == "dev")

        // Not a repository: an error, not a guess.
        let plain = sb.path("plain")
        try FileManager.default.createDirectory(atPath: plain, withIntermediateDirectories: true)
        await #expect(throws: GitError.self) { try await git.defaultBranch(repo: plain) }
    }

    @Test func checkoutsPutMainFirstThenMostRecentCommit() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let a = sb.path("wt-a"), b = sb.path("wt-b")
        try await sb.git("worktree", "add", "-q", "-b", "a", a, in: r.path)
        try await sb.commit("a work", in: a, day: 3)
        try await sb.git("worktree", "add", "-q", "-b", "b", b, in: r.path)
        try await sb.commit("b work", in: b, day: 9)
        try await sb.git("worktree", "add", "-q", "--detach", sb.path("wt-detached"), "main", in: r.path)
        // A stale entry whose directory is gone is not offered.
        try await sb.git("worktree", "add", "-q", "-b", "gone", sb.path("wt-gone"), in: r.path)
        try FileManager.default.removeItem(atPath: sb.path("wt-gone"))

        let list = try await git.checkouts(repo: r.path)
        #expect(list.map(\.path) == [r.path, b, a, sb.path("wt-detached")])
        #expect(list.map(\.isMain) == [true, false, false, false])
        #expect(list[1].branch == "b" && list[1].lastCommitSubject == "b work")
        #expect(list[3].branch == nil && !list[3].head.isEmpty)
    }

    // MARK: worktrees

    // MARK: status

    @Test func statusCountsUpstreamBaseAndChanges() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let wt = sb.path("wt")
        try await sb.git("worktree", "add", "-q", "--no-track", "-b", "work", wt, "origin/main", in: r.path)
        try sb.write(wt + "/a.txt", "a\n")
        try await sb.commit("a", in: wt, day: 2)
        try await sb.git("push", "-q", "-u", "origin", "work", in: wt)
        // Upstream gets one commit we don't have; we get two it doesn't have.
        try await sb.git("reset", "-q", "--hard", "HEAD~1", in: wt)
        try sb.write(wt + "/b.txt", "b\n")
        try await sb.commit("b", in: wt, day: 3)
        try sb.write(wt + "/c.txt", "c\n")
        try await sb.commit("c", in: wt, day: 4)
        // origin/main moves on by one commit.
        try sb.write(r.path + "/main.txt", "m\n")
        try await sb.commit("main moves", in: r.path, day: 5)
        try await sb.git("push", "-q", "origin", "main", in: r.path)
        // Uncommitted: modified, staged new, two untracked in a subdir, one ignored.
        try sb.write(wt + "/b.txt", "b2\n")
        try sb.write(wt + "/staged.txt", "s\n")
        try await sb.git("add", "staged.txt", in: wt)
        try sb.write(wt + "/new/one.txt", "1\n")
        try sb.write(wt + "/new/two.txt", "2\n")
        try sb.write(wt + "/build/out.o", "x\n")

        let s = try await git.status(worktree: wt, base: nil)
        #expect(s.branch == "work")
        #expect(s.upstream == "origin/work")
        #expect(s.ahead == 2 && s.behind == 1)
        #expect(s.base == "origin/main")
        #expect(s.aheadOfBase == 2 && s.behindBase == 1)
        #expect(s.changedFiles == 4)
        #expect(s.conflicted == 0)
        #expect(s.headShort.count == 7)

        // Explicit base; detached HEAD.
        let s2 = try await git.status(worktree: wt, base: "main")
        #expect(s2.base == "main" && s2.aheadOfBase == 2 && s2.behindBase == 1)
        try await sb.git("checkout", "-q", "--detach", in: wt)
        #expect(try await git.status(worktree: wt, base: nil).branch == nil)
    }

    @Test func statusCountsConflicts() async throws {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        try sb.write(r.path + "/f.txt", "base\n")
        try await sb.commit("f", in: r.path, day: 2)
        try await sb.git("checkout", "-q", "-b", "other", in: r.path)
        try sb.write(r.path + "/f.txt", "other\n")
        try await sb.commit("other", in: r.path, day: 3)
        try await sb.git("checkout", "-q", "main", in: r.path)
        try sb.write(r.path + "/f.txt", "mine\n")
        try await sb.commit("mine", in: r.path, day: 4)
        _ = try? await sb.git("merge", "-q", "other", in: r.path)
        let s = try await git.status(worktree: r.path, base: nil)
        #expect(s.conflicted == 1)
        #expect(s.changedFiles == 1)
    }
}
