import Foundation
import Testing
import RexsideCore
@testable import RexsideUI

@Suite struct WiringSmokeTests {
    @MainActor @Test func servicesBuildFromEnvironment() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rexside-wiring-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let env = RexsideEnvironment(["REXSIDE_REX_SERVER": "unix:///nonexistent/rex.sock", "REXSIDE_DATA_DIR": dir.path])
        let services = ServiceWiring.make(env: env)
        #expect(services.monitor.socketPath == "/nonexistent/rex.sock")
        #expect(services.repoOverview.repos.isEmpty)
        #expect(services.settings.settings.panelSide == .left) // decisions 9: left of Rex by default
    }
}
