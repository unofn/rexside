import Foundation
import RexsideCore

/// Works out which terminal block created a session or window (see `LineageStore`). Rex doesn't say who
/// created a session, so this goes by who was connected when it appeared:
///
/// - A client that joins has a process ID (`principal.pid`). Its parent processes are read as soon as
///   `client_joined` arrives (`RexConnection` does it, `ProcessTree`), because a `rex` command line is
///   gone a few milliseconds later.
/// - When a session or window appears, the client that most likely created it is picked from those
///   connected at that moment (`creator`). The creator is always still connected: it waits for the
///   answer to its request, and the server sends `session_created` / `window_created` before that answer,
///   so its `client_left` comes later on the same connection (seen every time: joined, created, left). A
///   client that already left is not a candidate; counting it made a session created right after a
///   `rex new` finished look like that `rex new`'s.
/// - Every program in a terminal block descends from the block's own process (`process` → `child.pid`),
///   so the first block process among the creator's parents is the block that created it.
/// - That block can still be unknown (its own session may have been created a moment before), so the
///   creation waits a few seconds for it (`resolve`).
///
/// Pure state: the monitor feeds it events and the blocks' process IDs, and records the links it returns.
struct LineageTracker: Sendable {
    /// A client that could create sessions or windows.
    struct Client: Sendable, Equatable {
        var id: ClientID
        /// Its process and parent processes, nearest first. Empty when unknown.
        var chain: [Int32]
        var joinedAt: Date
        /// Join order on this connection, newest highest.
        var order: Int
        /// Sessions it attached to (session event `client_connected`).
        var attached: Set<SessionID> = []
    }

    enum Child: Sendable, Hashable {
        case session(SessionID)
        case window(WindowID, session: SessionID)

        var id: String {
            switch self {
            case .session(let s): s
            case .window(let w, _): w
            }
        }
    }

    /// A creation whose creator is picked but whose creator block isn't known yet.
    struct Pending: Sendable, Equatable {
        var child: Child
        var chain: [Int32]
        var deadline: Date
    }

    struct Link: Sendable, Equatable {
        var child: String
        var parent: BlockLocation
    }

    /// Only clients that joined this recently count. A `rex` command line lives for a moment; one that has
    /// been connected for long (`rex events`, `rex wait`) didn't just create something.
    var maxAge: TimeInterval = 30
    /// How long a creation waits for its creator block's process ID.
    var pendingFor: TimeInterval = 5
    /// How long a `block_owner_changed` with reason `create` names the creator of a following `window_created`.
    var hintFor: TimeInterval = 2
    /// The server's process ID. Terminal blocks' processes are its children, so a client whose parents
    /// don't include it isn't running in a block of this server. nil: unknown, nobody is ruled out.
    var serverPID: Int32?

    private(set) var clients: [ClientID: Client] = [:]
    private(set) var pending: [Pending] = []
    private var joins = 0
    private var hints: [SessionID: (client: ClientID, at: Date)] = [:]

    mutating func joined(_ id: ClientID, kind: String?, chain: [Int32], at now: Date) {
        expire(now)
        // Rex.app creates sessions and windows for the person using it, not for a block.
        guard kind != "app" else { return }
        joins += 1
        clients[id] = Client(id: id, chain: chain, joinedAt: now, order: joins)
    }

    /// A creation already picked its creator, so a client that leaves is simply forgotten.
    mutating func left(_ id: ClientID, at now: Date) {
        clients[id] = nil
        expire(now)
    }

    mutating func attached(_ id: ClientID, to session: SessionID) {
        clients[id]?.attached.insert(session)
    }

    /// `block_owner_changed` with reason `create`: `client` created a block in `session`. When a new window
    /// comes with it, `window_created` follows right after (seen with `rex window new`).
    mutating func blockCreated(in session: SessionID, by client: ClientID, at now: Date) {
        hints[session] = (client, now)
    }

    /// A session or window appeared. Picks its creator now, while the clients connected at this moment are
    /// known; `resolve` then finds the creator's block.
    mutating func created(_ child: Child, at now: Date) {
        expire(now)
        var hint: ClientID?
        if case .window(_, let s) = child, let h = hints.removeValue(forKey: s), now.timeIntervalSince(h.at) <= hintFor {
            hint = h.client
        }
        guard let creator = Self.creator(of: child, among: Array(clients.values), hint: hint, serverPID: serverPID,
                                         now: now, maxAge: maxAge) else { return }
        pending.append(Pending(child: child, chain: creator.chain, deadline: now.addingTimeInterval(pendingFor)))
    }

    /// Links for the pending creations whose creator block is now known, and drops those that waited too
    /// long. `blocks` maps each terminal block's own process ID to the block; a window counts only once
    /// it is in `windows` (the view that shows it is read), so that a block moved into the new window by a
    /// program running in it isn't taken as the window's creator.
    mutating func resolve(blocks: [Int32: BlockLocation], windows: Set<WindowID>, at now: Date) -> [Link] {
        var links: [Link] = []
        pending.removeAll { p in
            if case .window(let w, _) = p.child, !windows.contains(w) { return now >= p.deadline }
            guard let parent = Self.parent(of: p.chain, blocks: blocks) else { return now >= p.deadline }
            if !Self.isInside(parent, p.child) { links.append(Link(child: p.child.id, parent: parent)) }
            return true
        }
        return links
    }

    /// Forgets everything about clients (a new connection: client events start over).
    mutating func reset() {
        clients = [:]; pending = []; hints = [:]; joins = 0; serverPID = nil
    }

    private mutating func expire(_ now: Date) {
        hints = hints.filter { now.timeIntervalSince($0.value.at) <= hintFor }
    }

    // MARK: Pure parts

    /// The client that most likely created `child`, among the connected `clients`.
    ///
    /// - Only clients with a known process chain that runs through the server (inside one of its blocks)
    ///   and that joined at most `maxAge` ago.
    /// - `hint` (a window: the client `block_owner_changed` named) decides alone when given, also when it
    ///   is none of those clients (Rex.app, rexside): then nobody gets the link.
    /// - A session: only clients attached to no session. `rex new` doesn't attach; `rex capture`, `send`,
    ///   `wait` and the like attach to the session they work on, and an agent runs those all the time.
    /// - A window in session S: clients attached to S first (`rex window new -s S` attaches to S).
    /// - Then the one that joined last.
    static func creator(of child: Child, among clients: [Client], hint: ClientID?, serverPID: Int32?, now: Date,
                        maxAge: TimeInterval) -> Client? {
        let live = clients.filter { c in
            !c.chain.isEmpty
                && now.timeIntervalSince(c.joinedAt) <= maxAge
                && (serverPID.map { c.chain.contains($0) } ?? true)
        }
        if let hint { return live.first { $0.id == hint } }
        switch child {
        case .session:
            return live.filter(\.attached.isEmpty).max { $0.order < $1.order }
        case .window(_, let s):
            return live.max { a, b in
                let (x, y) = (a.attached.contains(s), b.attached.contains(s))
                return x != y ? !x : a.order < b.order
            }
        }
    }

    /// The block whose own process is the nearest one in `chain` (a process and its parents, nearest first).
    static func parent(of chain: [Int32], blocks: [Int32: BlockLocation]) -> BlockLocation? {
        for pid in chain { if let loc = blocks[pid] { return loc } }
        return nil
    }

    /// A session is never its own creator's parent, nor a window.
    static func isInside(_ block: BlockLocation, _ child: Child) -> Bool {
        switch child {
        case .session(let s): block.sessionID == s
        case .window(let w, _): block.windowID == w
        }
    }
}
