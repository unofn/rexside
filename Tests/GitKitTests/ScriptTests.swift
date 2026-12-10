import Foundation
import Testing
@testable import GitKit
import RexsideCore

@Suite struct MakeTestRepoScriptTests {
    let script = TestEnv.root.appendingPathComponent("scripts/make-test-repo.sh").path

    private func run(_ args: [String]) async throws -> CommandOutput {
        try await ProcessRunner.run("/bin/sh", [script] + args,
                                    .init(cwd: TestEnv.root.path, environment: ProcessInfo.processInfo.environment, timeout: .seconds(60)))
    }

    @Test func buildsTheDemoRepository() async throws {
        let sb = try Sandbox()
        let out = try await run([sb.path("e2e")])
        #expect(out.status == 0, "\(out.stderrText)")
        let demo = out.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(demo == sb.path("e2e/demo"))
        let git = TestEnv.gitService()
        #expect(try await git.defaultBranch(repo: demo) == "main")
        let locals = try await sb.git("branch", "--format=%(refname:short)", in: demo).split(separator: "\n").map(String.init)
        #expect(Set(locals) == ["main", "feature/pushed", "feature/local"])
        #expect(try await sb.git("rev-parse", "--verify", "--quiet", "refs/remotes/origin/feature/remote", in: demo) != "")
        #expect(try await git.status(worktree: demo, base: nil).changedFiles == 0)
        #expect(sb.exists(demo + "/vendor/lib/lib.txt"))
        let wt = sb.path("e2e/worktrees/local")
        try await sb.git("worktree", "add", "-q", wt, "feature/local", in: demo)
        #expect(try await git.checkouts(repo: demo).count == 2)
    }

    @Test func refusesDirectoriesOutsideScratch() async throws {
        let outside = "/tmp/rexside-make-test-repo-\(UUID().uuidString)"
        for target in [outside, TestEnv.root.appendingPathComponent(".scratch").path,
                       TestEnv.root.path + "/.scratch/../escaped", TestEnv.root.path] {
            let out = try await run([target])
            #expect(out.status != 0, "accepted \(target)")
            #expect(out.stderrText.contains("refusing"), "\(target): \(out.stderrText)")
        }
        #expect(!FileManager.default.fileExists(atPath: outside))
        #expect(!FileManager.default.fileExists(atPath: TestEnv.root.appendingPathComponent("escaped").path))
    }

    @Test func refusesANonEmptyDirectory() async throws {
        let sb = try Sandbox()
        try sb.write(sb.path("busy/file.txt"), "x\n")
        let out = try await run([sb.path("busy")])
        #expect(out.status != 0 && out.stderrText.contains("not empty"))
    }
}
