import Foundation
import Testing
import RexsideCore
@testable import RexsideUI

/// Where a drag lands in All Tabs (`TabDropPlanner`), from row and title frames as laid out.
@Suite struct TabDragTests {
    func rect(_ y: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: 0, y: y, width: 300, height: h) }

    // Session A: title 0–20, rows a1 24–56, a2 60–92, a3 96–128. Session B: title 140–160, row b1 164–196.
    var rows: [TabDropPlanner.Row] {
        [.init(tab: "a1", session: "A", frame: rect(24, 32)), .init(tab: "a2", session: "A", frame: rect(60, 32)),
         .init(tab: "a3", session: "A", frame: rect(96, 32)), .init(tab: "b1", session: "B", frame: rect(164, 32))]
    }
    var headers: [TabDropPlanner.Header] { [.init(session: "A", frame: rect(0, 20)), .init(session: "B", frame: rect(140, 20))] }
    let order: [SessionID: [WindowID]] = ["A": ["a1", "a2", "a3"], "B": ["b1"]]

    func drop(_ tab: WindowID, _ y: CGFloat, x: CGFloat = 150, headers: [TabDropPlanner.Header]? = nil) -> TabDrop? {
        TabDropPlanner.tabTarget(at: CGPoint(x: x, y: y), dragging: tab, rows: rows, headers: headers ?? self.headers, order: order)
    }

    @Test func tabsOpenAGapBeforeTheRowUnderThePointerOrTheNextOne() {
        #expect(drop("a3", 30) == TabDrop(session: "A", before: "a1", gapBefore: "a1"))
        #expect(drop("a1", 85) == TabDrop(session: "A", before: "a3", gapBefore: "a3"))
        // After the session's last row: the gap closes the session's rows.
        #expect(drop("a1", 120) == TabDrop(session: "A", before: nil, gapBefore: nil))
    }

    @Test func whereItAlreadyIsKeepsItsOwnPlace() {
        #expect(drop("a2", 50) == nil)  // just after a1: where it is
        #expect(drop("a1", 65) == nil)  // just before a2
        #expect(drop("b1", 150) == nil) // first in its own session
        #expect(drop("a1", 40, x: 600) == nil)
        #expect(drop("a3", 400) == nil) // far below the list
    }

    @Test func aHiddenTabInBetweenDoesNotMakeItAMove() {
        // Rex's order in A is a1, p, a2, a3 with p pinned (not among the rows): dropping a1 just before a2 is
        // where it is, not a move behind p.
        let order: [SessionID: [WindowID]] = ["A": ["a1", "p", "a2", "a3"], "B": ["b1"]]
        func drop(_ y: CGFloat) -> TabDrop? {
            TabDropPlanner.tabTarget(at: CGPoint(x: 150, y: y), dragging: "a1", rows: rows, headers: headers, order: order)
        }
        #expect(drop(65) == nil)
        #expect(drop(100) == TabDrop(session: "A", before: "a3", gapBefore: "a3"))
    }

    @Test func intoAnotherSession() {
        #expect(drop("a1", 170) == TabDrop(session: "B", before: "b1", gapBefore: "b1"))
        // On a session's title: first in it.
        #expect(drop("a1", 150) == TabDrop(session: "B", before: "b1", gapBefore: "b1"))
        #expect(drop("b1", 10) == TabDrop(session: "A", before: "a1", gapBefore: "a1"))
        // A folded session with no tabs yet: into it.
        let folded: [TabDropPlanner.Header] = [.init(session: "A", frame: rect(0, 20)), .init(session: "C", frame: rect(210, 20), folded: true)]
        #expect(drop("a1", 215, headers: folded) == TabDrop(session: "C", before: nil, gapBefore: nil, into: true))
    }

    @Test func foldedSessionsTakeTabsIn() {
        let headers: [TabDropPlanner.Header] = [.init(session: "A", frame: rect(0, 20)), .init(session: "B", frame: rect(140, 20), folded: true)]
        let rowsA = rows.filter { $0.session == "A" }
        let t = TabDropPlanner.tabTarget(at: CGPoint(x: 150, y: 150), dragging: "a1", rows: rowsA, headers: headers, order: order)
        #expect(t == TabDrop(session: "B", before: "b1", gapBefore: nil, into: true))
    }

    @Test func sessionsOpenAGapBeforeTheSessionUnderThePointer() {
        let headers3 = headers + [.init(session: "C", frame: rect(220, 20))]
        let bottoms: [SessionID: CGFloat] = ["A": 128, "B": 196, "C": 270]
        func drop(_ s: SessionID, _ y: CGFloat) -> TabDrop? {
            TabDropPlanner.sessionTarget(at: CGPoint(x: 150, y: y), dragging: s, headers: headers3,
                                         lastRowBottom: bottoms, order: ["A", "B", "C"])
        }
        #expect(drop("C", 10) == TabDrop(session: nil, before: "A", gapBefore: "A"))
        #expect(drop("A", 150) == nil)          // before B: where it is
        #expect(drop("A", 190) == TabDrop(session: nil, before: "C", gapBefore: "C"))
        #expect(drop("A", 265) == TabDrop(session: nil, before: nil, gapBefore: nil))
        #expect(drop("C", 190) == nil)          // after B: where it is
        #expect(drop("B", 60) == TabDrop(session: nil, before: "A", gapBefore: "A"))
    }
}
