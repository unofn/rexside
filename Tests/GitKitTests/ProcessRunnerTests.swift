import Foundation
import Testing
@testable import GitKit
import RexsideCore

@Suite struct ProcessRunnerTests {
    private func options(timeout: Duration? = .seconds(10), input: Data? = nil) -> ProcessRunner.Options {
        .init(cwd: TestEnv.root.path, environment: ProcessInfo.processInfo.environment, timeout: timeout, input: input)
    }

    @Test func capturesOutputStatusAndStdin() async throws {
        let out = try await ProcessRunner.run("/bin/sh", ["-c", "cat; echo err >&2; exit 4"], options(input: Data("piped\n".utf8)))
        #expect(out.status == 4 && out.stdoutText == "piped\n" && out.stderrText == "err\n")
        // Large output doesn't deadlock on full pipes.
        let big = try await ProcessRunner.run("/bin/sh", ["-c", "yes 0123456789 | head -c 3000000; yes e | head -c 300000 >&2"], options())
        #expect(big.stdout.count == 3_000_000 && big.stderr.count == 300_000)
    }

    @Test func timeoutKillsTheProcess() async throws {
        let start = ContinuousClock.now
        await #expect(throws: GitError.self) {
            try await ProcessRunner.run("/bin/sleep", ["30"], options(timeout: .milliseconds(300)))
        }
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func aBackgroundChildHoldingThePipeDoesNotHang() async throws {
        let start = ContinuousClock.now
        let out = try await ProcessRunner.run("/bin/sh", ["-c", "echo started; sleep 3 & exit 0"], options())
        #expect(out.status == 0 && out.stdoutText.hasPrefix("started"))
        #expect(ContinuousClock.now - start < .milliseconds(2900))
    }

    @Test func cancellationTerminatesTheProcess() async throws {
        let start = ContinuousClock.now
        let task = Task { try await ProcessRunner.run("/bin/sleep", ["30"], options(timeout: nil)) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let out = try await task.value
        #expect(out.status != 0)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func errorsReadInBothLanguages() {
        let e = GitError.commandFailed(command: "git fetch", status: 128, message: "no remote")
        #expect(e.description == "git fetch failed (exit code 128): no remote")
        Localization.$override.withValue(.zhHans) {
            #expect(e.description == "git fetch 失败（退出码 128）：no remote")
        }
    }

    @Test func missingDirectoryOrExecutableIsAnError() async throws {
        await #expect(throws: GitError.self) {
            try await ProcessRunner.run("/no/such/tool", [], options())
        }
        let git = TestEnv.gitService()
        await #expect(throws: GitError.self) { try await git.status(worktree: "/no/such/dir", base: nil) }
    }
}
