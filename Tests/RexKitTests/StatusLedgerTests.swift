import Foundation
import Testing
import RexsideCore
@testable import RexKit

@Suite struct StatusLedgerTests {
    let t0 = Date(timeIntervalSince1970: 1_000)

    func rec(_ state: AgentState, _ dt: TimeInterval = 0, id: String = "") -> StatusRecord {
        StatusRecord(id: id, state: state, updatedAt: t0.addingTimeInterval(dt))
    }

    @Test func eventsAtOrBelowAReadSeqAreSkipped() {
        var l = StatusLedger()
        l.load([rec(.blocked, 2)], block: "b", seq: 10)
        // Queued before the read ran: already part of it (and older).
        let r1 = l.apply(.set(id: "", record: rec(.working, 1)), block: "b", seq: 9)
        #expect(!r1)
        let r2 = l.apply(.removed(ids: [""]), block: "b", seq: 10)
        #expect(!r2)
        #expect(l.records["b"]?[""]?.state == .blocked)
        let r3 = l.apply(.set(id: "", record: rec(.done, 3)), block: "b", seq: 11)
        #expect(r3)
        #expect(l.records["b"]?[""]?.state == .done)
    }

    @Test func aReadInFlightCannotResurrectARemovedRecord() {
        var l = StatusLedger()
        l.beginRead("b")
        // While the read runs: the record appears and is removed again.
        let r4 = l.apply(.set(id: "", record: rec(.working, 1)), block: "b", seq: 3)
        #expect(!r4)
        let r5 = l.apply(.removed(ids: [""]), block: "b", seq: 4)
        #expect(!r5)
        // The read started before both events and still saw the record.
        let r6 = l.endRead("b", result: ([rec(.working, 1)], 2))
        #expect(r6)
        #expect(l.records["b"] == nil)
    }

    @Test func heldEventsIncludedInTheReadAreNotAppliedTwice() {
        var l = StatusLedger()
        l.beginRead("b")
        l.apply(.set(id: "", record: rec(.working, 1)), block: "b", seq: 3)
        l.apply(.set(id: "", record: rec(.blocked, 2)), block: "b", seq: 5)
        // The read ran after seq 4: it has working→… but not the blocked report.
        l.endRead("b", result: ([rec(.working, 1)], 4))
        #expect(l.records["b"]?[""]?.state == .blocked)
    }

    @Test func aFailedReadReplaysEverything() {
        var l = StatusLedger()
        l.beginRead("b")
        l.apply(.set(id: "", record: rec(.working, 1)), block: "b", seq: 3)
        l.apply(.set(id: "sub", record: rec(.blocked, 2)), block: "b", seq: 4)
        l.endRead("b", result: nil)
        #expect(l.records["b"]?.count == 2)
        #expect(l.records["b"]?["sub"]?.id == "sub")
    }

    @Test func forgettingABlockDropsItsReadInFlight() {
        var l = StatusLedger()
        l.beginRead("b")
        l.forget("b")
        let r7 = l.endRead("b", result: ([rec(.working)], 1))
        #expect(!r7)
        #expect(l.records["b"] == nil)
    }

    @Test func removingTheLastRecordRemovesTheBlock() {
        var l = StatusLedger()
        l.apply(.set(id: "", record: rec(.working)), block: "b", seq: 1)
        l.apply(.set(id: "x", record: rec(.idle)), block: "b", seq: 2)
        l.apply(.removed(ids: [""]), block: "b", seq: 3)
        #expect(l.records["b"]?.keys.sorted() == ["x"])
        l.apply(.removed(ids: ["x"]), block: "b", seq: 4)
        #expect(l.records["b"] == nil)
    }

    @Test func emptyReadMeansNoRecords() {
        var l = StatusLedger()
        l.apply(.set(id: "", record: rec(.working)), block: "b", seq: 1)
        l.beginRead("b")
        l.endRead("b", result: ([], 5))
        #expect(l.records["b"] == nil)
    }
}

@Suite struct PathTests {
    @Test func tmpAndPrivateTmpAreTheSame() {
        #expect(CanonicalPath.of("/tmp") == "/private/tmp")
        #expect(CanonicalPath.of("/private/tmp/") == "/private/tmp")
        // A leaf that doesn't exist keeps its name under the resolved parent.
        #expect(CanonicalPath.of("/tmp/rexside-no-such-dir/a/../b") == "/private/tmp/rexside-no-such-dir/b")
        #expect(CanonicalPath.of("//tmp/./x//") == "/private/tmp/x")
    }

    @Test func insideNeedsAPathBoundary() {
        #expect(CanonicalPath.isInside("/a/b", "/a/b"))
        #expect(CanonicalPath.isInside("/a/b/c", "/a/b"))
        #expect(!CanonicalPath.isInside("/a/bc", "/a/b"))
        #expect(!CanonicalPath.isInside("/a", "/a/b"))
        #expect(CanonicalPath.isInside("/anything", "/"))
    }

}
