import Foundation
import Testing
@testable import RexsideCore

@Suite struct SettingsTests {
    @Test func worktreeFolderNames() {
        #expect(WorktreeLayout.directoryName(forBranch: "feat/login") == "feat-login")
    }

    /// Settings files from before repos, agent commands, the hotkey and the review window were removed still load.
    @Test func oldSettingsFilesStillLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"repos":[{"path":"/r/app"}],"agents":[],"hotkey":{"keyCode":38,"modifiers":6400,"display":"⌃⌥⌘J"},"panelSide":"left","submitReviewWithEnter":false,"rexYields":true}"#.utf8)
            .write(to: dir.appendingPathComponent("settings.json"))
        let loaded = try #require(try JSONFile<AppSettings>(dir.appendingPathComponent("settings.json")).load())
        #expect(loaded.panelSide == .left)
        #expect(loaded.rexYields)
    }
}
