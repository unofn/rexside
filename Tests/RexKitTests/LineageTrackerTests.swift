import Foundation
import Testing
import Darwin
import RexsideCore
@testable import RexKit

/// The pure parts of lineage: reading parent processes, picking the creator, finding its block.
struct LineageTrackerTests {
    // Process IDs in these tests: 10 is the Rex server; 50, 60 and 70 are terminal blocks' own processes.
    static let server: Int32 = 10
    static let a = BlockLocation(sessionID: "s-a", windowID: "w-a", blockID: "b-a")
    static let b = BlockLocation(sessionID: "s-b", windowID: "w-b", blockID: "b-b")
    static let c = BlockLocation(sessionID: "s-c", windowID: "w-c1", blockID: "b-c")
    static let blocks: [Int32: BlockLocation] = [50: a, 60: b, 70: c]
    static let windows: Set<WindowID> = ["w-a", "w-b", "w-c1"]
    let t0 = Date(timeIntervalSinceReferenceDate: 1000)

    func tracker() -> LineageTracker {
        var t = LineageTracker()
        t.serverPID = Self.server
        return t
    }

    @Test func processTreeReadsParentsUntilLaunchd() {
        let me = getpid()
        let chain = ProcessTree.chain(from: me)
        #expect(chain.first == me)
        #expect(chain.count >= 2 && chain[1] == getppid())
        #expect(!chain.contains(1))
        #expect(ProcessTree.parent(of: me) == getppid())
        // A process that doesn't exist (pids stay below 100000 on macOS).
        #expect(ProcessTree.parent(of: 999_999) == nil)
        #expect(ProcessTree.chain(from: 999_999).isEmpty)
        #expect(ProcessTree.chain(from: 1).isEmpty)
    }

    @Test func parentIsTheNearestBlockProcessUpTheChain() {
        #expect(LineageTracker.parent(of: [101, 50, Self.server], blocks: Self.blocks) == Self.a)
        // A program deep inside an agent's tool shell: still the agent's block.
        #expect(LineageTracker.parent(of: [400, 300, 200, 60, Self.server], blocks: Self.blocks) == Self.b)
        #expect(LineageTracker.parent(of: [400, 300, Self.server], blocks: Self.blocks) == nil)
        #expect(LineageTracker.parent(of: [], blocks: Self.blocks) == nil)
    }

    @Test func aSessionBelongsToTheCommandLineThatJustJoinedOnceItsBlockIsKnown() {
        var t = tracker()
        t.joined("cli-1", kind: "cli", chain: [101, 50, Self.server], at: t0)
        t.created(.session("s-new"), at: t0 + 0.01)
        // The creator's block isn't known yet (its own session is still being read): wait.
        #expect(t.resolve(blocks: [:], windows: [], at: t0 + 0.02).isEmpty)
        #expect(t.pending.count == 1)
        // The command line has left meanwhile; the creator was picked when the session appeared.
        t.left("cli-1", at: t0 + 0.03)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0 + 0.1)
            == [.init(child: "s-new", parent: Self.a)])
        #expect(t.pending.isEmpty)
    }

    @Test func anUnresolvedCreationIsDroppedAfterAWhile() {
        var t = tracker()
        t.joined("cli-1", kind: "cli", chain: [101, 55, Self.server], at: t0)
        t.created(.session("s-new"), at: t0)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0 + 1).isEmpty)
        #expect(t.pending.count == 1)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0 + t.pendingFor + 0.1).isEmpty)
        #expect(t.pending.isEmpty)
        // Known only after giving up: too late.
        #expect(t.resolve(blocks: [55: Self.a], windows: Self.windows, at: t0 + 10).isEmpty)
    }

    @Test func theLastJoinedCommandLineInABlockWins() {
        var t = tracker()
        t.joined("cli-a", kind: "cli", chain: [101, 50, Self.server], at: t0)
        t.joined("cli-b", kind: "agent", chain: [201, 60, Self.server], at: t0 + 0.1)
        // Started outside any block of this server (another terminal app): not a candidate.
        t.joined("cli-out", kind: "cli", chain: [301, 300], at: t0 + 0.2)
        t.created(.session("s-new"), at: t0 + 0.3)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0 + 0.3) == [.init(child: "s-new", parent: Self.b)])
    }

    @Test func whoCannotHaveCreatedASession() {
        func link(_ setup: (inout LineageTracker) -> Void, at: TimeInterval = 0.5) -> [LineageTracker.Link] {
            var t = tracker()
            setup(&t)
            t.created(.session("s-new"), at: t0 + at)
            return t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0 + at)
        }
        // Rex.app, even from a process under a block (it isn't).
        #expect(link { $0.joined("app", kind: "app", chain: [101, 50, Self.server], at: t0) }.isEmpty)
        // Process chain unknown (it exited before it could be read).
        #expect(link { $0.joined("gone", kind: "cli", chain: [], at: t0) }.isEmpty)
        // Not under the server.
        #expect(link { $0.joined("out", kind: "cli", chain: [101, 50, 7], at: t0) }.isEmpty)
        // Attached to a session: `rex capture` and the like, which an agent runs all the time.
        #expect(link {
            $0.joined("capture", kind: "cli", chain: [101, 50, Self.server], at: t0)
            $0.attached("capture", to: "s-b")
        }.isEmpty)
        // Connected for long: `rex events`.
        #expect(link({ $0.joined("events", kind: "cli", chain: [101, 50, Self.server], at: t0) }, at: 31).isEmpty)
        // Left already, even just now: a creator's `client_left` comes after what it created. (A session
        // the test's own client made right after a `rex new` finished was taken for that one's.)
        #expect(link({
            $0.joined("done", kind: "cli", chain: [101, 50, Self.server], at: t0)
            $0.left("done", at: t0 + 0.1)
        }, at: 0.11).isEmpty)
        // The server's process ID unknown: every chain counts.
        var t = LineageTracker()
        t.joined("x", kind: "other", chain: [101, 50, 7], at: t0)
        t.created(.session("s-new"), at: t0)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0) == [.init(child: "s-new", parent: Self.a)])
    }

    @Test func aWindowGoesToTheClientThatCreatedItsBlock() {
        var t = tracker()
        t.joined("opener", kind: "cli", chain: [101, 50, Self.server], at: t0)
        t.attached("opener", to: "s-c")
        t.joined("capture", kind: "cli", chain: [201, 60, Self.server], at: t0 + 0.1)
        t.attached("capture", to: "s-c")
        // `block_owner_changed` (create) names the opener, then `window_created`.
        t.blockCreated(in: "s-c", by: "opener", at: t0 + 0.2)
        t.created(.window("w-c2", session: "s-c"), at: t0 + 0.2)
        // Not before the window is in the session's view.
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows, at: t0 + 0.3).isEmpty)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows.union(["w-c2"]), at: t0 + 0.4)
            == [.init(child: "w-c2", parent: Self.a)])
    }

    @Test func aWindowWhoseBlockRexAppCreatedHasNoParent() {
        var t = tracker()
        t.joined("capture", kind: "cli", chain: [201, 60, Self.server], at: t0)
        t.attached("capture", to: "s-c")
        t.blockCreated(in: "s-c", by: "client:rex-app", at: t0 + 0.1)
        t.created(.window("w-c2", session: "s-c"), at: t0 + 0.1)
        #expect(t.pending.isEmpty)
    }

    @Test func withoutAHintAClientAttachedToTheSessionComesFirst() {
        var t = tracker()
        t.joined("opener", kind: "cli", chain: [101, 50, Self.server], at: t0)
        t.attached("opener", to: "s-c")
        t.joined("ls", kind: "cli", chain: [201, 60, Self.server], at: t0 + 0.1)
        t.created(.window("w-c2", session: "s-c"), at: t0 + 0.2)
        #expect(t.resolve(blocks: Self.blocks, windows: Self.windows.union(["w-c2"]), at: t0 + 0.2)
            == [.init(child: "w-c2", parent: Self.a)])
        // A stale hint doesn't count.
        var u = tracker()
        u.joined("opener", kind: "cli", chain: [101, 50, Self.server], at: t0)
        u.blockCreated(in: "s-c", by: "client:rex-app", at: t0)
        u.created(.window("w-c2", session: "s-c"), at: t0 + 5)
        #expect(u.resolve(blocks: Self.blocks, windows: Self.windows.union(["w-c2"]), at: t0 + 5).count == 1)
    }

    @Test func neverLinksAChildToABlockInsideIt() {
        var t = tracker()
        // A program in block c (window w-c1) moves its own block into a new window w-c2.
        t.joined("mover", kind: "cli", chain: [101, 70, Self.server], at: t0)
        t.created(.window("w-c2", session: "s-c"), at: t0)
        let moved = BlockLocation(sessionID: "s-c", windowID: "w-c2", blockID: "b-c")
        #expect(t.resolve(blocks: [70: moved], windows: ["w-c2"], at: t0 + 0.1).isEmpty)
        #expect(t.pending.isEmpty)
        // A session whose creator block is inside it.
        var u = tracker()
        u.joined("x", kind: "cli", chain: [101, 50, Self.server], at: t0)
        u.created(.session("s-a"), at: t0)
        #expect(u.resolve(blocks: Self.blocks, windows: Self.windows, at: t0).isEmpty)
        // A window in the creator's own session (a lead opening a worker tab) is fine.
        var v = tracker()
        v.joined("lead", kind: "cli", chain: [101, 70, Self.server], at: t0)
        v.attached("lead", to: "s-c")
        v.created(.window("w-c2", session: "s-c"), at: t0)
        #expect(v.resolve(blocks: Self.blocks, windows: Self.windows.union(["w-c2"]), at: t0) == [.init(child: "w-c2", parent: Self.c)])
    }

    @Test func clientsThatLeftAreForgotten() {
        var t = tracker()
        t.joined("a", kind: "cli", chain: [101, 50, Self.server], at: t0)
        t.joined("b", kind: "cli", chain: [201, 60, Self.server], at: t0 + 1)
        t.left("a", at: t0 + 2)
        #expect(Set(t.clients.keys) == ["b"])
        t.reset()
        #expect(t.clients.isEmpty && t.serverPID == nil)
    }
}
