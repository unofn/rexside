import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// `RexMonitor` against a real, isolated Rex server that each test starts and stops itself.
/// Agents are `scripts/fake-agent.py`, run directly as the terminal's program (no shell rc files).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MonitorIntegrationTests {
    @Test func sessionsAppearAndDisappearLive() async throws {
        try await withRexServer("t-ses") { server in
            let rex = try await server.client()
            let dirA = try server.workDir("a"), dirB = try server.workDir("b")
            let before = try await rex.makeSession("before", cwd: dirA)
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            await eventually("connected with the existing session") {
                monitor.connectionState == .connected && monitor.session(before.sessionID) != nil
            }
            let made = try await rex.makeSession("made-later", cwd: dirB)
            await eventually("new session listed") { monitor.session(made.sessionID)?.label == "made-later" }
            #expect(monitor.sessions.map(\.id) == [before.sessionID, made.sessionID])
            // Every terminal block gets a cwd, agent or not.
            await eventually("cwd of both blocks") {
                monitor.cwds[before.blockID] == CanonicalPath.of(dirA) && monitor.cwds[made.blockID] == CanonicalPath.of(dirB)
            }
            _ = try await rex.call("session.set_label", ["session_id": .string(made.sessionID), "label": "renamed"])
            await eventually("label change") { monitor.session(made.sessionID)?.label == "renamed" }
            try await rex.destroy(before.sessionID)
            await eventually("destroyed session gone") { monitor.session(before.sessionID) == nil }
            #expect(monitor.cwds[before.blockID] == nil)
            #expect(monitor.agents.isEmpty)
            await rex.close()
        }
    }

    @Test func agentStatesKindMessageOrderAndWait() async throws {
        try await withRexServer("t-sta") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("agents")
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let log = TransitionLog(monitor)
            await eventually("connected") { monitor.connectionState == .connected }

            let idle = try await rex.makeAgent("idle", cwd: cwd, ["script", "idle", "--app", "a-idle"])
            let working = try await rex.makeAgent("working", cwd: cwd, ["script", "working", "--app", "a-working"])
            let error = try await rex.makeAgent("error", cwd: cwd, ["script", "error", "--app", "a-error"])
            let done = try await rex.makeAgent("done", cwd: cwd, ["script", "done", "--app", "a-done"])
            let blocked = try await rex.makeAgent("blocked", cwd: cwd,
                                                  ["script", "blocked/question", "--app", "a-blocked", "--msg", "选 A 还是 B？"])
            await eventually("five agents") { monitor.agents.count == 5 }
            #expect(monitor.agents.map(\.id) == [blocked.blockID, done.blockID, error.blockID, working.blockID, idle.blockID])
            #expect(monitor.agents.map(\.state) == [.blocked, .done, .error, .working, .idle])
            let b = try #require(monitor.agents.first)
            #expect(b.status.kind == .question)
            #expect(b.status.msg == "选 A 还是 B？")
            #expect(b.status.app == "a-blocked")
            #expect(b.sessionLabel == "blocked")
            #expect(b.location == blocked)
            #expect(b.since == b.status.updatedAt)
            #expect(abs(b.since.timeIntervalSinceNow) < 10)
            // The monitor was running before the agents reported: each one is a transition from nothing.
            #expect(log.of(blocked.blockID).map(\.1) == [.blocked])
            #expect(log.of(blocked.blockID).first?.0 == nil)
            // Last lines show the agent's own output, and cwd is known.
            await eventually("last lines of the done agent") { monitor.lastLines[done.blockID]?.last == "[1] done: 改好了，等你看" }
            #expect(monitor.agents.first { $0.id == done.blockID }?.lastLines.last == "[1] done: 改好了，等你看")
            await eventually("cwd of the agent") { monitor.agents.first { $0.id == done.blockID }?.cwd == CanonicalPath.of(cwd) }
            await rex.close()
        }
    }

    @Test func waitStartsWhenTheStateChangesNotOnRepeats() async throws {
        try await withRexServer("t-wai") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("w")
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let log = TransitionLog(monitor)
            await eventually("connected") { monitor.connectionState == .connected }
            // Reports working, then working again; blocked, then done.
            let repeats = try await rex.makeAgent("repeat", cwd: cwd, ["script", "working:1.2,working"])
            let changes = try await rex.makeAgent("change", cwd: cwd, ["script", "blocked:1.2,done"])
            await eventually("both agents") { monitor.agents.count == 2 }
            let firstWorking = try #require(monitor.agents.first { $0.id == repeats.blockID }?.since)
            let firstBlocked = try #require(monitor.agents.first { $0.id == changes.blockID }?.since)
            await eventually("second reports", timeout: .seconds(5)) {
                (monitor.records[repeats.blockID]?[""]?.updatedAt ?? .distantPast) > firstWorking
                    && monitor.agents.first { $0.id == changes.blockID }?.state == .done
            }
            let r = try #require(monitor.agents.first { $0.id == repeats.blockID })
            #expect(r.since == firstWorking, "a repeated report must not reset the wait")
            let c = try #require(monitor.agents.first { $0.id == changes.blockID })
            #expect(c.since > firstBlocked)
            #expect(c.since == c.status.updatedAt)
            #expect(log.of(repeats.blockID).count == 1)
            let t = log.all.filter { $0.agent.id == changes.blockID }
            #expect(t.map(\.from) == [nil, .blocked])
            #expect(t.map(\.to) == [.blocked, .done])
            await rex.close()
        }
    }

    @Test func agentExitingWhileWorkingIsRemoved() async throws {
        try await withRexServer("t-rem") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("r")
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let log = TransitionLog(monitor)
            await eventually("connected") { monitor.connectionState == .connected }
            let shell = try await rex.makeSession("shell", cwd: cwd)
            try await Task.sleep(for: .milliseconds(300))
            try await rex.type("/usr/bin/python3 \(RexTestServer.fakeAgent) script working:1.5 --exit\r", shell)
            await eventually("working") { monitor.agents.first?.state == .working }
            // Gone once the program is no longer in the foreground (program_status_removed).
            await eventually("removed after exit", timeout: .seconds(6)) { monitor.agents.isEmpty }
            // The exited process can drop it before the server's program_status_removed arrives.
            await eventually("record removed") { monitor.records[shell.blockID] == nil }
            #expect(monitor.session(shell.sessionID) != nil)
            let t = log.all.filter { $0.agent.id == shell.blockID }
            #expect(t.map(\.to) == [.working, nil])
            #expect(t.last?.endsRound == true)
            await rex.close()
        }
    }

    @Test func outputIsNotReReadWhilePaused() async throws {
        try await withRexServer("t-pau") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("p")
            let agent = try await rex.makeAgent("p", cwd: cwd, ["script", "working"])
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            await eventually("agent working with its output read") {
                monitor.agents.first { $0.id == agent.blockID }?.state == .working && monitor.lastLines[agent.blockID] != nil
            }
            monitor.outputRefreshPaused = true
            // The terminal echoes typed text: new output without a state change.
            try await rex.type("PING-PAUSED", agent)
            try await Task.sleep(for: .milliseconds(1200))  // four refresh periods
            #expect(!(monitor.lastLines[agent.blockID] ?? []).joined().contains("PING-PAUSED"))
            monitor.outputRefreshPaused = false
            await eventually("re-read right after un-pausing", timeout: .seconds(3)) {
                (monitor.lastLines[agent.blockID] ?? []).joined().contains("PING-PAUSED")
            }
            await rex.close()
        }
    }

    @Test func lastLinesOfAHugeScrollback() async throws {
        try await withRexServer("t-big") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("big")
            // About 1.16 MB of CJK lines, more than one control message (1 MiB) can carry.
            let agent = try await rex.makeAgent("big", cwd: cwd, ["script", "done", "--flood", "10000"])
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let expected = ["009998 " + String(repeating: "中文字符测试", count: 6),
                            "009999 " + String(repeating: "中文字符测试", count: 6),
                            "TAIL-END 最后一行 10000", "[1] done: 改好了，等你看"]
            await eventually("tail of the big output", timeout: .seconds(15)) { monitor.lastLines[agent.blockID] == expected }
            let head = try await rex.blockCall("com.superlogical.terminal.format", session: agent.sessionID, block: agent.blockID,
                                               args: ["format": "text", "max_bytes": 64])
            #expect((head["total"]?.int ?? 0) > 1 << 20)
            // Starting the tail read 0, 1 and 2 bytes into a 3-byte character gives the same lines.
            for tail in [8190, 8191, 8192, 8193, 1000, 1001, 1002] {
                let lines = try await rex.lastLines(session: agent.sessionID, block: agent.blockID, count: 4, tailBytes: tail)
                #expect(lines == expected, "tailBytes \(tail)")
                #expect(!lines.joined().contains("\u{FFFD}"))
            }
            await rex.close()
        }
    }

    @Test func reconnectsAfterServerStopAndRestart() async throws {
        try await withRexServer("t-rst") { server in
            var rex = try await server.client()
            let cwd = try server.workDir("x")
            let old = try await rex.makeAgent("old", cwd: cwd, ["script", "blocked"])
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            // Stopping the server ends its programs, which may count as exited just before the monitor sees
            // the disconnect. This test is about the connection, so programs stay alive here.
            monitor.processAlive = { _ in true }
            let log = TransitionLog(monitor)
            await eventually("old agent") { monitor.agents.first?.id == old.blockID }
            await rex.close()
            log.clear() // the agent may have reported after the monitor's first read

            await server.stop()
            await eventually("disconnected") {
                if case .disconnected = monitor.connectionState { return true } else { return false }
            }
            #expect(monitor.connection == nil)
            // While disconnected the last known state stays.
            #expect(monitor.agents.map(\.id) == [old.blockID])

            try await server.start()
            await eventually("reconnected", timeout: .seconds(10)) { monitor.connectionState == .connected }
            // Restarted with --restore=false: the old session is gone, and that's not a transition.
            await eventually("old state dropped") { monitor.sessions.isEmpty && monitor.agents.isEmpty }
            #expect(log.all.isEmpty)
            #expect(monitor.cwds.isEmpty && monitor.lastLines.isEmpty)

            rex = try await server.client()
            let fresh = try await rex.makeAgent("fresh", cwd: cwd, ["script", "error"])
            await eventually("live again") { monitor.agents.first?.id == fresh.blockID && monitor.agents.first?.state == .error }
            #expect(log.of(fresh.blockID).map(\.1) == [.error])
            await rex.close()
        }
    }

    @Test func reconnectRereadsStateWithoutTransitionsAndKeepsWaitStart() async throws {
        try await withRexServer("t-rec") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("y")
            let steady = try await rex.makeAgent("steady", cwd: cwd, ["script", "blocked"])
            let chat = try await rex.makeAgent("chat", cwd: cwd, ["interactive", "--work", "0.2"])
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let log = TransitionLog(monitor)
            await eventually("two agents") { monitor.agents.count == 2 && monitor.agents.allSatisfy { $0.state != .working } }
            let steadySince = try #require(monitor.agents.first { $0.id == steady.blockID }?.since)
            #expect(monitor.agents.first { $0.id == chat.blockID }?.state == .idle)
            log.clear() // the agents may have reported after the monitor's first read

            monitor.reconnectDelay = .seconds(2)
            monitor.reconnectMaxDelay = .seconds(2)
            await monitor.dropConnection()
            await eventually("disconnected") {
                if case .disconnected = monitor.connectionState { return true } else { return false }
            }
            // While rexside isn't looking, the chat agent works and finishes.
            try await rex.type("go\r", chat)
            await eventually("reconnected", timeout: .seconds(6)) { monitor.connectionState == .connected }
            await eventually("chat read as done") { monitor.agents.first { $0.id == chat.blockID }?.state == .done }
            #expect(log.all.isEmpty, "state read on reconnect is not a transition")
            #expect(monitor.agents.first { $0.id == steady.blockID }?.since == steadySince)
            // Events after the reconnect are transitions again.
            try await rex.type("again\r", chat)
            await eventually("working → done after reconnect") { log.of(chat.blockID).count == 2 }
            #expect(log.of(chat.blockID).map(\.1) == [.working, .done])
            await rex.close()
        }
    }
}
