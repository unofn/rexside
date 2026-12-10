import Foundation
import RexsideCore

// Everything rexside may change in Rex (decisions 9). This enum is the allow-list: there is no generic
// "run any client action" path, so Rex.app's update, restart and settings actions stay unreachable
// (AGENTS.md). Every case names its target by ID; argument-less client actions that act on whatever
// Rex.app is showing (`client.tab.close`, `client.tab.rename`, `session.close`, ...) are not used.

public enum RexCommand: Sendable, Equatable {
    /// A new terminal tab at the end of the session, in `cwd` (nil: Rex's default).
    case newTab(session: SessionID, cwd: String?)
    case closeTab(WindowID)
    /// nil or empty: back to Rex's own name for the tab.
    case renameTab(WindowID, String?)
    /// Move a tab within its session: -1 up, +1 down.
    case moveTab(WindowID, by: Int)
    case newSession(label: String?, cwd: String?)
    case renameSession(SessionID, String)
    case closeSession(SessionID)
    /// Dragging: `window` into `session` just before `before` (nil: at the end). Into another session the
    /// tab moves with its programs running; a session left without tabs closes (decisions 9).
    case placeTab(WindowID, session: SessionID, before: WindowID?)
    /// Dragging a session's title: just before `before` (nil: at the end).
    case moveSession(SessionID, before: SessionID?)
    /// Rex.app client action `client.tab.mute` (`window_id`, `muted`).
    case setMuted(WindowID, Bool)
    /// Rex.app client action `client.tab.unread` (`window_id`, `unread`).
    case setUnread(WindowID, Bool)
    /// Rex.app client action `client.palette.toggle`, then bring Rex.app to the front.
    case showCommandPalette
}

/// Performs `RexCommand`s against the Rex server (and Rex.app's client actions where noted).
@MainActor
public protocol RexCommanding: AnyObject {
    func perform(_ command: RexCommand) async throws
}

/// Refuses everything (the UI model's default until the app sets `RexCommands`, and for previews).
@MainActor
public final class UnavailableRexCommands: RexCommanding {
    public init() {}
    public func perform(_ command: RexCommand) async throws {
        throw ServiceError.notFound("Rex commands")
    }
}

/// The real `RexCommanding`. Server changes go through the monitor's connection (it has
/// `session.attach_all`, which `session.destroy` needs) and always name their session and window by ID:
///
/// | command | server method |
/// |---|---|
/// | `newTab` | `session.new_window` (`session_id`, a shell block with `options.cwd`; it becomes the session's active tab) |
/// | `closeTab` | `session.close_window` (`session_id`, `window_id`; never without `window_id`, which would close the active one) |
/// | `renameTab` | `session.set_window_label` (`label` "" restores Rex's "Window 89abcdef") |
/// | `moveTab` | `session.move_window` (`before_window_id`: the tab it ends up in front of, left out at the end) |
/// | `newSession` | `session.create` (`label` left out: Rex picks one; one shell tab, else the session would be empty) |
/// | `renameSession` | `session.set_label` (`label` "" restores the label Rex chose) |
/// | `closeSession` | `session.destroy` |
/// | `placeTab` | `session.move_window` in its session; else `session.transfer_window` (`to_session_id`, `before_window_id`), then `session.destroy` of a session it left empty |
/// | `moveSession` | `session.move` (`before_session_id`, left out at the end) |
///
/// `newTab` and `newSession` then ask Rex.app to show the new tab (`session.select`), as Rex's own buttons do;
/// the others leave what Rex.app shows alone. Closing a session's last tab leaves the
/// session, empty (seen on the server). Closing is not undoable here yet (no `undoable`, which needs
/// `session.attach` first), so the UI still confirms more than Rex does (decisions 9). `setMuted`, `setUnread` and `showCommandPalette` are Rex.app client actions (see
/// `RexAppBridge`).
@MainActor
public final class RexCommands: RexCommanding {
    /// The block flavor of a plain terminal running the user's shell.
    nonisolated static let shellFlavor = "com.superlogical.terminal.shell"

    /// How long a call waits for the monitor to (re)connect before failing with `notConnected`.
    public var connectWait: Duration = .seconds(5)

    private let monitor: RexMonitor?
    private let caller: (any RexCalling)?
    private let sessions: @MainActor () -> [RexSession]
    private let app: any RexAppActivating
    private let isDefaultServer: Bool

    public convenience init(monitor: RexMonitor) {
        let isDefault = CanonicalPath.of(monitor.socketPath) == CanonicalPath.of(RexsideEnvironment.defaultRexSocket)
        self.init(monitor: monitor, caller: nil, sessions: { [weak monitor] in monitor?.sessions ?? [] },
                  app: SystemRexApp(), isDefaultServer: isDefault)
    }

    /// `caller` replaces the monitor's connection and `sessions` its sessions (tests); `app` stands in for Rex.app.
    init(monitor: RexMonitor?, caller: (any RexCalling)?, sessions: @escaping @MainActor () -> [RexSession],
         app: any RexAppActivating, isDefaultServer: Bool) {
        self.monitor = monitor; self.caller = caller; self.sessions = sessions; self.app = app
        self.isDefaultServer = isDefaultServer
    }

    public func perform(_ command: RexCommand) async throws {
        do { try await run(command) } catch { throw RexService.mapped(error) }
    }

    private func run(_ command: RexCommand) async throws {
        switch command {
        case .newTab(let session, let cwd):
            let made = try await call("session.new_window",
                                      ["session_id": .string(session), "layout": Self.shellLayout(cwd: cwd)])
            await show(session: session, window: made["window_id"]?.string)
        case .closeTab(let window):
            let session = try sessionID(of: window)
            try await call("session.close_window", ["session_id": .string(session), "window_id": .string(window)])
        case .renameTab(let window, let label):
            let session = try sessionID(of: window)
            let label = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            try await call("session.set_window_label",
                           ["session_id": .string(session), "window_id": .string(window), "label": .string(label)])
        case .moveTab(let window, let offset):
            try await move(window, by: offset)
        case .newSession(let label, let cwd):
            var payload: [String: JSONValue] = ["initial_windows": [["layout": Self.shellLayout(cwd: cwd)]]]
            if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
                payload["label"] = .string(label)
            }
            let made = try await call("session.create", .object(payload))
            if let session = made["session_id"]?.string {
                await show(session: session, window: made["initial_windows"]?.array?.first?["window_id"]?.string)
            }
        case .renameSession(let session, let label):
            try await call("session.set_label", ["session_id": .string(session),
                                                 "label": .string(label.trimmingCharacters(in: .whitespacesAndNewlines))])
        case .closeSession(let session):
            try await call("session.destroy", ["session_id": .string(session)])
        case .placeTab(let window, let to, let before):
            guard before != window else { return }
            let from = try sessionID(of: window)
            var payload: [String: JSONValue] = ["session_id": .string(from), "window_id": .string(window)]
            if let before { payload["before_window_id"] = .string(before) }
            if from == to {
                try await call("session.move_window", .object(payload))
            } else {
                payload["to_session_id"] = .string(to)
                try await call("session.transfer_window", .object(payload))
                // Like closing its last tab: Rex's sidebar never shows an empty session. Asked afresh, not
                // from the monitor: a tab opened there since its last update would go down with the session.
                if let left = try? await call("session.view", ["session_id": .string(from)]),
                   RexConnection.parseView(left, fallbackID: from).windows.isEmpty {
                    try await call("session.destroy", ["session_id": .string(from)])
                }
            }
        case .moveSession(let session, let before):
            guard before != session else { return }
            var payload: [String: JSONValue] = ["session_id": .string(session)]
            if let before { payload["before_session_id"] = .string(before) }
            try await call("session.move", .object(payload))
        case .setMuted(let window, let muted):
            try await bridge().perform(action: RexAppBridge.muteAction,
                                       args: ["window_id": .string(window), "muted": .bool(muted)])
        case .setUnread(let window, let unread):
            try await bridge().perform(action: RexAppBridge.unreadAction,
                                       args: ["window_id": .string(window), "unread": .bool(unread)])
        case .showCommandPalette:
            try await bridge().perform(action: RexAppBridge.paletteAction, args: nil)
            app.activate()
        }
    }

    /// Like Rex's own + and New Session: show what was just made. The server makes a new tab its session's
    /// active tab, but Rex.app doesn't follow the server (seen on the real Rex.app), so it is asked to. Best
    /// effort: without Rex.app on this server (an isolated one) the tab is made all the same. Rex.app shows
    /// its "rexside: Go to Session" notice for it, as for every jump (decisions 9).
    private func show(session: SessionID, window: WindowID?) async {
        var args: [String: JSONValue] = ["session_id": .string(session)]
        if let window { args["window_id"] = .string(window) }
        _ = try? await bridge().perform(action: RexAppBridge.selectAction, args: args)
    }

    /// Moves a tab `offset` places within its session, by the session's current order (read fresh, so a
    /// stale list can't put it in the wrong place). Past either end it stops there; no move, no call.
    private func move(_ window: WindowID, by offset: Int) async throws {
        guard offset != 0 else { return }
        let session = try sessionID(of: window)
        let view = RexConnection.parseView(try await call("session.view", ["session_id": .string(session)]), fallbackID: session)
        var order = view.windows.map(\.id)
        guard let from = order.firstIndex(of: window) else { throw ServiceError.notFound(L("the tab", zh: "标签页")) }
        let to = min(max(from + offset, 0), order.count - 1)
        guard to != from else { return }
        order.remove(at: from)
        order.insert(window, at: to)
        var payload: [String: JSONValue] = ["session_id": .string(session), "window_id": .string(window)]
        if to + 1 < order.count { payload["before_window_id"] = .string(order[to + 1]) }
        try await call("session.move_window", .object(payload))
    }

    /// One terminal running the user's shell, in `cwd` (nil or empty: Rex's default, the home directory).
    nonisolated static func shellLayout(cwd: String?) -> JSONValue {
        var block: [String: JSONValue] = ["flavor": .string(shellFlavor)]
        if let cwd, !cwd.isEmpty { block["options"] = ["cwd": .string(cwd)] }
        return ["block": .object(block)]
    }

    /// The session holding `window`, from what the monitor knows.
    private func sessionID(of window: WindowID) throws -> SessionID {
        guard let s = sessions().first(where: { $0.windows.contains { $0.id == window } }) else {
            throw ServiceError.notFound(L("the tab", zh: "标签页"))
        }
        return s.id
    }

    private func bridge() async throws -> RexAppBridge {
        RexAppBridge(rex: try await rex(), app: app, isDefaultServer: isDefaultServer)
    }

    @discardableResult
    private func call(_ method: String, _ payload: JSONValue) async throws -> JSONValue {
        try await rex().call(method, payload, timeout: .seconds(15))
    }

    /// The connection to call through; waits a little while the monitor is connecting.
    private func rex() async throws -> any RexCalling {
        if let caller { return caller }
        let deadline = ContinuousClock.now + connectWait
        while true {
            if let c = monitor?.connection { return c }
            if ContinuousClock.now >= deadline { throw ServiceError.notConnected }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
