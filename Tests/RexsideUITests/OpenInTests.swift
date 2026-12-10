import Foundation
import Testing
import RexsideCore
@testable import RexKit
@testable import RexsideUI

/// Which folder a tab's "在应用中打开" opens.
@MainActor
@Suite final class OpenInTests {
    let model: UIModel
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rexside-openin-\(UUID().uuidString)")

    deinit { try? FileManager.default.removeItem(at: dir) }

    init() {
        let env = RexsideEnvironment(["REXSIDE_REX_SERVER": "unix:///nonexistent/rex.sock", "REXSIDE_DATA_DIR": dir.path])
        model = UIModel(services: ServiceWiring.make(env: env))
        // A main checkout with a linked worktree nested inside it.
        model.services.repoOverview.repos = [RepoEntry(path: "/rexside-test/app", name: "app", worktrees: [
            WorktreeEntry(path: "/rexside-test/app", branch: "main", head: "a", isMain: true),
            WorktreeEntry(path: "/rexside-test/app/.worktrees/feat", branch: "feat", head: "b", isMain: false),
        ])]
    }

    func agentTab(_ cwds: String?...) -> TabItem {
        let agents = cwds.enumerated().map { i, cwd in makeAgent("a\(i)", .working, cwd: cwd) }
        return TabItem(id: "w", sessionID: "s", sessionLabel: "s", title: "t", programs: [.claude],
                       blocks: agents.map(\.id), agents: agents)
    }

    @Test func anAgentsTabOpensTheDeepestWorktreeItIsIn() {
        let inMain = agentTab("/rexside-test/app/src/lib")
        #expect(model.openPath(inMain) == "/rexside-test/app")
        let inFeat = agentTab("/rexside-test/app/.worktrees/feat/packages/x")
        #expect(model.openPath(inFeat) == "/rexside-test/app/.worktrees/feat")
        // The first agent that is in a worktree counts.
        let mixed = agentTab(nil, "/elsewhere/notes", "/rexside-test/app/.worktrees/feat")
        #expect(model.openPath(mixed) == "/rexside-test/app/.worktrees/feat")
    }

    @Test func outsideAnyWorktreeTheDirectoryItself() {
        let outside = agentTab("/elsewhere/notes")
        #expect(model.openPath(outside) == "/elsewhere/notes")
    }

    @Test func aShellTabOpensItsOwnFolder() {
        model.monitor.terminals["sh"] = TerminalInfo(process: "zsh", cwd: "/rexside-test/app/.worktrees/feat/docs")
        let shell = TabItem(id: "w", sessionID: "s", sessionLabel: "s", title: "zsh", programs: [.shell], blocks: ["sh"])
        #expect(model.openPath(shell) == "/rexside-test/app/.worktrees/feat/docs")
    }

    @Test func noDirectoryNoItem() {
        let unknown = TabItem(id: "w", sessionID: "s", sessionLabel: "s", title: "t", programs: [.unknown], blocks: ["b"])
        #expect(model.openPath(unknown) == nil)
        #expect(model.openPath(agentTab(nil)) == nil)
    }
}
