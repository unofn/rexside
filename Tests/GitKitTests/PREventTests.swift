import Foundation
import Testing
@testable import GitKit
import RexsideCore

private func pr(_ number: Int, _ state: PRStatus.State, _ ci: CIState, title: String = "Fix sync") -> PRStatus {
    PRStatus(number: number, title: title, url: "https://github.invalid/rexside/demo/pull/\(number)", state: state, ci: ci)
}

private func obs(_ branch: String, _ p: PRStatus) -> PREventDetector.Observation {
    .init(worktree: "/w/\(branch)", branch: branch, pr: p)
}

@Suite struct PREventDetectorTests {
    /// Observes one PR on `feat/a` of repo /r and returns the kinds reported.
    private func step(_ d: inout PREventDetector, _ p: PRStatus, branch: String = "feat/a", repo: String = "/r") -> [PREvent.Kind] {
        d.observe(repoPath: repo, repoName: "r", [obs(branch, p)]).events.map(\.kind)
    }

    @Test func firstSightOnlyRecordsABaseline() {
        var d = PREventDetector()
        // Already failing, merged or closed when first seen: nothing.
        #expect(step(&d, pr(1, .open, .failure)) == [])
        #expect(step(&d, pr(2, .merged, .success), branch: "feat/b") == [])
        #expect(step(&d, pr(3, .closed, .none), branch: "feat/c") == [])
        #expect(d.seen.count == 3)
        // The same again changes nothing (nothing to save).
        let again = d.observe(repoPath: "/r", repoName: "r", [obs("feat/a", pr(1, .open, .failure))])
        #expect(again.events.isEmpty && !again.changed)
    }

    @Test func pendingToFailureReportsOnceWithTheEventDetails() {
        var d = PREventDetector()
        #expect(step(&d, pr(5001, .open, .pending)) == [])
        let failing = pr(5001, .open, .failure, title: "Add login")
        let r = d.observe(repoPath: "/r", repoName: "acme-app", [obs("feat/a", failing)])
        #expect(r.changed)
        #expect(r.events == [PREvent(kind: .ciFailed, repoName: "acme-app", repoPath: "/r", worktree: "/w/feat/a",
                                     branch: "feat/a", pr: failing)])
        // Still failing: nothing. Fixed, then a new run fails: news again.
        #expect(step(&d, pr(5001, .open, .failure)) == [])
        #expect(step(&d, pr(5001, .open, .success)) == [])
        #expect(step(&d, pr(5001, .open, .pending)) == [])
        #expect(step(&d, pr(5001, .open, .failure)) == [.ciFailed])
        // Re-run while failing and it fails again: reported (the run was seen going).
        #expect(step(&d, pr(5001, .open, .pending)) == [])
        #expect(step(&d, pr(5001, .open, .failure)) == [.ciFailed])
        #expect(step(&d, pr(5001, .open, .failure)) == [])
    }

    @Test func ciFailedNeedsCIThatWasntFailingAndAnOpenPR() {
        var d = PREventDetector()
        // success -> failure on a draft counts.
        #expect(step(&d, pr(1, .draft, .success)) == [])
        #expect(step(&d, pr(1, .draft, .failure)) == [ .ciFailed])
        // none -> failure counts too: checks that fail fast may never be seen running.
        #expect(step(&d, pr(2, .open, .none), branch: "feat/b") == [])
        #expect(step(&d, pr(2, .open, .failure), branch: "feat/b") == [.ciFailed])
        // A push while failing (none, checks not queued yet) and the new commit fails as well: reported.
        #expect(step(&d, pr(2, .open, .none), branch: "feat/b") == [])
        #expect(step(&d, pr(2, .open, .failure), branch: "feat/b") == [.ciFailed])
        // success -> none (a push) -> failure counts.
        #expect(step(&d, pr(3, .open, .success), branch: "feat/c") == [])
        #expect(step(&d, pr(3, .open, .none), branch: "feat/c") == [])
        #expect(step(&d, pr(3, .open, .failure), branch: "feat/c") == [.ciFailed])
        // Merged with failing checks: merged only.
        #expect(step(&d, pr(4, .open, .pending), branch: "feat/d") == [])
        #expect(step(&d, pr(4, .merged, .failure), branch: "feat/d") == [.merged])
    }

    @Test func mergedAndClosedReportOncePerPR() {
        var d = PREventDetector()
        #expect(step(&d, pr(7, .open, .success)) == [])
        #expect(step(&d, pr(7, .merged, .success)) == [.merged])
        #expect(step(&d, pr(7, .merged, .success)) == [])

        #expect(step(&d, pr(8, .draft, .none), branch: "feat/b") == [])
        #expect(step(&d, pr(8, .closed, .none), branch: "feat/b") == [.closed])
        // Reopened and closed again: once is enough.
        #expect(step(&d, pr(8, .open, .none), branch: "feat/b") == [])
        #expect(step(&d, pr(8, .closed, .none), branch: "feat/b") == [])
        // closed -> merged can't happen on GitHub without reopening; a merged PR closing doesn't count.
        #expect(step(&d, pr(9, .merged, .none), branch: "feat/c") == [])
        #expect(step(&d, pr(9, .closed, .none), branch: "feat/c") == [])
    }

    @Test func aNewPRNumberOrAnotherRepoIsANewBaseline() {
        var d = PREventDetector()
        #expect(step(&d, pr(10, .open, .pending)) == [])
        // The branch's PR is now #11 (the old one closed, a new one opened): first sight.
        #expect(step(&d, pr(11, .closed, .none)) == [])
        // Same branch and number in another repo: separate.
        #expect(step(&d, pr(10, .merged, .none), repo: "/other") == [])
        #expect(step(&d, pr(10, .merged, .none)) == [.merged])
    }

    @Test func theBaselineSurvivesARestart() throws {
        let sb = try Sandbox()
        let url = URL(fileURLWithPath: sb.path("data/pr-seen.json"))
        var d = PRSeenFile.load(url)   // no file yet
        #expect(d.seen.isEmpty)
        #expect(step(&d, pr(1, .open, .pending)) == [])
        #expect(step(&d, pr(1, .open, .failure)) == [.ciFailed])
        #expect(step(&d, pr(2, .open, .success), branch: "feat/b") == [])
        PRSeenFile.save(d, to: url)

        // Restarted: the failure isn't reported again; #2 merged while rexside was down: reported once.
        var e = PRSeenFile.load(url)
        #expect(e == d)
        #expect(step(&e, pr(1, .open, .failure)) == [])
        #expect(step(&e, pr(2, .merged, .success), branch: "feat/b") == [.merged])
        PRSeenFile.save(e, to: url)
        var f = PRSeenFile.load(url)
        #expect(step(&f, pr(2, .merged, .success), branch: "feat/b") == [])

        // An unreadable file starts over instead of failing.
        try sb.write(url.path, "{not json")
        #expect(PRSeenFile.load(url).seen.isEmpty)
    }

    @Test func pruningKeepsWhatIsStillShown() {
        let old = Date(timeIntervalSince1970: 1_000_000)
        var d = PREventDetector()
        _ = d.observe(repoPath: "/r", repoName: "r", [obs("feat/a", pr(1, .merged, .none)), obs("feat/b", pr(2, .open, .none))], now: old)
        let keep: Set = [PREventDetector.Key(repo: "/r", branch: "feat/b", number: 2)]
        let later = old.addingTimeInterval(2 * 86_400)
        let dropped = d.prune(olderThan: 86_400, keep: keep, now: later)
        #expect(dropped)
        #expect(d.seen.keys.map(\.number) == [2])
        let again = d.prune(olderThan: 86_400, keep: keep, now: later)
        #expect(!again)
    }
}

// MARK: - the monitor with a fake gh whose answer is flipped while it runs

/// `gh pr list` JSON for `FAKE_GH_LIST_JSON`.
private func listJSON(_ prs: [(branch: String, number: Int, state: PRStatus.State, ci: CIState)]) -> String {
    let items = prs.map { p -> String in
        let state = switch p.state { case .open, .draft: "OPEN"; case .merged: "MERGED"; case .closed: "CLOSED" }
        let checks = switch p.ci {
        case .none: ""
        case .pending: #"{"__typename":"CheckRun","name":"test","status":"IN_PROGRESS","conclusion":""}"#
        case .success: #"{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"SUCCESS"}"#
        case .failure: #"{"__typename":"CheckRun","name":"test","status":"COMPLETED","conclusion":"FAILURE"}"#
        }
        return """
            {"number":\(p.number),"title":"PR \(p.number)","url":"https://github.invalid/rexside/demo/pull/\(p.number)",\
            "state":"\(state)","isDraft":\(p.state == .draft),"headRefName":"\(p.branch)","statusCheckRollup":[\(checks)],\
            "reviewDecision":"","updatedAt":"2026-12-01T00:00:00Z","isCrossRepository":false,"headRepositoryOwner":{"login":"rexside"}}
            """
    }
    return "[" + items.joined(separator: ",") + "]\n"
}

@MainActor
private final class EventSink {
    var events: [PREvent] = []
    var kinds: [PREvent.Kind] { events.map(\.kind) }
}

@Suite(.serialized) struct PREventMonitorTests {
    struct Setup {
        let sb: Sandbox
        let repo: Sandbox.Repo
        let worktree: String
        let json: String
        let log: String
        let gh: GHService

        /// Writes the fake gh's next answer (atomically: gh may be reading it right now).
        func answer(_ prs: [(branch: String, number: Int, state: PRStatus.State, ci: CIState)]) throws {
            try listJSON(prs).write(toFile: json, atomically: true, encoding: .utf8)
        }
    }

    /// A repo with a worktree on `feat/a`, and a fake gh answering from a JSON file.
    private func setUp() async throws -> Setup {
        let sb = try Sandbox()
        let r = try await sb.makeRepo()
        let a = sb.path("worktrees/repo/a")
        try await sb.git(["worktree", "add", "-q", "--no-track", "-b", "feat/a", a, "origin/main"], in: r.path)
        let json = sb.path("gh-list.json")
        let log = sb.path("gh.log")
        let gh = GHService(ghPath: TestEnv.fakeGH,
                           environment: TestEnv.gitEnvironment.merging(["FAKE_GH_LIST_JSON": json, "FAKE_GH_LOG": log]) { $1 })
        return Setup(sb: sb, repo: r, worktree: a, json: json, log: log, gh: gh)
    }

    @MainActor
    private func monitor(_ s: Setup, _ sink: EventSink, file: URL? = nil) -> RepoOverviewMonitor {
        let m = RepoOverviewMonitor(git: TestEnv.gitService(), pr: s.gh, store: RepoOverviewStore())
        m.minRefreshGap = .milliseconds(200)
        m.prInterval = .seconds(30)
        m.pendingPRInterval = .milliseconds(300)
        m.prSeenFile = file
        m.onPREvent = { sink.events.append($0) }
        m.setSources([s.repo.path])
        return m
    }

    @MainActor @Test func flippedStatesAreReportedOnceAndPendingCIPollsFast() async throws {
        let s = try await setUp()
        // feat/x has no worktree: its PR is never reported.
        try s.answer([("feat/a", 5001, .open, .pending), ("feat/x", 5009, .open, .success)])
        let sink = EventSink()
        let m = monitor(s, sink)
        m.start()
        defer { m.stop() }
        let path = s.repo.path
        // CI running on feat/a's PR: looked up again every pendingPRInterval, not every prInterval. A lookup runs the
        // fake gh twice, which can take over a second on a busy machine; every prInterval (30 s) would give one in 20 s.
        #expect(await eventually(timeout: .seconds(20)) { (m.prLookups[path] ?? 0) >= 4 })
        #expect(sink.events.isEmpty)

        try s.answer([("feat/a", 5001, .open, .failure), ("feat/x", 5009, .merged, .success)])
        #expect(await eventually { !sink.events.isEmpty })
        #expect(sink.events.map(\.kind) == [.ciFailed])
        let e = try #require(sink.events.first)
        #expect(e.repoName == "repo" && e.repoPath == path && e.worktree == s.worktree && e.branch == "feat/a")
        #expect(e.pr.number == 5001 && e.pr.ci == .failure && e.pr.title == "PR 5001")

        // Nothing pending any more: back to prInterval (30 s), so no more lookups by themselves.
        try await Task.sleep(for: .milliseconds(400))
        let settled = m.prLookups[path] ?? 0
        try await Task.sleep(for: .milliseconds(900))
        #expect(m.prLookups[path] == settled)

        // Looked up again with the same answer: not reported twice. Then merged: reported.
        m.refresh(repo: path)
        #expect(await eventually { (m.prLookups[path] ?? 0) == settled + 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(sink.kinds == [.ciFailed])
        try s.answer([("feat/a", 5001, .merged, .failure)])
        m.refresh(repo: path)
        #expect(await eventually { sink.kinds == [.ciFailed, .merged] })
        m.refresh(repo: path)
        #expect(await eventually { (m.prLookups[path] ?? 0) == settled + 3 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(sink.kinds == [.ciFailed, .merged])
    }

    @MainActor @Test func theBaselineIsKeptAcrossRestarts() async throws {
        let s = try await setUp()
        let file = URL(fileURLWithPath: s.sb.path("data/pr-seen.json"))
        try s.answer([("feat/a", 7, .open, .success)])
        let first = EventSink()
        let m1 = monitor(s, first, file: file)
        m1.start()
        #expect(await eventually { FileManager.default.fileExists(atPath: file.path) })
        m1.stop()
        #expect(first.events.isEmpty)

        // Merged while rexside wasn't running: reported once after the restart (the PR answer may come
        // before the worktree listing; the event must still come).
        try s.answer([("feat/a", 7, .merged, .success)])
        let second = EventSink()
        let m2 = monitor(s, second, file: file)
        m2.start()
        #expect(await eventually { second.kinds == [.merged] })
        #expect(second.events.first?.worktree == s.worktree)
        m2.stop()

        // Restarted again: nothing new.
        let third = EventSink()
        let m3 = monitor(s, third, file: file)
        m3.start()
        #expect(await eventually { (m3.prLookups[s.repo.path] ?? 0) >= 1 && m3.isWatching(repo: s.repo.path) })
        try await Task.sleep(for: .milliseconds(500))
        m3.stop()
        #expect(third.events.isEmpty)
        let saved = try #require(try JSONFile<PRSeenFile>(file).load())
        #expect(saved.prs.map(\.number) == [7] && saved.prs.first?.state == "merged" && saved.prs.first?.notified == [.merged])
    }

    @MainActor @Test func aPushLooksThePRsUpAgainRightAway() async throws {
        let s = try await setUp()
        try s.answer([("feat/a", 3, .open, .success)])
        let sink = EventSink()
        let m = monitor(s, sink)
        m.start()
        defer { m.stop() }
        let path = s.repo.path
        #expect(await eventually { m.prLookups[path] == 1 && m.isWatching(repo: path) })
        try await Task.sleep(for: .milliseconds(500))
        #expect(m.prLookups[path] == 1)

        // A commit alone (refs/heads) doesn't ask gh; pushing it (refs/remotes) does.
        try s.sb.write(s.worktree + "/new.txt", "x\n")
        try await s.sb.commit("work", in: s.worktree, day: 2)
        try await Task.sleep(for: .milliseconds(800))
        #expect(m.prLookups[path] == 1)
        try await s.sb.git("push", "-q", "-u", "origin", "feat/a", in: s.worktree)
        #expect(await eventually { m.prLookups[path] == 2 })
    }
}
