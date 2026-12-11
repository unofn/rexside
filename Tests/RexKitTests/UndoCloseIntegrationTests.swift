import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// Closing and reopening against a real, isolated Rex server (see `RexTestServer`): the program keeps running
/// while the close is held, the tab or session comes back with its old ID and place, and the monitor shows it
/// again without taking it for a new one (no lineage from a `rex` command line that happens to be connected).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct UndoCloseIntegrationTests {
    func commands(_ monitor: RexMonitor) -> RexCommands {
        RexCommands(monitor: monitor, caller: nil, sessions: { [weak monitor] in monitor?.sessions ?? [] },
                    app: FakeRexApp(runningPID: nil), isDefaultServer: false)
    }

    /// A block running `rex events`: a connected client inside the server, the kind lineage picks a creator from.
    func watcher(_ rex: RexConnection, _ server: RexTestServer, cwd: String) async throws {
        let cli = "'\(RexTestServer.rexCLI)' -S '\(server.address)' --autostart=false events > /dev/null"
        _ = try await rex.makeSession("watch", cwd: cwd, command: ["/bin/sh", "-c", cli])
        try await Task.sleep(for: .milliseconds(500))
    }

    func owners(_ rex: RexConnection, _ session: SessionID) async throws -> [String] {
        let v = try await rex.call("session.view", ["session_id": .string(session)])
        return (v["windows"]?.array ?? []).flatMap { w in
            (w["layers"]?.array ?? []).flatMap { l in (l["blocks"]?.array ?? []).map { $0["owner"]?.string ?? "-" } }
        }
    }

    @Test func aTabComesBack() async throws {
        try await withRexServer("t-uct") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("tab")
            let lineage = LineageStore(dataDirectory: nil)
            let monitor = makeMonitor(server, lineage: lineage)
            defer { monitor.stop() }
            let first = try await rex.makeSession("work", cwd: cwd, command: ["/bin/sleep", "600"])
            let made = try await rex.call("session.new_window", ["session_id": .string(first.sessionID), "layout": [
                "block": ["flavor": "com.superlogical.terminal.shell",
                          "options": ["cwd": .string(cwd), "shell": "none", "login": false, "command": ["/bin/sleep", "601"]]],
            ]])
            let window = try #require(made["window_id"]?.string)
            let block = try #require(made["block_ids"]?.array?.first?.string)
            let pid = try #require(try await rex.process(session: first.sessionID, block: block).childPID)
            await eventually("both tabs") { monitor.tabs.contains { $0.id == window } && monitor.terminals[block]?.process == "sleep" }
            let c = commands(monitor)

            try await c.perform(.closeTab(window))
            await eventually("tab gone") { !monitor.tabs.contains { $0.id == window } }
            #expect(kill(pid, 0) == 0, "the program runs on while the close is held")
            #expect(c.reopenable.map(\.kind) == [.tab(window)])

            try await watcher(rex, server, cwd: cwd)
            try await c.perform(.reopenClosed)
            await eventually("tab back") { monitor.tabs.contains { $0.id == window } && monitor.terminals[block]?.process == "sleep" }
            #expect(monitor.session(first.sessionID)?.windows.map(\.id) == [try #require(first.windowID), window])
            #expect(c.reopenable.isEmpty)
            #expect(kill(pid, 0) == 0)
            // Given up after the undo made rexside its owner.
            #expect(try await owners(rex, first.sessionID) == ["-", "-"])
            try await Task.sleep(for: .milliseconds(500))
            #expect(lineage.links[window] == nil)
            await rex.close()
        }
    }

    /// A session that isn't the last comes back in its place, its agent with it.
    @Test func aSessionComesBackInItsPlace() async throws {
        try await withRexServer("t-ucs") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("ses")
            let lineage = LineageStore(dataDirectory: nil)
            let monitor = makeMonitor(server, lineage: lineage)
            defer { monitor.stop() }
            let a = try await rex.makeSession("a", cwd: cwd, command: ["/bin/sleep", "600"])
            let b = try await rex.makeAgent("b", cwd: cwd, ["script", "working"])
            let last = try await rex.makeSession("c", cwd: cwd, command: ["/bin/sleep", "602"])
            await eventually("three sessions and the agent") {
                monitor.sessions.map(\.id) == [a.sessionID, b.sessionID, last.sessionID]
                    && monitor.agents.first { $0.id == b.blockID }?.state == .working
            }
            let c = commands(monitor)

            try await c.perform(.closeSession(b.sessionID))
            await eventually("session gone") { monitor.session(b.sessionID) == nil }
            #expect(c.reopenable.map(\.kind) == [.session(b.sessionID)])
            #expect(c.reopenable.map(\.windows) == [[try #require(b.windowID)]])

            try await watcher(rex, server, cwd: cwd)
            try await c.perform(.reopenClosed)
            await eventually("session back in its place, agent working") {
                monitor.sessions.map(\.id).prefix(3) == [a.sessionID, b.sessionID, last.sessionID]
                    && monitor.agents.first { $0.id == b.blockID }?.state == .working
            }
            #expect(c.reopenable.isEmpty)
            try await Task.sleep(for: .milliseconds(500))
            #expect(lineage.links[b.sessionID] == nil)
            await rex.close()
        }
    }
}
