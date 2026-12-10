import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// Records calls and answers them from a script; never talks to a server.
actor FakeRex: RexCalling {
    struct Call: Sendable, Equatable { var method: String; var payload: JSONValue? }
    private(set) var calls: [Call] = []
    /// Answers for `client.list`, used in order; the last one repeats.
    var clientLists: [JSONValue] = [["clients": []]]
    /// Errors for `client.perform`, used in order before succeeding.
    var performErrors: [RexAPIError] = []
    /// Answers for other methods by name (default `{}`), and errors to throw for them.
    var answers: [String: JSONValue] = [:]
    var errors: [String: RexAPIError] = [:]

    init(clientLists: [JSONValue] = [["clients": []]], performErrors: [RexAPIError] = [],
         answers: [String: JSONValue] = [:], errors: [String: RexAPIError] = [:]) {
        self.clientLists = clientLists; self.performErrors = performErrors
        self.answers = answers; self.errors = errors
    }

    func setClientLists(_ lists: [JSONValue]) { clientLists = lists }

    func call(_ method: String, _ payload: JSONValue?, timeout: Duration) async throws -> JSONValue {
        calls.append(Call(method: method, payload: payload))
        switch method {
        case "client.list":
            let r = clientLists.first ?? ["clients": []]
            if clientLists.count > 1 { clientLists.removeFirst() }
            return r
        case "client.perform":
            if !performErrors.isEmpty { throw performErrors.removeFirst() }
            return ["performed_by": payload?["client_id"] ?? .null]
        case "session.focus_block":
            return ["revision": 2]
        default:
            if let e = errors[method] { throw e }
            return answers[method] ?? [:]
        }
    }

    var methods: [String] { calls.map(\.method) }
}

@MainActor
final class FakeRexApp: RexAppActivating {
    var runningPID: Int32?
    var activations = 0
    var launches = 0
    var onLaunch: (@MainActor () async -> Void)?
    init(runningPID: Int32?) { self.runningPID = runningPID }
    func activate() -> Bool { activations += 1; return runningPID != nil }
    func launch() async throws {
        launches += 1
        runningPID = 4242
        await onLaunch?()
    }
}

func appClient(_ id: String, name: String = "Rex", kind: String = "app", platform: String = "macos",
               transport: String = "unix", pid: Int? = nil, state: String? = nil) -> JSONValue {
    var principal: [String: JSONValue] = ["kind": "peer", "transport": .string(transport), "display": "uid 501"]
    if let pid { principal["pid"] = .number(Double(pid)) }
    var c: [String: JSONValue] = [
        "client_id": .string(id),
        "info": ["kind": .string(kind), "platform": .string(platform), "name": .string(name), "version": "1.0.1"],
        "principal": .object(principal),
        "connected_at": "2026-12-08T09:30:00Z",
    ]
    if let state { c["connection_state"] = .string(state) }
    return .object(c)
}

@MainActor
@Suite struct RexAppBridgeTests {
    let loc = BlockLocation(sessionID: "session:s", windowID: "window:w", blockID: "block:b")

    @Test func jumpFocusesSelectsThenActivates() async throws {
        // Another app client connected first; never pick the first one blindly.
        let rex = FakeRex(clientLists: [["clients": [appClient("client:other", name: "Other"), appClient("client:rex", pid: 77)]]])
        let app = FakeRexApp(runningPID: 77)
        try await RexAppBridge(rex: rex, app: app, isDefaultServer: true).jump(to: loc)

        let calls = await rex.calls
        #expect(calls.map(\.method) == ["session.focus_block", "client.list", "client.perform"])
        #expect(calls[0].payload == ["session_id": "session:s", "block_id": "block:b"])
        #expect(calls[1].payload == ["kinds": ["app"]])
        #expect(calls[2].payload == ["client_id": "client:rex", "action": "session.select",
                                     "args": ["session_id": "session:s", "window_id": "window:w"]])
        #expect(app.activations == 1)
        #expect(app.launches == 0)
    }

    @Test func noWindowMeansSessionOnly() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex")]]])
        let app = FakeRexApp(runningPID: 1)
        try await RexAppBridge(rex: rex, app: app, isDefaultServer: true)
            .jump(to: BlockLocation(sessionID: "session:s", windowID: nil, blockID: "block:b"))
        let perform = await rex.calls.last
        #expect(perform?.payload?["args"] == ["session_id": "session:s"])
    }

    @Test func noRexAppClientOnAnIsolatedServerFailsWithoutTouchingRexApp() async throws {
        // A real Rex.app is running, but it is connected to another server.
        let rex = FakeRex(clientLists: [["clients": [appClient("client:cli", name: "rex", kind: "cli")]]])
        let app = FakeRexApp(runningPID: 99)
        await #expect(throws: ServiceError.failed("Rex.app isn't connected to this Rex server")) {
            try await RexAppBridge(rex: rex, app: app, isDefaultServer: false).jump(to: loc)
        }
        #expect(await rex.methods == ["session.focus_block", "client.list"])
        #expect(app.activations == 0)
        #expect(app.launches == 0)
    }

    @Test func rexAppNotRunningAndNotLaunchable() async throws {
        let rex = FakeRex()
        let app = FakeRexApp(runningPID: nil)
        await #expect(throws: ServiceError.rexAppNotRunning) {
            try await RexAppBridge(rex: rex, app: app, isDefaultServer: false).jump(to: loc)
        }
        #expect(app.activations == 0 && app.launches == 0)
        #expect(!(await rex.methods).contains("client.perform"))
    }

    @Test func launchesRexAppAndSelectsOnceItConnects() async throws {
        // Not connected for the first two looks, then Rex.app shows up.
        let rex = FakeRex(clientLists: [["clients": []], ["clients": []], ["clients": [appClient("client:new", pid: 4242)]]])
        let app = FakeRexApp(runningPID: nil)
        var bridge = RexAppBridge(rex: rex, app: app, isDefaultServer: true)
        bridge.pollInterval = .milliseconds(5)
        try await bridge.jump(to: loc)
        #expect(app.launches == 1)
        #expect(app.activations == 1)
        #expect(await rex.methods == ["session.focus_block", "client.list", "client.list", "client.list", "client.perform"])
        #expect(await rex.calls.last?.payload?["client_id"] == "client:new")
    }

    @Test func launchedRexAppThatNeverConnectsTimesOut() async throws {
        let rex = FakeRex()
        let app = FakeRexApp(runningPID: nil)
        var bridge = RexAppBridge(rex: rex, app: app, isDefaultServer: true)
        bridge.pollInterval = .milliseconds(5)
        bridge.launchTimeout = .milliseconds(60)
        await #expect(throws: ServiceError.self) { try await bridge.jump(to: loc) }
        #expect(app.launches == 1)
        #expect(app.activations == 0)
    }

    @Test func rexAppThatReconnectsBetweenLookupAndSelectIsLookedUpAgain() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:old")]], ["clients": [appClient("client:new")]]],
                          performErrors: [RexAPIError(code: "client_unavailable", message: "reconnecting", status: 409)])
        let app = FakeRexApp(runningPID: 5)
        var bridge = RexAppBridge(rex: rex, app: app, isDefaultServer: true)
        bridge.pollInterval = .milliseconds(5)
        try await bridge.jump(to: loc)
        let performs = await rex.calls.filter { $0.method == "client.perform" }.map { $0.payload?["client_id"]?.string }
        #expect(performs == ["client:old", "client:new"])
        #expect(app.activations == 1)
    }

    @Test func refusedSelectIsAnErrorAndDoesNotActivate() async throws {
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex")]]],
                          performErrors: [RexAPIError(code: "refused", message: "no", status: 403)])
        let app = FakeRexApp(runningPID: 5)
        await #expect(throws: RexAPIError.self) {
            try await RexAppBridge(rex: rex, app: app, isDefaultServer: true).jump(to: loc)
        }
        #expect(app.activations == 0)
    }

    @Test func picksTheLocalRexAppClient() {
        let clients: [JSONValue] = [
            appClient("client:ipad", platform: "ios", transport: "tailscale"),
            appClient("client:mac", pid: 10),
            appClient("client:lost", state: "lost"),
            appClient("client:other-mac", pid: 11),
            appClient("client:named-rex-app", name: "Rex.app"),
        ]
        // The one whose pid is the running Rex.app wins.
        #expect(RexAppBridge.pickAppClient(clients, rexPID: 10) == "client:mac")
        // Otherwise the newest local one; never a lost one or another name.
        #expect(RexAppBridge.pickAppClient(clients, rexPID: nil) == "client:other-mac")
        #expect(RexAppBridge.pickAppClient([appClient("client:lost", state: "lost")], rexPID: nil) == nil)
        #expect(RexAppBridge.pickAppClient([appClient("client:ipad", platform: "ios", transport: "tailscale")], rexPID: nil) == "client:ipad")
    }

    @Test func serviceJumpFillsTheWindowAndMapsErrors() async throws {
        let monitor = RexMonitor(socketPath: "/nonexistent/rex.sock")
        let rex = FakeRex(clientLists: [["clients": [appClient("client:rex")]]])
        let app = FakeRexApp(runningPID: 1)
        let service = RexService(monitor: monitor, caller: rex, app: app, isDefaultServer: true)
        try await service.jump(to: loc)
        #expect(await rex.methods == ["session.focus_block", "client.list", "client.perform"])
        #expect(app.activations == 1)

        // No connection at all: notConnected after a short wait.
        let offline = RexService(monitor: monitor, caller: nil, app: app, isDefaultServer: true)
        offline.connectWait = .milliseconds(50)
        await #expect(throws: ServiceError.notConnected) { try await offline.jump(to: loc) }
    }
}
