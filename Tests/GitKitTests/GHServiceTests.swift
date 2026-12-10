import Foundation
import Testing
@testable import GitKit
import RexsideCore

/// GHService's parsing and failure mapping against scripts/fake-gh (fixed JSON, never the network). Never uses the real gh.
@Suite struct GHServiceTests {
    private func lookup(_ scenario: String, branch: String = "feat/x", extra: [String: String] = [:], in dir: String) async -> PRLookup {
        var env = ["FAKE_GH_SCENARIO": scenario]
        env.merge(extra) { $1 }
        // `gh pr view` through fake-gh, mapped the way GHService maps gh's output and failures.
        var environment = ProcessInfo.processInfo.environment
        environment.merge(env) { $1 }
        guard let out = try? await ProcessRunner.run(TestEnv.fakeGH, ["pr", "view", branch, "--json", GHService.fields],
                                                     .init(cwd: dir, environment: environment, timeout: .seconds(10))) else {
            return .failed("fake-gh did not run")
        }
        guard out.status == 0 else { return GHService.lookupFailure(out) }
        return (try? GHService.parse(out.stdout)).map(PRLookup.found) ?? .failed("unparsable")
    }

    @Test func everyScenarioMapsToPRLookup() async throws {
        let sb = try Sandbox()
        func found(_ s: String) async -> PRStatus? {
            if case .found(let pr) = await lookup(s, in: sb.dir) { return pr }
            Issue.record("\(s): expected a PR")
            return nil
        }
        let passing = try #require(await found("open-passing"))
        #expect(passing.number == 42 && passing.state == .open && passing.ci == .success)
        #expect(passing.checksPassed == 3 && passing.checksFailed == 0 && passing.checksPending == 0)
        #expect(passing.reviewDecision == "APPROVED")
        #expect(passing.url == "https://github.invalid/rexside/demo/pull/42")

        let failing = try #require(await found("open-failing"))
        #expect(failing.ci == .failure && failing.checksPassed == 1 && failing.checksFailed == 1 && failing.checksPending == 1)

        let pending = try #require(await found("open-pending"))
        #expect(pending.ci == .pending && pending.checksPassed == 1 && pending.checksPending == 2)

        let none = try #require(await found("open-nochecks"))
        #expect(none.ci == .none && none.reviewDecision == nil)

        let draft = try #require(await found("draft"))
        #expect(draft.state == .draft && draft.ci == .pending)

        let merged = try #require(await found("merged"))
        #expect(merged.state == .merged && merged.ci == .success)

        let closed = try #require(await found("closed"))
        #expect(closed.state == .closed && closed.ci == .none)

        #expect(await lookup("none", in: sb.dir) == .noPullRequest)
        // No remote, or none on GitHub: there can't be a PR, which isn't a failure.
        #expect(await lookup("noremote", in: sb.dir) == .noPullRequest)
        #expect(await lookup("nogithub", in: sb.dir) == .noPullRequest)
        guard case .failed(let unauth) = await lookup("unauth", in: sb.dir) else { Issue.record("unauth"); return }
        #expect(unauth.contains("gh auth login"))
        guard case .failed(let net) = await lookup("error", in: sb.dir) else { Issue.record("error"); return }
        #expect(net.contains("error connecting"))
    }

    @Test func fixtureMapsBranchesAndLogRecordsInvocations() async throws {
        let sb = try Sandbox()
        let fixture = sb.path("gh-fixture.txt")
        let log = sb.path("gh.log")
        try sb.write(fixture, "feat/green open-passing\nfeat/red open-failing\n")
        let env = ["FAKE_GH_FIXTURE": fixture, "FAKE_GH_LOG": log]
        guard case .found(let green) = await lookup("none", branch: "feat/green", extra: env, in: sb.dir) else {
            Issue.record("feat/green"); return
        }
        #expect(green.number == 42)
        guard case .found(let red) = await lookup("none", branch: "feat/red", extra: env, in: sb.dir) else {
            Issue.record("feat/red"); return
        }
        #expect(red.ci == .failure)
        // Unmapped branches fall back to FAKE_GH_SCENARIO.
        #expect(await lookup("none", branch: "feat/other", extra: env, in: sb.dir) == .noPullRequest)

        let lines = try String(contentsOfFile: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[0] == "\(sb.dir)\tpr view feat/green --json \(GHService.fields)")
    }

    @Test func missingGhIsAFailureNotACrash() async throws {
        let sb = try Sandbox()
        let r = await GHService(ghPath: sb.path("no-such-gh")).pullRequests(repo: sb.dir)
        guard case .failed(let msg) = r else { Issue.record("expected failure"); return }
        #expect(msg.contains("Can't find gh"))
    }

    @Test func statusContextsAndCheckRunsCount() throws {
        let json = """
        {"number":1,"title":"t","url":"u","state":"OPEN","isDraft":false,"reviewDecision":null,"statusCheckRollup":[
          {"__typename":"CheckRun","status":"COMPLETED","conclusion":"SKIPPED"},
          {"__typename":"CheckRun","status":"COMPLETED","conclusion":"CANCELLED"},
          {"__typename":"CheckRun","status":"QUEUED","conclusion":null},
          {"__typename":"StatusContext","state":"ERROR"},
          {"__typename":"StatusContext","state":"EXPECTED"}]}
        """
        let pr = try GHService.parse(Data(json.utf8))
        #expect(pr.checksPassed == 1 && pr.checksFailed == 2 && pr.checksPending == 2)
        #expect(pr.ci == .failure)
    }
}
