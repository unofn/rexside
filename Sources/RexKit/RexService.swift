import Foundation
import Darwin
import RexsideCore

/// Jumping to a block, only when the user clicks (the tab list's other changes are `RexCommands`). Calls go
/// through the monitor's connection, which has `session.attach_all`.
@MainActor
public final class RexService: RexControlling {
    public let monitor: RexMonitor
    /// How long a call waits for the monitor to (re)connect before failing with `notConnected`.
    public var connectWait: Duration = .seconds(5)

    private let caller: (any RexCalling)?
    private let app: any RexAppActivating
    private let isDefaultServer: Bool

    public convenience init(monitor: RexMonitor) {
        let isDefault = CanonicalPath.of(monitor.socketPath) == CanonicalPath.of(RexsideEnvironment.defaultRexSocket)
        self.init(monitor: monitor, caller: nil, app: SystemRexApp(), isDefaultServer: isDefault)
    }

    /// `caller` replaces the monitor's connection (tests); `app` stands in for Rex.app.
    init(monitor: RexMonitor, caller: (any RexCalling)?, app: any RexAppActivating, isDefaultServer: Bool) {
        self.monitor = monitor; self.caller = caller; self.app = app; self.isDefaultServer = isDefaultServer
    }

    // MARK: RexControlling

    public func jump(to location: BlockLocation) async throws {
        var loc = location
        if loc.windowID == nil { loc.windowID = monitor.location(of: loc.blockID)?.windowID }
        let bridge = RexAppBridge(rex: try await rex(), app: app, isDefaultServer: isDefaultServer)
        try await mapping { try await bridge.jump(to: loc) }
    }

    // MARK: Helpers

    /// The connection to call through; waits a little while the monitor is connecting.
    private func rex() async throws -> any RexCalling {
        if let caller { return caller }
        let deadline = ContinuousClock.now + connectWait
        while true {
            if let c = monitor.connection { return c }
            if ContinuousClock.now >= deadline { throw ServiceError.notConnected }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func mapping<T>(_ body: () async throws -> T) async throws -> T {
        do { return try await body() } catch { throw Self.mapped(error) }
    }

    /// Errors as the UI shows them.
    nonisolated static func mapped(_ error: Error) -> Error {
        switch error {
        case let e as RexAPIError:
            switch e.code {
            case "session_not_found": return ServiceError.notFound(L("the session", zh: "会话"))
            case "not_found": return ServiceError.notFound(e.message)
            default: return ServiceError.failed("Rex: \(e.message) (\(e.code))")
            }
        case let e as RexConnectionError:
            switch e {
            case .notOpen, .disconnected: return ServiceError.notConnected
            default: return ServiceError.failed(e.description)
            }
        default:
            return error
        }
    }
}
