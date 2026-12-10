import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// Terminal titles and lineage against a real, isolated Rex server (see `RexTestServer`). Fake agents only;
/// nothing is typed into a shell: the "parent" blocks run their `rex` command line as their own command.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TitleAndLineageIntegrationTests {
    @Test func agentsAreNamedLikeRexAppNamesTheirTabs() async throws {
        try await withRexServer("t-tit") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("titles")
            // Titled before rexside connects: read with `terminal.title`.
            let early = try await rex.makeAgent("early", cwd: cwd, ["script", "working", "--title", "✳ 修登录"], windowLabel: nil)
            try await waitForTitle(rex, early, "✳ 修登录")
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            await eventually("early agent named by its title") {
                monitor.agents.first { $0.id == early.blockID }?.displayTitle == "修登录"
            }
            let e = try #require(monitor.agents.first { $0.id == early.blockID })
            #expect(e.terminalTitle == "✳ 修登录")
            #expect(e.titleOwner != nil && !RexNaming.isShell(e.titleOwner))
            #expect(e.windowLabel.map { RexNaming.isDefaultWindowLabel($0, windowID: e.location.windowID) } == true)

            // A window label someone chose wins over the title.
            let lead = try await rex.makeAgent("lead", cwd: cwd, ["script", "done", "--title", "✳ 别的"], windowLabel: "lead")
            await eventually("labeled agent's title") { monitor.agents.first { $0.id == lead.blockID }?.terminalTitle == "✳ 别的" }
            #expect(monitor.agents.first { $0.id == lead.blockID }?.displayTitle == "lead")

            // Titles set later arrive as `title_changed`: one program, then another in the same terminal.
            let agent = "/usr/bin/python3 \(shq(RexTestServer.fakeAgent))"
            let relay = try await rex.makeSession("relay", cwd: cwd, command: [
                "/bin/sh", "-c", "\(agent) script idle:2 --exit --title '✳ 第一'; exec \(agent) script done --title '✳ 第二'",
            ], windowLabel: nil)
            // `sh -c` has no job control, so sh stays the foreground process and Rex names it as the owner
            // of the first title. A title a shell set isn't the tab's name: the agent's own name is shown.
            await eventually("first title") { monitor.agents.first { $0.id == relay.blockID }?.terminalTitle == "✳ 第一" }
            let first = try #require(monitor.agents.first { $0.id == relay.blockID })
            #expect(first.titleOwner == "bash")
            #expect(first.displayTitle == "fake-agent")
            // The second program replaces sh (exec), so it owns its title.
            await eventually("second title", timeout: .seconds(8)) {
                monitor.agents.first { $0.id == relay.blockID }?.displayTitle == "第二"
            }
            #expect(monitor.agents.first { $0.id == relay.blockID }?.terminalTitle == "✳ 第二")

            // Read again after a reconnect.
            monitor.reconnectDelay = .milliseconds(500)
            await monitor.dropConnection()
            await eventually("disconnected") {
                if case .disconnected = monitor.connectionState { return true } else { return false }
            }
            await eventually("reconnected") { monitor.connectionState == .connected && monitor.agents.count == 3 }
            #expect(monitor.agents.first { $0.id == early.blockID }?.displayTitle == "修登录")
            #expect(monitor.agents.first { $0.id == lead.blockID }?.displayTitle == "lead")
            await eventually("relay title after reconnect") {
                monitor.agents.first { $0.id == relay.blockID }?.displayTitle == "第二"
            }
            // Gone with its block.
            try await rex.destroy(early.sessionID)
            await eventually("title forgotten") { monitor.session(early.sessionID) == nil }
            #expect(monitor.titles[early.blockID] == nil)
            await rex.close()
        }
    }

    @Test func sessionsAndWindowsAreLinkedToTheBlockWhoseProgramCreatedThem() async throws {
        try await withRexServer("t-lin") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("lineage")
            let lineage = LineageStore(dataDirectory: nil)
            let monitor = makeMonitor(server, lineage: lineage)
            defer { monitor.stop() }
            await eventually("connected") { monitor.connectionState == .connected }
            let cli = "\(shq(RexTestServer.rexCLI)) -S \(shq(server.address)) --autostart=false"
            let agent = "/usr/bin/python3 \(shq(RexTestServer.fakeAgent))"

            // Made by this test's own client, not from a block: no parent.
            let third = try await rex.makeSession("third", cwd: cwd, command: ["/bin/sleep", "60"])
            // A block whose program runs `rex new`.
            let parent = try await rex.makeSession("parent", cwd: cwd, command: [
                "/bin/sh", "-c", "\(cli) new kid --shell none --cwd \(shq(cwd)) -- \(agent) script working; sleep 30",
            ])
            await eventually("kid agent linked to the parent block") {
                monitor.agents.first { $0.sessionLabel == "kid" }?.spawnedBy == parent
            }
            let kid = try #require(monitor.agents.first { $0.sessionLabel == "kid" })
            #expect(lineage.links[kid.location.sessionID]?.parent == parent)

            // Rex's usual shape: the block's own process is a root `login`, the program runs under it.
            let loginParent = try await rex.makeSession("login-parent", cwd: cwd, command: [
                "/bin/sh", "-c", "\(cli) new kid2 --shell none --cwd \(shq(cwd)) -- \(agent) script idle; sleep 30",
            ], login: true)
            await eventually("kid2 agent linked to the login-wrapped block") {
                monitor.agents.first { $0.sessionLabel == "kid2" }?.spawnedBy == loginParent
            }
            let kid2 = try #require(monitor.agents.first { $0.sessionLabel == "kid2" }?.location.sessionID)

            // A block whose program opens a window in another session (`rex window new -s`).
            let opener = try await rex.makeSession("opener", cwd: cwd, command: [
                "/bin/sh", "-c",
                "\(cli) window new -s \(shq(third.sessionID)) kidwin --shell none --cwd \(shq(cwd)) -- \(agent) script blocked; sleep 30",
            ])
            await eventually("window agent linked to the opener block") {
                monitor.agents.first { $0.location.sessionID == third.sessionID }?.spawnedBy == opener
            }
            let win = try #require(monitor.agents.first { $0.location.sessionID == third.sessionID })
            let winID = try #require(win.location.windowID)
            #expect(winID != third.windowID)
            #expect(lineage.links[winID]?.parent == opener)
            // Nothing else has a parent: not the sessions the test made, not the third session itself.
            #expect(Set(lineage.links.keys) == [kid.location.sessionID, kid2, winID])

            // Links of what is gone are dropped on the next full read.
            try await rex.destroy(kid.location.sessionID)
            await eventually("kid gone") { monitor.session(kid.location.sessionID) == nil }
            monitor.reconnectDelay = .milliseconds(500)
            await monitor.dropConnection()
            await eventually("disconnected") {
                if case .disconnected = monitor.connectionState { return true } else { return false }
            }
            await eventually("reconnected") { monitor.connectionState == .connected }
            #expect(Set(lineage.links.keys) == [kid2, winID])
            #expect(monitor.agents.first { $0.location.sessionID == third.sessionID }?.spawnedBy == opener)
            await rex.close()
        }
    }
}

/// Quotes `s` for `/bin/sh`.
private func shq(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// Waits until the terminal's title, read with the test's own connection, is `title`.
private func waitForTitle(_ rex: RexConnection, _ at: BlockLocation, _ title: String,
                          sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while (try? await rex.terminalTitle(session: at.sessionID, block: at.blockID))?.title.title != title {
        try #require(ContinuousClock.now < deadline, "title never became \(title)", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(50))
    }
}
