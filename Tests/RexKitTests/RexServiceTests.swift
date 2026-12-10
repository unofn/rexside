import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// `RexService` without a server. Jumping itself can't be exercised on an isolated server (there is no Rex.app
/// client there); see RexAppBridgeTests for its call sequence.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct RexServiceTests {
    @Test func callsWithoutAConnectionFailClearly() async throws {
        let monitor = RexMonitor(socketPath: RexTestServer.scratch.appendingPathComponent("t-none.sock").path)
        let service = RexService(monitor: monitor)
        service.connectWait = .milliseconds(100)
        let loc = BlockLocation(sessionID: "session:x", windowID: nil, blockID: "block:x")
        await #expect(throws: ServiceError.notConnected) { try await service.jump(to: loc) }
    }
}
