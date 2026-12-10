import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// The tab layer against a real, isolated Rex server (see `RexTestServer`): every terminal's process,
/// directory and title (`RexMonitor.terminals`), the tab rows built from them, and `RexCommands` end to end.
/// Shells are `zsh -f` (no rc files) unless a command makes Rex's default one; agents are the fake agent.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TabsIntegrationTests {
    /// A program (not a shell) that sets the terminal's title, then waits.
    func titleScript(_ server: RexTestServer, title: String) throws -> String {
        let path = try server.workDir("bin") + "/settitle.py"
        let code = "import sys, time\nsys.stdout.write(\"\\033]2;\(title)\\007\")\nsys.stdout.flush()\ntime.sleep(30)\n"
        try code.write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    func tab(_ monitor: RexMonitor, _ window: WindowID?) -> TabItem? { monitor.tabs.first { $0.id == window } }

    @Test func everyTerminalsProcessDirectoryAndTitle() async throws {
        try await withRexServer("t-trm") { server in
            let rex = try await server.client()
            let dirA = try server.workDir("a"), dirB = try server.workDir("b")
            let sub = try server.workDir("b/sub")
            let script = try titleScript(server, title: "✳ Build")

            // A shell that set a title before rexside connects: read with `process` and `title`.
            let pre = try await rex.makeSession("pre", cwd: dirA, windowLabel: nil)
            try await rex.type("printf '\\e]2;hello\\a'\r", pre)
            let deadline = ContinuousClock.now + .seconds(5)
            while (try? await rex.terminalTitle(session: pre.sessionID, block: pre.blockID))?.title.title != "hello" {
                try #require(ContinuousClock.now < deadline, "zsh never set its title")
                try await Task.sleep(for: .milliseconds(50))
            }
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            await eventually("the shell's process, directory and title") {
                monitor.terminals[pre.blockID] == TerminalInfo(process: "zsh", cwd: CanonicalPath.of(dirA), title: "hello", titleOwner: "zsh")
            }
            // Named like Rex.app names a shell tab: the title zsh set doesn't count.
            let t = try #require(tab(monitor, pre.windowID))
            #expect(t.title == "zsh")
            #expect(t.detail == RexNaming.abbreviatingHome(CanonicalPath.of(dirA), home: NSHomeDirectory()))
            #expect(t.programs == [.shell])
            #expect(t.agents.isEmpty && monitor.agents.isEmpty)

            // A shell made later.
            let live = try await rex.makeSession("live", cwd: dirB, windowLabel: nil)
            await eventually("the new shell") {
                monitor.terminals[live.blockID]?.process == "zsh" && monitor.terminals[live.blockID]?.cwd == CanonicalPath.of(dirB)
            }

            // Another program in front (`process_changed`), then the shell again.
            try await rex.type("sleep 30\r", live)
            await eventually("sleep in front") { tab(monitor, live.windowID)?.title == "sleep" }
            #expect(tab(monitor, live.windowID)?.programs == [.other("sleep")])
            try await rex.type("\u{03}", live)
            await eventually("the shell in front again") { tab(monitor, live.windowID)?.title == "zsh" }

            // A program's own title names the tab (`title_changed`); once it exited, the shell does again.
            try await rex.type("/usr/bin/python3 \(script)\r", live)
            // Rex reports the title and the new process separately, in either order.
            await eventually("the program's title") {
                tab(monitor, live.windowID)?.title == "Build" && monitor.terminals[live.blockID]?.process == "settitle.py"
            }
            let info = try #require(monitor.terminals[live.blockID])
            #expect(info.title == "✳ Build")
            #expect(info.titleOwner != nil && !RexNaming.isShell(info.titleOwner))
            try await rex.type("\u{03}", live)
            if !(await eventually("back to the shell") { tab(monitor, live.windowID)?.title == "zsh" }) {
                // Seen only under load (full parallel runs): what Rex says against what the monitor has.
                let server = try? await rex.process(session: live.sessionID, block: live.blockID)
                let trace = (monitor.processTrace[live.blockID] ?? []).joined(separator: " | ")
                Issue.record(Comment(rawValue: "monitor: \(String(describing: monitor.terminals[live.blockID])); Rex: \(String(describing: server)); trace: \(trace)"))
            }
            #expect(monitor.terminals[live.blockID]?.title == "✳ Build")

            // A directory a shell reports (`pwd_changed`, OSC 7) without any process change.
            try await rex.type("cd sub; printf '\\e]7;file://localhost%s\\a' \"$PWD\"\r", live)
            await eventually("the new directory") { monitor.terminals[live.blockID]?.cwd == CanonicalPath.of(sub) }
            #expect(monitor.cwds[live.blockID] == CanonicalPath.of(sub))

            // Closed terminals are forgotten.
            try await rex.destroy(live.sessionID)
            await eventually("closed terminal forgotten") { monitor.terminals[live.blockID] == nil }
            #expect(monitor.terminals[pre.blockID] != nil)

            // After a reconnect everything is read again.
            await monitor.dropConnection()
            await eventually("reconnected") { monitor.connectionState == .connected && monitor.terminals[pre.blockID]?.process == "zsh" }
            #expect(monitor.terminals[pre.blockID]?.title == "hello")
            await rex.close()
        }
    }

    /// A shell that keeps reporting its directory gets at most one `process` read per
    /// `processReadInterval`, not one per report (checked to fail with the interval set to zero).
    @Test func directoryReportsDontStormTheServer() async throws {
        try await withRexServer("t-thr") { server in
            let rex = try await server.client()
            let dir = try server.workDir("d")
            _ = try server.workDir("d/sub")
            let end = try server.workDir("d/end")
            let at = try await rex.makeSession("busy", cwd: dir, windowLabel: nil)
            let monitor = makeMonitor(server)
            monitor.processReadInterval = .milliseconds(500)
            defer { monitor.stop() }
            await eventually("the shell") { monitor.terminals[at.blockID]?.cwd == CanonicalPath.of(dir) }
            try await Task.sleep(for: .milliseconds(600))
            let before = monitor.processReadCount
            let started = ContinuousClock.now
            // 31 directory reports about 50ms apart (the server passes on one per change), then the last one.
            let osc7 = "printf '\\e]7;file://localhost%s\\a' \"$PWD\""
            try await rex.type("for i in {1..15}; do cd sub; \(osc7); sleep 0.05; cd ..; \(osc7); sleep 0.05; done; cd end; \(osc7)\r", at)
            await eventually("the last directory") { monitor.terminals[at.blockID]?.cwd == CanonicalPath.of(end) }
            let took = ContinuousClock.now - started
            try await Task.sleep(for: .seconds(1))
            let reads = monitor.processReadCount - before
            // At most one read per 500ms, plus the first one.
            let allowed = Int(took / .milliseconds(500)) + 2
            #expect(reads >= 1)
            #expect(reads <= allowed, "\(reads) process reads in \(took) for 31 directory reports")
            #expect(reads < 31)
            #expect(monitor.terminals[at.blockID]?.cwd == CanonicalPath.of(end))
            await rex.close()
        }
    }

    /// A split tab is one row: named after its focused pane, icons stacked focused first.
    @Test func splitTabFollowsItsFocusedPane() async throws {
        try await withRexServer("t-spl") { server in
            let rex = try await server.client()
            let dir = try server.workDir("s")
            let shell = try await rex.makeSession("split", cwd: dir, windowLabel: nil)
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            await eventually("the shell") { monitor.terminals[shell.blockID]?.process == "zsh" }
            let r = try await rex.call("session.new_split", [
                "session_id": .string(shell.sessionID), "anchor_id": .string(shell.blockID), "direction": "horizontal",
                "side": "after", "focus": true,
                "layout": ["block": ["flavor": "com.superlogical.terminal.shell", "options": [
                    "cwd": .string(dir), "shell": "none", "login": false,
                    "command": ["/usr/bin/python3", .string(RexTestServer.fakeAgent), "script", "working", "--app", "claude",
                                "--title", "✳ 修登录"],
                ]]],
            ])
            let agentBlock = try #require(r["block_ids"]?.array?.first?.string)
            // Its title and its status arrive separately; wait for both.
            await eventually("the agent's pane leads the tab") {
                tab(monitor, shell.windowID)?.title == "修登录" && tab(monitor, shell.windowID)?.state == .working
            }
            var t = try #require(tab(monitor, shell.windowID))
            #expect(monitor.tabs.filter { $0.sessionID == shell.sessionID }.count == 1)
            #expect(t.blocks == [shell.blockID, agentBlock])
            #expect(t.focusedBlock == agentBlock)
            #expect(t.programs == [.claude, .shell])
            #expect(t.agents.map(\.id) == [agentBlock])
            #expect(t.state == .working)

            // Focus the shell: the row is named after it, its icon first; the state is still the agent's.
            _ = try await rex.call("session.focus_block", ["session_id": .string(shell.sessionID), "block_id": .string(shell.blockID)])
            await eventually("the shell leads the tab") { tab(monitor, shell.windowID)?.title == "zsh" }
            t = try #require(tab(monitor, shell.windowID))
            #expect(t.programs == [.shell, .claude])
            #expect(t.state == .working)
            #expect(t.location?.blockID == shell.blockID)

            // The agent's pane closes: forgotten, one icon left.
            _ = try await rex.call("block.close", ["session_id": .string(shell.sessionID), "block_id": .string(agentBlock)])
            await eventually("pane gone") { monitor.terminals[agentBlock] == nil && tab(monitor, shell.windowID)?.programs == [.shell] }
            #expect(tab(monitor, shell.windowID)?.agents.isEmpty == true)
            await rex.close()
        }
    }

    /// Every server-side `RexCommand` on an isolated server, checked with the API afterwards. New tabs and
    /// sessions run Rex's default shell, as Rex.app's own + and New Session do.
    @Test func commandsEndToEnd() async throws {
        try await withRexServer("t-cmd") { server in
            let rex = try await server.client()
            let dirA = try server.workDir("a"), dirB = try server.workDir("b")
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let app = FakeRexApp(runningPID: nil)
            let commands = RexCommands(monitor: monitor, caller: nil, sessions: { [weak monitor] in monitor?.sessions ?? [] },
                                       app: app, isDefaultServer: false)
            await eventually("connected") { monitor.connectionState == .connected }

            // New session with one tab in dirA.
            try await commands.perform(.newSession(label: "made", cwd: dirA))
            let sid = try #require(try await rex.listSessions().first { $0.1 == "made" }?.0)
            var view = try await rex.view(session: sid)
            #expect(view.windows.count == 1)
            let first = try #require(view.windows.first)
            let firstBlock = try #require(first.blocks.first?.id)
            await eventually("its shell in dirA") { monitor.terminals[firstBlock]?.cwd == CanonicalPath.of(dirA) }

            // New tabs at the end; the new one is the active tab, like Rex's +.
            try await commands.perform(.newTab(session: sid, cwd: dirB))
            view = try await rex.view(session: sid)
            #expect(view.windows.count == 2)
            let second = view.windows[1]
            let secondBlock = try #require(second.blocks.first?.id)
            #expect(view.activeWindowID == second.id)
            await eventually("its shell in dirB") { monitor.terminals[secondBlock]?.cwd == CanonicalPath.of(dirB) }
            try await commands.perform(.newTab(session: sid, cwd: nil))
            view = try await rex.view(session: sid)
            let third = try #require(view.windows.last)
            #expect(view.windows.map(\.id) == [first.id, second.id, third.id])
            await eventually("three tabs") { monitor.session(sid)?.windows.count == 3 }

            // Rename, then back to Rex's own name.
            try await commands.perform(.renameTab(second.id, "build"))
            #expect(try await rex.view(session: sid).windows[1].label == "build")
            await eventually("renamed row") { tab(monitor, second.id)?.title == "build" }
            try await commands.perform(.renameTab(second.id, nil))
            #expect(try await rex.view(session: sid).windows[1].label == "Window " + second.id.suffix(8))
            await eventually("Rex's name again") { tab(monitor, second.id)?.title != "build" }

            // Move up, past the top (nothing happens), then down past the end.
            func order() async throws -> [WindowID] { try await rex.view(session: sid).windows.map(\.id) }
            try await commands.perform(.moveTab(third.id, by: -1))
            #expect(try await order() == [first.id, third.id, second.id])
            try await commands.perform(.moveTab(first.id, by: -1))
            #expect(try await order() == [first.id, third.id, second.id])
            try await commands.perform(.moveTab(first.id, by: 5))
            #expect(try await order() == [third.id, second.id, first.id])
            try await commands.perform(.moveTab(second.id, by: 1))
            #expect(try await order() == [third.id, first.id, second.id])
            await eventually("rows in the new order") {
                monitor.tabs.filter { $0.sessionID == sid }.map(\.id) == [third.id, first.id, second.id]
            }

            // Close a tab.
            try await commands.perform(.closeTab(second.id))
            #expect(try await order() == [third.id, first.id])
            await eventually("closed tab forgotten") { tab(monitor, second.id) == nil && monitor.terminals[secondBlock] == nil }

            // Rename the session, then close it.
            try await commands.perform(.renameSession(sid, "renamed"))
            #expect(try await rex.listSessions().first { $0.0 == sid }?.1 == "renamed")
            await eventually("renamed session") { monitor.session(sid)?.label == "renamed" }
            try await commands.perform(.closeSession(sid))
            #expect(try await rex.listSessions().contains { $0.0 == sid } == false)
            await eventually("closed session gone") { monitor.session(sid) == nil && monitor.terminals[firstBlock] == nil }

            // A new session without a label: Rex picks one.
            try await commands.perform(.newSession(label: nil, cwd: nil))
            let sessions = try await rex.listSessions()
            #expect(sessions.count == 1)
            #expect(sessions.first?.1.isEmpty == false)
            let other = try await rex.view(session: try #require(sessions.first?.0))
            #expect(other.windows.count == 1)

            // Gone things fail clearly.
            await #expect(throws: ServiceError.notFound("the tab")) { try await commands.perform(.closeTab(second.id)) }
            await #expect(throws: ServiceError.notFound("the session")) { try await commands.perform(.closeSession(sid)) }

            // Rex.app's client actions: an isolated server has no Rex.app client.
            for command: RexCommand in [.setMuted(third.id, true), .setUnread(third.id, true), .showCommandPalette] {
                await #expect(throws: ServiceError.rexAppNotRunning) { try await commands.perform(command) }
            }
            #expect(app.activations == 0 && app.launches == 0)
            await rex.close()
        }
    }

    /// Dragging against the real server: reorder within a session, move a tab with its program into another
    /// session (the session it leaves empty closes), reorder sessions.
    @Test func dragTabsAndSessions() async throws {
        try await withRexServer("t-drag") { server in
            let rex = try await server.client()
            let cwd = try server.workDir("d")
            let a = try await rex.makeSession("a", cwd: cwd)
            let b = try await rex.makeSession("b", cwd: cwd)
            let c = try await rex.makeSession("c", cwd: cwd)
            let monitor = makeMonitor(server)
            defer { monitor.stop() }
            let commands = RexCommands(monitor: monitor)
            await eventually("three sessions") { monitor.sessions.count == 3 }
            let a1 = try #require(a.windowID), b1 = try #require(b.windowID), c1 = try #require(c.windowID)
            try await commands.perform(.newTab(session: a.sessionID, cwd: nil))
            await eventually("two tabs in a") { monitor.session(a.sessionID)?.windows.count == 2 }
            let a2 = try #require(monitor.session(a.sessionID)?.windows.last?.id)

            func order(_ s: SessionID) async throws -> [WindowID] { try await rex.view(session: s).windows.map(\.id) }
            try await commands.perform(.placeTab(a2, session: a.sessionID, before: a1))
            #expect(try await order(a.sessionID) == [a2, a1])

            // Into b, in front of its tab: same window, same block, still running.
            try await commands.perform(.placeTab(a2, session: b.sessionID, before: b1))
            #expect(try await order(b.sessionID) == [a2, b1])
            #expect(try await order(a.sessionID) == [a1])
            await eventually("the row in b") { monitor.tabs.first { $0.id == a2 }?.sessionID == b.sessionID }

            // c's only tab into b: c closes.
            try await commands.perform(.placeTab(c1, session: b.sessionID, before: nil))
            #expect(try await order(b.sessionID) == [a2, b1, c1])
            #expect(try await rex.listSessions().contains { $0.0 == c.sessionID } == false)
            await eventually("c gone") { monitor.session(c.sessionID) == nil }

            try await commands.perform(.moveSession(b.sessionID, before: a.sessionID))
            #expect(try await rex.listSessions().map(\.0) == [b.sessionID, a.sessionID])
            await eventually("sessions reordered") { monitor.sessions.map(\.id) == [b.sessionID, a.sessionID] }
            await rex.close()
        }
    }

}
