import Foundation
import Testing
@testable import GitKit
import RexsideCore

/// Where test repositories live and how git is isolated from the user's configuration.
enum TestEnv {
    /// The package root, found from this file's path.
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().standardizedFileURL
    /// Every test repository is created under here and deleted afterwards. Never /tmp, never real repos.
    static let scratch = root.appendingPathComponent(".scratch/gitkit-tests").path
    static let fakeGH = root.appendingPathComponent("scripts/fake-gh").path

    /// A private global git config: identity, no signing, `main` as default branch, file:// submodules.
    static let gitConfig: String = {
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let path = (scratch as NSString).appendingPathComponent("gitconfig")
        let text = """
        [user]
        \tname = rexside test
        \temail = test@rexside.invalid
        [init]
        \tdefaultBranch = main
        [commit]
        \tgpgsign = false
        [tag]
        \tgpgsign = false
        [protocol "file"]
        \tallow = always
        [advice]
        \tdetachedHead = false
        """
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }()

    /// Passed to `GitService(environment:)` and to the setup helpers. The ceiling keeps git from ever
    /// walking up into the rexside repository that contains `.scratch`.
    static var gitEnvironment: [String: String] {
        ["GIT_CONFIG_GLOBAL": gitConfig, "GIT_CONFIG_NOSYSTEM": "1", "GIT_CEILING_DIRECTORIES": scratch,
         "GIT_AUTHOR_NAME": "rexside test", "GIT_AUTHOR_EMAIL": "test@rexside.invalid",
         "GIT_COMMITTER_NAME": "rexside test", "GIT_COMMITTER_EMAIL": "test@rexside.invalid",
         "HOME": scratch, "XDG_CONFIG_HOME": scratch + "/xdg"]
    }

    static func gitService() -> GitService { GitService(environment: gitEnvironment) }
}

/// A throwaway directory under `.scratch/gitkit-tests/<random>/`, removed on deinit.
final class Sandbox: @unchecked Sendable {
    let dir: String
    let runner = GitRunner(gitPath: nil, overrides: TestEnv.gitEnvironment)

    init() throws {
        _ = TestEnv.gitConfig
        let d = (TestEnv.scratch as NSString).appendingPathComponent(UUID().uuidString.prefix(8).lowercased())
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        dir = Paths.real(d)
        precondition(dir.hasPrefix(Paths.real(TestEnv.scratch) + "/"), "sandbox must live in .scratch")
    }

    deinit { try? FileManager.default.removeItem(atPath: dir) }

    func path(_ rel: String) -> String { (dir as NSString).appendingPathComponent(rel) }

    /// Runs git for test setup; throws on failure. `dir` must be inside the sandbox.
    @discardableResult
    func git(_ args: [String], in cwd: String, env: [String: String] = [:]) async throws -> String {
        precondition(cwd.hasPrefix(self.dir), "git setup outside the sandbox: \(cwd)")
        return try await runner.text(args, in: cwd, env: env)
    }

    @discardableResult
    func git(_ args: String..., in cwd: String, env: [String: String] = [:]) async throws -> String {
        try await git(args, in: cwd, env: env)
    }

    func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: false, encoding: .utf8)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Commits everything with a fixed date (seconds since 2026-01-01) so orderings are deterministic.
    @discardableResult
    func commit(_ message: String, in cwd: String, day: Int = 0) async throws -> String {
        let date = "\(1_767_225_600 + day * 86_400) +0000"
        try await git("add", "-A", in: cwd)
        try await git(["commit", "-q", "--allow-empty", "-m", message], in: cwd,
                      env: ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date])
        return try await git("rev-parse", "HEAD", in: cwd)
    }

    /// `origin.git` (bare) + `repo` (clone-like: main pushed, origin/HEAD -> main).
    struct Repo {
        let origin: String
        let path: String
    }

    func makeRepo(name: String = "repo") async throws -> Repo {
        let origin = path("\(name)-origin.git")
        let repo = path(name)
        try await git("init", "-q", "--bare", "-b", "main", origin, in: dir)
        try await git("init", "-q", "-b", "main", repo, in: dir)
        try write(repo + "/README.md", "# demo\n")
        try write(repo + "/.gitignore", "build/\n*.log\n")
        try await commit("init", in: repo, day: 1)
        try await git("remote", "add", "origin", origin, in: repo)
        try await git("push", "-q", "-u", "origin", "main", in: repo)
        try await git("remote", "set-head", "origin", "main", in: repo)
        return Repo(origin: origin, path: repo)
    }
}

/// Polls `condition` on the main actor until it holds or `timeout` passes.
@MainActor
func eventually(timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}
