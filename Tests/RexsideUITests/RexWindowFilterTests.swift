import CoreGraphics
import Testing
@testable import RexsideUI

@Suite struct RexWindowFilterTests {
    let big = CGSize(width: 1066, height: 916)
    /// The dialog the panel once followed on the real machine (events.log, 10:11:44).
    let dialog = CGSize(width: 371, height: 214)

    @Test func rexMainWindowIsFollowed() {
        #expect(RexWindowFilter.isMainWindow(size: big, ax: .found(subrole: "AXStandardWindow", identifier: "session-AppWindow-1")))
        // Any size: AX knows it's a main window.
        #expect(RexWindowFilter.isMainWindow(size: dialog, ax: .found(subrole: "AXStandardWindow", identifier: "session-AppWindow-2")))
    }

    @Test func standardWindowWithoutIdentifierIsFollowed() {
        #expect(RexWindowFilter.isMainWindow(size: big, ax: .found(subrole: "AXStandardWindow", identifier: nil)))
        #expect(RexWindowFilter.isMainWindow(size: big, ax: .found(subrole: "AXStandardWindow", identifier: "")))
    }

    @Test func dialogsSheetsAndSettingsAreNot() {
        #expect(!RexWindowFilter.isMainWindow(size: dialog, ax: .found(subrole: "AXDialog", identifier: nil)))
        #expect(!RexWindowFilter.isMainWindow(size: big, ax: .found(subrole: "AXSystemDialog", identifier: nil)))
        #expect(!RexWindowFilter.isMainWindow(size: big, ax: .found(subrole: nil, identifier: "session-AppWindow-1")))
        // Rex Settings is a standard window, but not a session window.
        #expect(!RexWindowFilter.isMainWindow(size: CGSize(width: 700, height: 500),
                                              ax: .found(subrole: "AXStandardWindow", identifier: "com_apple_SwiftUI_Settings_window")))
        #expect(!RexWindowFilter.isMainWindow(size: big, ax: .found(subrole: "AXStandardWindow", identifier: "Rex Settings")))
    }

    @Test func unmatchedWindowWhileRexListsItsSessionWindowIsNot() {
        // A big sheet or open panel: a separate window-server window that isn't in Rex's AX window list.
        #expect(!RexWindowFilter.isMainWindow(size: CGSize(width: 800, height: 500), ax: .notFound(listsSessionWindow: true)))
        #expect(!RexWindowFilter.isMainWindow(size: big, ax: .notFound(listsSessionWindow: true)))
    }

    @Test func sessionWindowRule() {
        #expect(RexWindowFilter.isSessionWindow(subrole: "AXStandardWindow", identifier: "session-AppWindow-1"))
        #expect(RexWindowFilter.isSessionWindow(subrole: "AXStandardWindow", identifier: nil))
        #expect(!RexWindowFilter.isSessionWindow(subrole: "AXStandardWindow", identifier: "com_apple_SwiftUI_Settings_window"))
        #expect(!RexWindowFilter.isSessionWindow(subrole: "AXDialog", identifier: "session-AppWindow-1"))
    }

    @Test func withoutAnAnswerFromAXOnlyBigWindowsCount() {
        // No permission or no answer, or AX lists no session window at all: only the size to go by.
        for ax in [RexWindowAX.unavailable, .notFound(listsSessionWindow: false)] {
            #expect(RexWindowFilter.isMainWindow(size: big, ax: ax))
            #expect(!RexWindowFilter.isMainWindow(size: dialog, ax: ax))
            #expect(RexWindowFilter.isMainWindow(size: CGSize(width: 480, height: 320), ax: ax))
            #expect(!RexWindowFilter.isMainWindow(size: CGSize(width: 479, height: 900), ax: ax))
            #expect(!RexWindowFilter.isMainWindow(size: CGSize(width: 1200, height: 319), ax: ax))
        }
    }
}
