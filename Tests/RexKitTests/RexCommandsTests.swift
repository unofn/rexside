import Foundation
import Observation
import Testing
import RexsideCore
@testable import RexKit

/// The exact requests `RexCommands` sends, against `FakeRex` (no server, no Rex.app).
@MainActor
@Suite struct RexCommandsTests {
    let sessions = [
        RexSession(id: "session:s", label: "work", windows: [
            RexWindow(id: "window:1", label: "Window 00000001"),
            RexWindow(id: "window:2", label: "build"),
            RexWindow(id: "window:3", label: "Window 00000003"),
        ]),
        RexSession(id: "session:t", label: "other", windows: [RexWindow(id: "window:9")]),
    ]

    /// `session.view` of session:s with its windows in `order`.
    func view(_ order: [String]) -> JSONValue {
        ["session_id": "session:s", "label": "work", "revision": 7,
         "windows": .array(order.map { ["window_id": .string($0), "label": "x", "layers": []] })]
    }

    func commands(_ rex: FakeRex, app: FakeRexApp = FakeRexApp(runningPID: nil)) -> RexCommands {
        let s = sessions
        return RexCommands(monitor: nil, caller: rex, sessions: { s }, app: app, isDefaultServer: false)
    }

    func calls(_ rex: FakeRex) async -> [FakeRex.Call] { await rex.calls }

    // MARK: Server-side commands, by ID

    /// The server calls, without the lookups of Rex.app that follow a new tab or session (none connected here).
    func serverCalls(_ rex: FakeRex) async -> [FakeRex.Call] { await calls(rex).filter { $0.method != "client.list" } }

    @Test func newTabInADirectory() async throws {
        let rex = FakeRex()
        try await commands(rex).perform(.newTab(session: "session:s", cwd: "/tmp/x"))
        #expect(await serverCalls(rex) == [.init(method: "session.new_window", payload: [
            "session_id": "session:s",
            "layout": ["block": ["flavor": "com.superlogical.terminal.shell", "options": ["cwd": "/tmp/x"]]],
        ])])
    }

    @Test func newTabWithoutADirectory() async throws {
        let rex = FakeRex()
        try await commands(rex).perform(.newTab(session: "session:s", cwd: nil))
        try await commands(rex).perform(.newTab(session: "session:s", cwd: ""))
        let layout: JSONValue = ["block": ["flavor": "com.superlogical.terminal.shell"]]
        #expect(await serverCalls(rex).map(\.payload) == [["session_id": "session:s", "layout": layout],
                                                    ["session_id": "session:s", "layout": layout]])
    }

    /// Undoable, like a person's close in Rex: the server holds it only for a client attached to the session.
    @Test func closeTabNamesItsSessionAndWindow() async throws {
        let rex = FakeRex()
        let c = commands(rex)
        try await c.perform(.closeTab("window:9"))
        #expect(await calls(rex) == [
            .init(method: "session.attach", payload: ["session_id": "session:t"]),
            .init(method: "session.close_window", payload: ["session_id": "session:t", "window_id": "window:9", "undoable": true]),
        ])
        #expect(c.reopenable.map(\.kind) == [.tab("window:9")])
        #expect(c.reopenable.map(\.windows) == [["window:9"]])
    }

    /// Detaching would free what the server holds, so rexside stays attached until the hold is over: the last
    /// close in the session decides. A destroyed session detaches everyone by itself.
    @Test func staysAttachedUntilTheLastHoldInTheSessionIsOver() async throws {
        let rex = FakeRex()
        let c = commands(rex)
        c.leaveAfter = .seconds(2)
        try await c.perform(.closeTab("window:1"))
        try await Task.sleep(for: .seconds(1))
        try await c.perform(.closeTab("window:2"))
        // Past the first close's 2 s, a second before the second's.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(await rex.methods.filter { $0 == "session.detach" }.isEmpty)
        try await Task.sleep(for: .milliseconds(1500))
        #expect(await calls(rex).filter { $0.method == "session.detach" } == [.init(method: "session.detach", payload: ["session_id": "session:s"])])
        try await c.perform(.closeSession("session:t"))
        try await Task.sleep(for: .milliseconds(1500))
        #expect(await rex.methods.filter { $0 == "session.detach" }.count == 1)
    }

    /// The sidebar redraws its undo bar from this: the first close must be seen too.
    @Test func reopenableIsObservable() async throws {
        let c = commands(FakeRex())
        final class Flag: @unchecked Sendable { var changed = false }
        let flag = Flag()
        withObservationTracking { _ = c.reopenable } onChange: { flag.changed = true }
        try await c.perform(.closeTab("window:1"))
        #expect(flag.changed)
    }

    /// A tab held in a session that then closed for good (dragging its last tab away, Rex.app) isn't offered;
    /// while rexside holds the session itself, it is.
    @Test func tabsOfAGoneSessionAreNotOffered() async throws {
        var live = sessions
        let s = { live }
        let c = RexCommands(monitor: nil, caller: FakeRex(), sessions: { s() }, app: FakeRexApp(runningPID: nil), isDefaultServer: false)
        try await c.perform(.closeTab("window:1"))
        try await c.perform(.closeSession("session:t"))
        live.removeAll { $0.id == "session:t" }
        #expect(c.reopenable.map(\.kind) == [.tab("window:1"), .session("session:t")])
        live.removeAll { $0.id == "session:s" }
        #expect(c.reopenable.map(\.kind) == [.session("session:t")])
    }

    /// Offered a little less long than the server holds it.
    @Test func closesAreOfferedForAWhile() async throws {
        let c = commands(FakeRex())
        c.offerFor = .milliseconds(100)
        try await c.perform(.closeTab("window:1"))
        #expect(c.reopenable.count == 1)
        try await Task.sleep(for: .milliseconds(400))
        #expect(c.reopenable.isEmpty)
    }

    /// A close the server refused leaves the session at once (nothing is held there).
    @Test func aFailedCloseLeavesTheSession() async throws {
        let rex = FakeRex(errors: ["session.close_window": RexAPIError(code: "not_found", message: "no window", status: 404)])
        let c = commands(rex)
        await #expect(throws: (any Error).self) { try await c.perform(.closeTab("window:1")) }
        #expect(await rex.methods == ["session.attach", "session.close_window", "session.detach"])
        #expect(c.reopenable.isEmpty)
    }

    /// The tab comes back owned by rexside; its blocks are given up, and Rex.app is asked to show it.
    @Test func reopenATab() async throws {
        let view: JSONValue = ["session_id": "session:s", "label": "work", "revision": 9, "windows": [
            ["window_id": "window:2", "layers": [["blocks": [["block_id": "block:a"], ["block_id": "block:b"]]]]],
        ]]
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex", pid: 5)]]],
                          answers: ["client.undo_close": ["session_id": "session:s", "window_id": "window:2", "block_id": "block:a"],
                                    "session.view": view])
        let c = commands(rex, app: FakeRexApp(runningPID: 5))
        try await c.perform(.closeTab("window:1"))
        try await c.perform(.closeTab("window:2"))
        let before = await rex.calls.count
        try await c.perform(.reopenClosed)
        let after = Array(await calls(rex).dropFirst(before))
        #expect(after == [
            .init(method: "client.undo_close", payload: [:]),
            .init(method: "session.view", payload: ["session_id": "session:s"]),
            .init(method: "session.disown_block", payload: ["session_id": "session:s", "block_ids": ["block:a", "block:b"]]),
            .init(method: "client.list", payload: ["kinds": ["app"]]),
            .init(method: "client.perform", payload: ["client_id": "client:rex", "action": "session.select",
                                                      "args": ["session_id": "session:s", "window_id": "window:2"]]),
        ])
        #expect(c.reopenable.map(\.kind) == [.tab("window:1")])
    }

    /// A session comes back with nobody attached and no owners: nothing to give up.
    @Test func reopenASession() async throws {
        let rex = FakeRex(answers: ["client.undo_close": ["session_id": "session:t", "window_id": "window:9"]])
        let c = commands(rex)
        try await c.perform(.closeSession("session:t"))
        #expect(c.reopenable.map(\.windows) == [["window:9"]])
        try await c.perform(.reopenClosed)
        #expect(await rex.methods == ["session.attach", "session.destroy", "client.undo_close", "client.list"])
        #expect(c.reopenable.isEmpty)
    }

    /// Nothing left on the server (or nothing closed): nothing is offered any more.
    @Test func nothingToReopen() async throws {
        let rex = FakeRex(errors: ["client.undo_close": RexAPIError(code: "not_found", message: "nothing to undo", status: 404)])
        let c = commands(rex)
        let nothing = ServiceError.failed("It can't be reopened any more")
        await #expect(throws: nothing) { try await c.perform(.reopenClosed) }
        #expect(await rex.calls.isEmpty)
        try await c.perform(.closeTab("window:1"))
        await #expect(throws: nothing) { try await c.perform(.reopenClosed) }
        #expect(c.reopenable.isEmpty)
    }

    @Test func renameTabAndBackToRexsName() async throws {
        let rex = FakeRex()
        let c = commands(rex)
        try await c.perform(.renameTab("window:2", "  tests  "))
        try await c.perform(.renameTab("window:2", nil))
        try await c.perform(.renameTab("window:2", " "))
        #expect(await calls(rex) == [
            .init(method: "session.set_window_label", payload: ["session_id": "session:s", "window_id": "window:2", "label": "tests"]),
            .init(method: "session.set_window_label", payload: ["session_id": "session:s", "window_id": "window:2", "label": ""]),
            .init(method: "session.set_window_label", payload: ["session_id": "session:s", "window_id": "window:2", "label": ""]),
        ])
    }

    /// Dragging: within a session `session.move_window`; into another one `session.transfer_window`, and a
    /// session it leaves empty closes.
    @Test func placeTabAndMoveSession() async throws {
        // Rex says session:s still has tabs after one left.
        let rex = FakeRex(answers: ["session.view": view(["window:1", "window:3"])])
        let c = commands(rex)
        try await c.perform(.placeTab("window:3", session: "session:s", before: "window:1"))
        try await c.perform(.placeTab("window:1", session: "session:s", before: nil))
        try await c.perform(.placeTab("window:2", session: "session:s", before: "window:2"))
        try await c.perform(.placeTab("window:2", session: "session:t", before: "window:9"))
        try await c.perform(.moveSession("session:t", before: "session:s"))
        try await c.perform(.moveSession("session:s", before: nil))
        try await c.perform(.moveSession("session:s", before: "session:s"))
        #expect(await calls(rex) == [
            .init(method: "session.move_window", payload: ["session_id": "session:s", "window_id": "window:3", "before_window_id": "window:1"]),
            .init(method: "session.move_window", payload: ["session_id": "session:s", "window_id": "window:1"]),
            .init(method: "session.transfer_window", payload: ["session_id": "session:s", "window_id": "window:2",
                                                               "to_session_id": "session:t", "before_window_id": "window:9"]),
            .init(method: "session.view", payload: ["session_id": "session:s"]),
            .init(method: "session.move", payload: ["session_id": "session:t", "before_session_id": "session:s"]),
            .init(method: "session.move", payload: ["session_id": "session:s"]),
        ])
    }

    /// The session a tab leaves closes only when Rex, asked afresh, says it has no tabs left (one opened since
    /// the monitor last looked would go down with it).
    @Test func placeTabClosesTheSessionItEmptied() async throws {
        let rex = FakeRex(answers: ["session.view": ["session_id": "session:t", "label": "other", "revision": 3, "windows": []]])
        try await commands(rex).perform(.placeTab("window:9", session: "session:s", before: nil))
        #expect(await calls(rex) == [
            .init(method: "session.transfer_window", payload: ["session_id": "session:t", "window_id": "window:9", "to_session_id": "session:s"]),
            .init(method: "session.view", payload: ["session_id": "session:t"]),
            .init(method: "session.destroy", payload: ["session_id": "session:t"]),
        ])
    }

    /// Moves use the session's current order, read fresh: `before_window_id` is the tab it ends up in
    /// front of, left out when it ends up last.
    @Test func moveTabUpAndDown() async throws {
        let rex = FakeRex(answers: ["session.view": view(["window:1", "window:2", "window:3"])])
        let c = commands(rex)
        try await c.perform(.moveTab("window:2", by: -1))
        try await c.perform(.moveTab("window:2", by: 1))
        try await c.perform(.moveTab("window:1", by: 1))
        let moves = await calls(rex).filter { $0.method == "session.move_window" }.map(\.payload)
        #expect(moves == [
            ["session_id": "session:s", "window_id": "window:2", "before_window_id": "window:1"],
            ["session_id": "session:s", "window_id": "window:2"],
            ["session_id": "session:s", "window_id": "window:1", "before_window_id": "window:3"],
        ])
        #expect(await calls(rex).filter { $0.method == "session.view" }.map(\.payload)
                == Array(repeating: ["session_id": "session:s"], count: 3))
    }

    @Test func moveTabPastAnEndDoesNothing() async throws {
        let rex = FakeRex(answers: ["session.view": view(["window:1", "window:2", "window:3"])])
        let c = commands(rex)
        try await c.perform(.moveTab("window:1", by: -1))
        try await c.perform(.moveTab("window:3", by: 1))
        try await c.perform(.moveTab("window:2", by: 0))
        #expect(await rex.methods == ["session.view", "session.view"])
        // Further than one place stops at the end.
        try await c.perform(.moveTab("window:1", by: 5))
        #expect(await calls(rex).last == .init(method: "session.move_window",
                                               payload: ["session_id": "session:s", "window_id": "window:1"]))
    }

    /// The monitor's order was stale: the fresh view decides.
    @Test func moveTabUsesTheServersOrder() async throws {
        let rex = FakeRex(answers: ["session.view": view(["window:3", "window:1", "window:2"])])
        try await commands(rex).perform(.moveTab("window:2", by: -1))
        #expect(await calls(rex).last?.payload == ["session_id": "session:s", "window_id": "window:2", "before_window_id": "window:1"])
    }

    @Test func newSession() async throws {
        let rex = FakeRex()
        let c = commands(rex)
        try await c.perform(.newSession(label: " api ", cwd: "/tmp/api"))
        try await c.perform(.newSession(label: nil, cwd: nil))
        try await c.perform(.newSession(label: "", cwd: nil))
        let shell: JSONValue = ["flavor": "com.superlogical.terminal.shell"]
        #expect(await serverCalls(rex) == [
            .init(method: "session.create", payload: [
                "label": "api",
                "initial_windows": [["layout": ["block": ["flavor": "com.superlogical.terminal.shell", "options": ["cwd": "/tmp/api"]]]]],
            ]),
            .init(method: "session.create", payload: ["initial_windows": [["layout": ["block": shell]]]]),
            .init(method: "session.create", payload: ["initial_windows": [["layout": ["block": shell]]]]),
        ])
    }

    /// Rex.app doesn't follow the server to a new tab, so it is asked to show it, like Rex's own +.
    @Test func newTabAndSessionAreShown() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex", pid: 5)]]],
                          answers: ["session.new_window": ["window_id": "window:new", "revision": 3],
                                    "session.create": ["session_id": "session:new",
                                                       "initial_windows": [["window_id": "window:first"]]]])
        let app = FakeRexApp(runningPID: 5)
        let c = commands(rex, app: app)
        try await c.perform(.newTab(session: "session:s", cwd: nil))
        try await c.perform(.newSession(label: nil, cwd: nil))
        let performs = await calls(rex).filter { $0.method == "client.perform" }.map(\.payload)
        #expect(performs == [
            ["client_id": "client:rex", "action": "session.select", "args": ["session_id": "session:s", "window_id": "window:new"]],
            ["client_id": "client:rex", "action": "session.select",
             "args": ["session_id": "session:new", "window_id": "window:first"]],
        ])
        #expect(app.launches == 0)
    }

    /// Without Rex.app the tab is made all the same.
    @Test func newTabWithoutRexApp() async throws {
        let rex = FakeRex(answers: ["session.new_window": ["window_id": "window:new"]])
        try await commands(rex).perform(.newTab(session: "session:s", cwd: nil))
        #expect(await rex.methods == ["session.new_window", "client.list"])
    }

    @Test func renameAndCloseSession() async throws {
        let rex = FakeRex()
        let c = commands(rex)
        try await c.perform(.renameSession("session:s", " api "))
        try await c.perform(.closeSession("session:s"))
        #expect(await calls(rex) == [
            .init(method: "session.set_label", payload: ["session_id": "session:s", "label": "api"]),
            .init(method: "session.attach", payload: ["session_id": "session:s"]),
            .init(method: "session.destroy", payload: ["session_id": "session:s", "undoable": true]),
        ])
    }

    /// A window rexside doesn't know is never guessed at (no call without its session).
    @Test func unknownWindowCallsNothing() async throws {
        let rex = FakeRex()
        let c = commands(rex)
        for command: RexCommand in [.closeTab("window:gone"), .renameTab("window:gone", "x"), .moveTab("window:gone", by: 1)] {
            await #expect(throws: ServiceError.notFound("the tab")) { try await c.perform(command) }
        }
        #expect(await rex.calls.isEmpty)
    }

    @Test func serverErrorsAsTheUIShowsThem() async throws {
        let rex = FakeRex(errors: ["session.destroy": RexAPIError(code: "session_not_found", message: "no such session", status: 404),
                                   "session.close_window": RexAPIError(code: "conflict", message: "busy", status: 409)])
        let c = commands(rex)
        await #expect(throws: ServiceError.notFound("the session")) { try await c.perform(.closeSession("session:x")) }
        await #expect(throws: ServiceError.failed("Rex: busy (conflict)")) { try await c.perform(.closeTab("window:1")) }
    }

    // MARK: Rex.app client actions

    @Test func muteAndUnreadGoToRexApp() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:other", name: "Other"), appClient("client:rex", pid: 77)]]])
        let app = FakeRexApp(runningPID: 77)
        let c = commands(rex, app: app)
        try await c.perform(.setMuted("window:2", true))
        try await c.perform(.setUnread("window:3", false))
        let performs = await calls(rex).filter { $0.method == "client.perform" }.map(\.payload)
        #expect(performs == [
            ["client_id": "client:rex", "action": "client.tab.mute", "args": ["window_id": "window:2", "muted": true]],
            ["client_id": "client:rex", "action": "client.tab.unread", "args": ["window_id": "window:3", "unread": false]],
        ])
        #expect(await rex.methods == ["client.list", "client.perform", "client.list", "client.perform"])
        #expect(app.activations == 0)
        #expect(app.launches == 0)
    }

    @Test func commandPaletteThenRexAppToTheFront() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex")]]])
        let app = FakeRexApp(runningPID: 5)
        try await commands(rex, app: app).perform(.showCommandPalette)
        // No arguments: `args` is left out.
        #expect(await calls(rex).last == .init(method: "client.perform",
                                               payload: ["client_id": "client:rex", "action": "client.palette.toggle"]))
        #expect(app.activations == 1)
    }

    /// Rex.app reconnected between the lookup and the call: looked up once more.
    @Test func clientActionRetriesOnceWhenRexAppReconnected() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:old")]], ["clients": [appClient("client:new")]]],
                          performErrors: [RexAPIError(code: "client_unavailable", message: "gone", status: 409)])
        let app = FakeRexApp(runningPID: 5)
        try await commands(rex, app: app).perform(.setMuted("window:1", false))
        let performs = await calls(rex).filter { $0.method == "client.perform" }.compactMap { $0.payload?["client_id"]?.string }
        #expect(performs == ["client:old", "client:new"])
    }

    /// An isolated server has no Rex.app client: a clear error, nothing performed, Rex.app left alone.
    @Test func noRexAppClient() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:cli", name: "rex", kind: "cli")]]])
        let running = FakeRexApp(runningPID: 99)
        let c = commands(rex, app: running)
        for command: RexCommand in [.setMuted("window:1", true), .setUnread("window:1", true), .showCommandPalette] {
            await #expect(throws: ServiceError.failed("Rex.app isn't connected to this Rex server")) { try await c.perform(command) }
        }
        #expect(!(await rex.methods).contains("client.perform"))
        #expect(running.activations == 0 && running.launches == 0)

        let notRunning = FakeRexApp(runningPID: nil)
        await #expect(throws: ServiceError.rexAppNotRunning) {
            try await commands(FakeRex(), app: notRunning).perform(.showCommandPalette)
        }
        #expect(notRunning.activations == 0 && notRunning.launches == 0)
    }

    @Test func rexAppRefusingIsReported() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex")]]],
                          performErrors: [RexAPIError(code: "not_supported", message: "unknown action", status: 400)])
        let app = FakeRexApp(runningPID: 5)
        await #expect(throws: ServiceError.failed("Rex: unknown action (not_supported)")) {
            try await commands(rex, app: app).perform(.showCommandPalette)
        }
        #expect(app.activations == 0)
    }

    /// Without a connection (and none coming), every command fails as "not connected".
    @Test func notConnected() async throws {
        let monitor = RexMonitor(socketPath: "/nonexistent/rex.sock")
        let c = RexCommands(monitor: monitor)
        c.connectWait = .milliseconds(50)
        await #expect(throws: ServiceError.notConnected) { try await c.perform(.newSession(label: nil, cwd: nil)) }
    }
}
