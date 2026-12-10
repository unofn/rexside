import Foundation
import Testing
import RexsideCore
@testable import RexsideUI

@Suite struct RexLookTests {
    @Test func parsesThemesWithSemanticColors() throws {
        let json = """
        [
          {"id": "night", "appearance": "dark", "semantic": {
            "content": {"colorSpace": "display-p3", "red": 0.9, "green": 0.9, "blue": 0.9, "alpha": 1},
            "accent": {"colorSpace": "extendedSRGB", "red": 0.2, "green": 0.4, "blue": 1}
          }},
          {"id": "paper", "appearance": "light", "semantic": {
            "content": {"red": 0.1, "green": 0.1, "blue": 0.1, "alpha": 1}
          }},
          {"id": "broken", "semantic": {"accent": {"red": 1, "green": 0, "blue": 0}}},
          {"name": "no id"}
        ]
        """
        let themes = RexPalette.parse(Data(json.utf8))
        #expect(Set(themes.keys) == ["night", "paper"])
        let night = try #require(themes["night"])
        #expect(night.isDark)
        #expect(night.tokens["accent"] == RexPalette.RGBA(red: 0.2, green: 0.4, blue: 1, alpha: 1, p3: false))
        #expect(themes["paper"]?.isDark == false)
        #expect(RexPalette.parse(Data("not json".utf8)).isEmpty)
    }

    @Test func bakedFallbackHasWhatTheSidebarUses() {
        for key in ["content", "contentSecondary", "contentTertiary", "surface", "terminalBackground", "strokeSubtle",
                    "accent", "danger", "success", "warning", "info", "terminalAnsi5"] {
            #expect(RexPalette.merinoDark.tokens[key] != nil, "\(key)")
        }
    }

    @Test func readsTheFocusRecordRexStores() {
        #expect(RexLook.sessionID(fromFocusRecord: Data(#"{"sessionID":"session:abc"}"#.utf8)) == "session:abc")
        #expect(RexLook.sessionID(fromFocusRecord: Data("{}".utf8)) == nil)
        #expect(RexLook.sessionID(fromFocusRecord: Data("x".utf8)) == nil)
    }

    @Test func focusedBlockIsTheActiveTabsFocusedPane() {
        let tabs = [RexWindow(id: "w1", label: nil, focusedBlockID: "b1", blocks: [RexBlock(id: "b1", label: nil)]),
                    RexWindow(id: "w2", label: nil, focusedBlockID: "b3",
                              blocks: [RexBlock(id: "b2", label: nil), RexBlock(id: "b3", label: nil)])]
        let s = RexSession(id: "s", label: "s", activeWindowID: "w2", windows: tabs)
        #expect(RexLook.focusedBlock(in: [s], session: "s") == "b3")
        #expect(RexLook.focusedBlock(in: [s], session: "other") == nil)
        #expect(RexLook.focusedBlock(in: [s], session: nil) == nil)
        // No active tab known: only a lone tab with a lone pane is certain.
        var unknown = s
        unknown.activeWindowID = nil
        #expect(RexLook.focusedBlock(in: [unknown], session: "s") == nil)
        let lone = RexSession(id: "l", label: "l", windows: [RexWindow(id: "w", label: nil, focusedBlockID: nil,
                                                                       blocks: [RexBlock(id: "only", label: nil)])])
        #expect(RexLook.focusedBlock(in: [lone], session: "l") == "only")
    }
}
