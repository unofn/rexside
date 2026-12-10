import AppKit
import RexsideCore

// Everything rexside relies on about Rex.app that the control API documentation doesn't promise lives in
// this file (see docs/decisions.md, "依赖的未写进文档的东西"):
//
// - Rex.app connects to its server as a client with `info.kind == "app"` and `info.name == "Rex"`.
// - It offers the client action `session.select` with arguments `session_id` and optional `window_id`
//   (seen with `client.inspect`; not in the public docs), which shows that session and window.
// - `session.select` doesn't bring Rex.app to the front, so rexside activates it itself.
// - Its bundle identifier is `com.superlogical.rex`.
// - Three more client actions, the only others rexside performs (`RexCommand`, decisions 9). Names and
//   arguments as given in the brief (decisions 9; not in the public docs); only the requests are tested
//   here, against a fake: an isolated server has no Rex.app client to try them on.
//   - `client.tab.mute`: `window_id` (string), `muted` (bool). Mutes or unmutes a tab's activity alerts.
//   - `client.tab.unread`: `window_id` (string), `unread` (bool), optional `block_id` (string; rexside
//     leaves it out). Marks a tab read or unread.
//   - `client.palette.toggle`: no arguments (`args` left out). Opens or closes Rex.app's command palette.
//     rexside activates Rex.app afterwards (assumed needed, like after `session.select`; not checked).
//   Actions that act on whatever Rex.app is showing (`client.tab.close`, `client.tab.rename`,
//   `session.close`, ...) and Rex.app's update, restart and settings actions are never performed.

/// Starts and activates Rex.app. The real one uses `NSWorkspace`/`NSRunningApplication`; tests use a fake.
@MainActor
public protocol RexAppActivating: AnyObject {
    /// The pid of the running Rex.app, or nil when it isn't running.
    var runningPID: Int32? { get }
    /// Brings Rex.app to the front. False when it isn't running or refused.
    @discardableResult func activate() -> Bool
    /// Starts Rex.app.
    func launch() async throws
}

/// The real Rex.app, found by bundle identifier.
@MainActor
public final class SystemRexApp: RexAppActivating {
    public init() {}

    private var app: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: RexAppBridge.bundleIdentifier).first { !$0.isTerminated }
    }

    public var runningPID: Int32? { app?.processIdentifier }

    @discardableResult
    public func activate() -> Bool { app?.activate() ?? false }

    public func launch() async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: RexAppBridge.bundleIdentifier) else {
            throw ServiceError.notFound("Rex.app")
        }
        let config = NSWorkspace.OpenConfiguration()
        // Not activated yet: `jump` activates it only after it selected the block.
        config.activates = false
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }
}

/// Makes Rex.app show a block: focus it on the server, ask Rex.app to select its session and window, then
/// bring Rex.app to the front.
@MainActor
public struct RexAppBridge {
    public nonisolated static let bundleIdentifier = "com.superlogical.rex"
    /// `info.name` that Rex.app reports in its hello.
    public nonisolated static let clientName = "Rex"
    /// Rex.app's client action that shows a session (and window).
    public nonisolated static let selectAction = "session.select"
    /// Rex.app's client actions behind `RexCommand.setMuted`, `.setUnread` and `.showCommandPalette`.
    public nonisolated static let muteAction = "client.tab.mute"
    public nonisolated static let unreadAction = "client.tab.unread"
    public nonisolated static let paletteAction = "client.palette.toggle"

    public var rex: any RexCalling
    public var app: any RexAppActivating
    /// Whether this is the server Rex.app connects to (the user's default one). Only then does it help to
    /// wait for Rex.app or launch it. On an isolated dev server rexside never launches or activates the
    /// real Rex.app: without a Rex.app client on the server, a jump just fails.
    public var isDefaultServer: Bool
    /// How long to wait for a launched Rex.app to connect.
    public var launchTimeout: Duration = .seconds(20)
    /// How long to wait for a running Rex.app that isn't connected (it may be starting or reconnecting).
    public var reconnectTimeout: Duration = .seconds(3)
    public var pollInterval: Duration = .milliseconds(200)

    public init(rex: any RexCalling, app: any RexAppActivating, isDefaultServer: Bool) {
        self.rex = rex; self.app = app; self.isDefaultServer = isDefaultServer
    }

    /// Focuses the block, makes Rex.app select its session and window, then activates Rex.app; when
    /// Rex.app isn't running (and this is its server), launches it first and waits for it to connect.
    /// Rex.app is only activated after it selected the block, so it never comes forward showing something else.
    public func jump(to location: BlockLocation) async throws {
        _ = try await rex.call("session.focus_block",
                               ["session_id": .string(location.sessionID), "block_id": .string(location.blockID)],
                               timeout: .seconds(10))
        var client = try await appClient()
        if client == nil {
            let running = app.runningPID != nil
            if isDefaultServer && running {
                client = try await waitForAppClient(timeout: reconnectTimeout)
            } else if isDefaultServer {
                try await app.launch()
                client = try await waitForAppClient(timeout: launchTimeout)
            }
            if client == nil {
                throw running || isDefaultServer ? ServiceError.failed(L("Rex.app isn't connected to this Rex server", zh: "Rex.app 没有连到这个 Rex 服务器")) : ServiceError.rexAppNotRunning
            }
        }
        guard let client else { throw ServiceError.rexAppNotRunning }
        try await select(location, on: client)
        app.activate()
    }

    private func select(_ location: BlockLocation, on client: ClientID) async throws {
        do {
            try await perform(location, on: client)
        } catch let e as RexAPIError where e.code == "client_unavailable" || e.code == "not_found" {
            // Rex.app reconnected or restarted between the lookup and the call: look it up once more.
            guard let again = try await waitForAppClient(timeout: reconnectTimeout) else { throw ServiceError.rexAppNotRunning }
            try await perform(location, on: again)
        }
    }

    private func perform(_ location: BlockLocation, on client: ClientID) async throws {
        var args: [String: JSONValue] = ["session_id": .string(location.sessionID)]
        if let w = location.windowID { args["window_id"] = .string(w) }
        _ = try await rex.call("client.perform",
                               ["client_id": .string(client), "action": .string(Self.selectAction), "args": .object(args)],
                               timeout: .seconds(15))
    }

    /// Asks Rex.app to perform one of its client actions (`args` nil: none). Unlike `jump` it never launches
    /// Rex.app or waits for it to connect: without a Rex.app client on this server it fails at once, with
    /// `rexAppNotRunning` when Rex.app isn't running, else "Rex.app 没有连到这个 Rex 服务器" (an isolated
    /// dev server never has one).
    public func perform(action: String, args: [String: JSONValue]?) async throws {
        guard let client = try await appClient() else {
            throw app.runningPID == nil ? ServiceError.rexAppNotRunning : ServiceError.failed(L("Rex.app isn't connected to this Rex server", zh: "Rex.app 没有连到这个 Rex 服务器"))
        }
        do {
            try await perform(action, args, on: client)
        } catch let e as RexAPIError where e.code == "client_unavailable" || e.code == "not_found" {
            // Rex.app reconnected or restarted between the lookup and the call: look it up once more.
            guard let again = try await waitForAppClient(timeout: reconnectTimeout) else { throw ServiceError.rexAppNotRunning }
            try await perform(action, args, on: again)
        }
    }

    private func perform(_ action: String, _ args: [String: JSONValue]?, on client: ClientID) async throws {
        var payload: [String: JSONValue] = ["client_id": .string(client), "action": .string(action)]
        if let args { payload["args"] = .object(args) }
        _ = try await rex.call("client.perform", .object(payload), timeout: .seconds(15))
    }

    /// Rex.app's client on this server, if connected.
    func appClient() async throws -> ClientID? {
        let r = try await rex.call("client.list", ["kinds": ["app"]], timeout: .seconds(5))
        return Self.pickAppClient(r["clients"]?.array ?? [], rexPID: app.runningPID)
    }

    private func waitForAppClient(timeout: Duration) async throws -> ClientID? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let c = try await appClient() { return c }
            if ContinuousClock.now >= deadline { return nil }
            try await Task.sleep(for: pollInterval)
        }
    }

    /// Picks Rex.app among `client.list` entries: only connected clients named `Rex`; the one whose pid is
    /// the running Rex.app's first, then a local (Unix socket, macOS) one, then the most recently connected.
    nonisolated static func pickAppClient(_ clients: [JSONValue], rexPID: Int32?) -> ClientID? {
        var best: (rank: Int, index: Int, id: ClientID)?
        for (i, c) in clients.enumerated() {
            guard let id = c["client_id"]?.string, c["info"]?["name"]?.string == clientName,
                  c["info"]?["kind"]?.string.map({ $0 == "app" }) ?? true,
                  (c["connection_state"]?.string ?? "connected") != "lost" else { continue }
            var rank = 0
            if let pid = rexPID, c["principal"]?["pid"]?.int == Int(pid) { rank += 4 }
            if c["principal"]?["transport"]?.string == "unix" { rank += 2 }
            if (c["info"]?["platform"]?.string ?? "macos") == "macos" { rank += 1 }
            if best == nil || rank > best!.rank || (rank == best!.rank && i > best!.index) { best = (rank, i, id) }
        }
        return best?.id
    }
}
