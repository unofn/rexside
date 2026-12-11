import Foundation
import Observation
import RexsideCore

/// Live model of one Rex server: sessions, windows, blocks, program status, recent output, cwds.
/// Connects with `session.attach_all` (scope `all`), reads the full state, then applies events.
/// Reconnects with backoff whenever the connection drops and re-reads everything; meanwhile the last
/// known state stays and `connectionState` says it is disconnected.
@MainActor
@Observable
public final class RexMonitor {
    public private(set) var connectionState: RexConnectionState = .connecting
    /// Sessions in server order.
    public private(set) var sessions: [RexSession] = []
    /// Status records per block, keyed by record id ("" for the root record).
    public var records: [BlockID: [String: StatusRecord]] { ledger.records }
    /// Recent plain-text output per agent block.
    public private(set) var lastLines: [BlockID: [String]] = [:]
    /// Working directory per terminal block, when known (from `process`).
    public private(set) var cwds: [BlockID: String] = [:]
    /// The overview: every block with status, sorted (see `Agent.overviewOrder`).
    public private(set) var agents: [Agent] = []
    /// Process, directory and title of every terminal block, for naming tabs like Rex.app (decisions 9).
    /// Read once per connection and per new block, then kept current by the terminal's `process_changed`,
    /// `pwd_changed` and `title_changed` events. Only real changes are published.
    public internal(set) var terminals: [BlockID: TerminalInfo] = [:]
    /// Every tab as a sidebar row, sessions and tabs in Rex's order.
    public var tabs: [TabItem] { RexTabs.build(sessions: sessions, agents: agents, terminals: terminals) }
    /// Bumped on every applied change; handy for tests waiting on a condition.
    public private(set) var generation = 0

    /// The live connection, for services that call Rex (jump, create session, send text).
    public private(set) var connection: RexConnection?

    @ObservationIgnored public let socketPath: String
    @ObservationIgnored public var lastLineCount = 4
    @ObservationIgnored public var outputRefreshInterval: Duration = .seconds(2)
    /// Whether a process still runs (a record whose reporter exited doesn't count, `StatusRecord.running`).
    @ObservationIgnored var processAlive: (Int32) -> Bool = { pid in kill(pid, 0) == 0 || errno == EPERM }
    /// While nothing shows recent output (the side panel is hidden) the periodic re-read stops; reads on a
    /// state change go on. Un-pausing re-reads everything at once.
    @ObservationIgnored public var outputRefreshPaused = false {
        didSet { if oldValue, !outputRefreshPaused, let c = connection { refreshAllOutput(c) } }
    }
    /// Wait before the first reconnect attempt; it doubles with each failed attempt up to `reconnectMaxDelay`.
    @ObservationIgnored public var reconnectDelay: Duration = .milliseconds(500)
    @ObservationIgnored public var reconnectMaxDelay: Duration = .seconds(5)
    /// Shortest gap between two `process` reads of one block (see `fetchCwd`): a shell that keeps
    /// reporting its directory (`pwd_changed`) gets one read per interval, not one per report.
    @ObservationIgnored public var processReadInterval: Duration = .milliseconds(300)
    /// Where links "this block created that session or window" go, and where `Agent.spawnedBy` comes from.
    /// Set before `start()`; nil leaves lineage out.
    @ObservationIgnored public var lineage: LineageStore?

    /// Terminal titles as programs set them, per block (agents' blocks are read; `title_changed` for any).
    private(set) var titles: [BlockID: TerminalTitle] = [:]
    /// Each terminal block's own process (`process` → `child.pid`), for lineage.
    @ObservationIgnored private(set) var childPIDs: [BlockID: Int32] = [:]

    private var ledger = StatusLedger()
    @ObservationIgnored private var since: [BlockID: (state: AgentState, date: Date)] = [:]
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var outputTask: Task<Void, Never>?
    @ObservationIgnored private var viewFetches: [SessionID: Task<Void, Never>] = [:]
    @ObservationIgnored private var viewDirty: Set<SessionID> = []
    @ObservationIgnored private var transitionObservers: [UUID: @MainActor (AgentTransition) -> Void] = [:]
    @ObservationIgnored private var attempt = 0
    /// Counts connections; results of calls made on an older connection are dropped.
    @ObservationIgnored private var epoch = 0
    /// Sessions destroyed on this connection, so a late view can't bring one back. IDs are never reused:
    /// only an undone close brings a session or tab back, with its old ID (`session_created`, `window_created`).
    @ObservationIgnored private var destroyed: Set<SessionID> = []
    /// Tabs closed on this connection (`window_closed`), to tell one an undo brought back from a new one.
    @ObservationIgnored private var closedWindows: Set<WindowID> = []
    @ObservationIgnored private var outputInFlight: Set<BlockID> = []
    /// Where each terminal's process name came from lately, newest last (tests print it when a check fails).
    @ObservationIgnored var processTrace: [BlockID: [String]] = [:]
    /// The foreground process Rex's last `process_changed` named, per block.
    @ObservationIgnored private var eventProcess: [BlockID: String] = [:]
    /// The wait before the next check of a process a read saw but no event reported (`recheckProcess`).
    @ObservationIgnored private var processRecheck: [BlockID: Duration] = [:]
    /// Latest cwd fetch per block; an older fetch that answers late is dropped.
    @ObservationIgnored private var cwdFetch: [BlockID: Int] = [:]
    @ObservationIgnored private var cwdFetchCounter = 0
    /// Blocks with a `process` read under way, and those asked for again meanwhile (one more read follows).
    @ObservationIgnored private var processReading: Set<BlockID> = []
    @ObservationIgnored private var processReadAgain: Set<BlockID> = []
    /// `process` calls made so far (tests of the throttle).
    @ObservationIgnored private(set) var processReadCount = 0
    /// Blocks whose title was read or reported on this connection (or a read is on the way).
    @ObservationIgnored private var titleRead: Set<BlockID> = []
    /// The `seq` the stored title of a block is from; an older read that answers late is dropped.
    @ObservationIgnored private var titleSeq: [BlockID: Int] = [:]
    @ObservationIgnored private var spawns = LineageTracker()
    @ObservationIgnored private var ownClientID: ClientID?

    public init(socketPath: String) {
        self.socketPath = socketPath
    }

    // MARK: Lifecycle

    public func start() {
        guard runTask == nil else { return }
        runTask = Task { [weak self] in await self?.run() }
        outputTask = Task { [weak self] in await self?.refreshOutputLoop() }
    }

    public func stop() {
        runTask?.cancel(); runTask = nil
        outputTask?.cancel(); outputTask = nil
        epoch += 1
        let c = connection
        connection = nil
        Task { await c?.close() }
    }

    /// Registers a callback for agent state changes. Not called for the state read on (re)connect.
    @discardableResult
    public func observeTransitions(_ f: @escaping @MainActor (AgentTransition) -> Void) -> UUID {
        let id = UUID()
        transitionObservers[id] = f
        return id
    }

    public func removeObserver(_ id: UUID) { transitionObservers[id] = nil }

    /// Drops the current connection as if the server had gone away (tests); the monitor reconnects.
    func dropConnection() async {
        await connection?.close()
    }

    private func run() async {
        while !Task.isCancelled {
            if case .disconnected = connectionState {} else { connectionState = .connecting }
            var reason = "connection closed"
            let c = RexConnection(socketPath: socketPath)
            do {
                try await c.open()
                guard !Task.isCancelled else { await c.close(); break }
                epoch += 1
                destroyed = []
                closedWindows = []
                // What the last connection's events said; the new one starts from fresh reads.
                eventProcess = [:]; processRecheck = [:]
                ownClientID = await c.clientID
                spawns.reset()
                let attach = try await c.attachAll(scope: "all")
                do {
                    spawns.serverPID = try await c.serverPID()
                } catch where Self.isSkippable(error) {}
                try await loadSnapshot(c, sessions: attach.sessions)
                connection = c
                connectionState = .connected
                attempt = 0
                refreshAllOutput(c)
                for await event in c.events {
                    if Task.isCancelled { break }
                    handle(event, c)
                }
            } catch {
                reason = "\(error)"
            }
            await c.close()
            if connection === c { connection = nil }
            if Task.isCancelled { break }
            let delay = min(reconnectMaxDelay, reconnectDelay * (1 << min(attempt, 16)))
            attempt += 1
            let seconds = Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18
            connectionState = .disconnected(reason: reason, retryAt: Date().addingTimeInterval(seconds))
            try? await Task.sleep(for: delay)
        }
    }

    // MARK: Snapshot

    /// Reads everything. No transitions: the state read on (re)connect isn't a change.
    private func loadSnapshot(_ c: RexConnection, sessions list: [(SessionID, String)]) async throws {
        // One session or block that fails to answer (closed meanwhile, busy, an internal error) is skipped
        // rather than failing the whole connect; only a lost connection ends it.
        var loaded: [RexSession] = []
        var skipped = false
        for (id, label) in list {
            do {
                var v = try await c.view(session: id)
                if v.label.isEmpty { v.label = label }
                loaded.append(v)
            } catch where Self.isSkippable(error) {
                skipped = true
                continue
            }
        }
        // Events queued meanwhile are applied afterwards; the ledger skips those a read already includes.
        var fresh = StatusLedger()
        for s in loaded {
            for (_, b) in s.allBlocks where b.isTerminal {
                do {
                    let r = try await c.programStatusWithSeq(session: s.id, block: b.id)
                    fresh.load(r.records, block: b.id, seq: r.seq)
                } catch where Self.isSkippable(error) {
                    continue // its later events still arrive
                }
            }
        }
        sessions = loaded
        ledger = fresh
        let live = Set(loaded.flatMap { $0.allBlocks.map(\.block.id) })
        lastLines = lastLines.filter { live.contains($0.key) }
        cwds = cwds.filter { live.contains($0.key) }
        // Titles and processes stay until they are read again (seqs start over on a new connection).
        titles = titles.filter { live.contains($0.key) }
        childPIDs = childPIDs.filter { live.contains($0.key) }
        terminals = terminals.filter { live.contains($0.key) }
        titleRead = []
        titleSeq = [:]
        outputInFlight = []
        cwdFetch = [:]
        processReading = []
        processReadAgain = []
        // Links of sessions and windows that are gone. Not after a partial read: a skipped session's
        // windows would lose theirs.
        if let lineage, !skipped {
            lineage.prune(keeping: Set(list.map(\.0)).union(loaded.flatMap { $0.windows.map(\.id) }))
        }
        // Keep "since" across reconnects when the state didn't change; otherwise take updated_at.
        for (block, recs) in fresh.records {
            guard let rep = StatusRecord.representative(of: Array(recs.values)) else { continue }
            if let s = since[block], s.state == rep.state { continue }
            since[block] = (rep.state, rep.updatedAt)
        }
        since = since.filter { fresh.records[$0.key] != nil }
        rebuild(transitionsFrom: nil)
        // Every terminal's process, directory and title, for naming its tab (not only agents').
        for s in loaded {
            for (_, b) in s.allBlocks where b.isTerminal {
                fetchCwd(c, session: s.id, block: b.id)
                readTitle(c, session: s.id, block: b.id)
            }
        }
    }

    /// An error about one request (the server answered, or didn't in time), not about the connection.
    nonisolated static func isSkippable(_ error: any Error) -> Bool {
        switch error {
        case is RexAPIError: true
        case RexConnectionError.timeout, RexConnectionError.requestTooLarge: true
        default: false
        }
    }

    // MARK: Events

    private func handle(_ event: RexEvent, _ c: RexConnection) {
        let p = event.payload
        switch event.type {
        case "client_joined":
            let client = p["client"] ?? .null
            guard let id = client["client_id"]?.string, id != ownClientID else { return }
            spawns.joined(id, kind: client["info"]?["kind"]?.string, chain: event.clientProcesses ?? [], at: Date())
        case "client_left":
            if let id = p["client_id"]?.string { spawns.left(id, at: Date()) }
        case "session_created":
            if let id = p["session"]?["session_id"]?.string {
                // An undone close: the session is back where it was, keeping its lineage.
                if destroyed.remove(id) == nil { noteCreated(.session(id)) }
                fetchView(c, id)
            }
        case "session_destroyed":
            if let id = p["session_id"]?.string { destroyed.insert(id); removeSession(id) }
        case "session_moved":
            refreshOrder(c)
        case "session_event":
            guard let sid = p["session_id"]?.string, let inner = p["event"] else { return }
            handleSessionEvent(sid, type: inner["type"]?.string ?? "", payload: inner["payload"] ?? .null, seq: event.seq, c)
        default:
            break
        }
    }

    private func handleSessionEvent(_ sid: SessionID, type: String, payload p: JSONValue, seq: Int, _ c: RexConnection) {
        switch type {
        case "block_event":
            guard let block = p["block_id"]?.string, p["creator_name"]?.string == RexConnection.terminal else { return }
            let body = p["payload"] ?? .null
            switch p["name"]?.string {
            case "program_status_changed":
                guard let id = body["id"]?.string, let rec = body["record"],
                      let record = RexConnection.parseRecord(id: id)(rec) else { return }
                applyStatus(.set(id: id, record: record), block: block, seq: seq, c)
            case "program_status_removed":
                let ids = body["ids"]?.array?.compactMap(\.string) ?? []
                guard !ids.isEmpty else { return }
                applyStatus(.removed(ids: ids), block: block, seq: seq, c)
            case "process_changed":
                // The event carries the new foreground process and the processes between it and the
                // terminal's own one; the first readable cwd among them is the block's cwd (as `process`).
                // It is newer than any read under way, so that read's answer is dropped.
                let info = TerminalProcesses(body)
                cwdFetch[block] = nil
                trace(block, "event seq \(seq): \(info.foregroundName ?? "-")")
                let name = RexNaming.processName(info.foregroundName)
                eventProcess[block] = name
                processRecheck[block] = nil
                applyProcessName(block, name)
                dropExitedPrograms()
                if let cwd = info.cwd {
                    applyCwd(block, cwd)
                    // The terminal's own process isn't in the event; read it if it isn't known yet.
                    if lineage != nil, childPIDs[block] == nil, location(of: block) != nil {
                        fetchCwd(c, session: sid, block: block)
                    }
                } else {
                    fetchCwd(c, session: sid, block: block)
                }
            case "pwd_changed":
                fetchCwd(c, session: sid, block: block)
            case "title_changed":
                applyTitle(block, TerminalTitle(body), seq: seq)
            default:
                break
            }
        case "window_created":
            if let w = p["window_id"]?.string, closedWindows.remove(w) == nil { noteCreated(.window(w, session: sid)) }
        case "window_closed":
            if let w = p["window_id"]?.string { closedWindows.insert(w) }
        case "block_owner_changed":
            // The client that created a block; a window created with it follows (see `LineageTracker`).
            if p["reason"]?.string == "create", let owner = p["owner"]?.string {
                spawns.blockCreated(in: sid, by: owner, at: Date())
            }
        case "client_connected":
            if let id = p["client_id"]?.string { spawns.attached(id, to: sid) }
        case "session_view_changed":
            let rev = p["revision"]?.int ?? Int.max
            if let s = sessions.first(where: { $0.id == sid }), rev <= s.revision { return }
            fetchView(c, sid)
        case "session_label_changed":
            if let i = sessions.firstIndex(where: { $0.id == sid }), let label = p["label"]?.string {
                sessions[i].label = label
                rebuild(transitionsFrom: nil)
            }
        case "block_closed":
            if let block = p["block_id"]?.string {
                let before = snapshotStates()
                forget(block)
                rebuild(transitionsFrom: before)
            }
        default:
            break
        }
    }

    private func applyStatus(_ change: StatusChange, block: BlockID, seq: Int, _ c: RexConnection) {
        let before = snapshotStates()
        guard ledger.apply(change, block: block, seq: seq) else { return }
        noteSince(block)
        rebuild(transitionsFrom: before)
        if case .set = change {
            refreshOutput(c, block: block)
            // The agent changed state, so it is running by now: if its cwd couldn't be read before, try again.
            let now = agents.first { $0.id == block }?.state
            if let sid = location(of: block)?.sessionID {
                if cwds[block] == nil, cwdFetch[block] == nil, now != before[block]?.state {
                    fetchCwd(c, session: sid, block: block)
                }
                readTitle(c, session: sid, block: block)
            }
        }
    }

    private func fetchView(_ c: RexConnection, _ sid: SessionID) {
        guard !destroyed.contains(sid) else { return }
        if viewFetches[sid] != nil { viewDirty.insert(sid); return }
        let e = epoch
        viewFetches[sid] = Task { [weak self] in
            var result: RexSession?
            var gone = false
            do {
                result = try await c.view(session: sid)
            } catch let err as RexAPIError where err.code == "session_not_found" {
                gone = true
            } catch {}
            guard let self, self.epoch == e else { return }
            if let result { self.applyView(result, c) }
            if gone { self.destroyed.insert(sid); self.removeSession(sid) }
            self.viewFetchFinished(c, sid)
        }
    }

    private func viewFetchFinished(_ c: RexConnection, _ sid: SessionID) {
        viewFetches[sid] = nil
        if viewDirty.remove(sid) != nil { fetchView(c, sid) }
    }

    private func applyView(_ v: RexSession, _ c: RexConnection) {
        guard !destroyed.contains(v.id) else { return }
        // Status events of a new session's blocks can arrive before its view: the agent shows up now, and
        // that is a transition (from nothing).
        let before = snapshotStates()
        let known = Set(sessions.flatMap { $0.allBlocks.map(\.block.id) })
        if let i = sessions.firstIndex(where: { $0.id == v.id }) {
            guard v.revision >= sessions[i].revision else { return }
            var v = v
            if v.label.isEmpty { v.label = sessions[i].label }
            sessions[i] = v
        } else {
            sessions.append(v)
            // A session an undo brought back is in its old place; `session_moved` may have been read before it.
            refreshOrder(c)
        }
        // Read process, cwd, title and status of blocks we haven't seen; drop the state of blocks that left.
        for (_, b) in v.allBlocks where b.isTerminal && !known.contains(b.id) {
            fetchCwd(c, session: v.id, block: b.id)
            readTitle(c, session: v.id, block: b.id)
            readStatus(c, session: v.id, block: b.id)
        }
        let gone = known.subtracting(Set(sessions.flatMap { $0.allBlocks.map(\.block.id) }))
        for b in gone { forget(b) }
        rebuild(transitionsFrom: before)
        resolveLineage() // a new window can be resolved once its view is read
    }

    /// Reads a block's status while holding its events, then replays them on top (see `StatusLedger`).
    private func readStatus(_ c: RexConnection, session: SessionID, block: BlockID) {
        ledger.beginRead(block)
        let e = epoch
        Task { [weak self] in
            let r = try? await c.programStatusWithSeq(session: session, block: block)
            guard let self, self.epoch == e else { return }
            let before = self.snapshotStates()
            guard self.ledger.endRead(block, result: r) else { return }
            self.noteSince(block)
            self.rebuild(transitionsFrom: before)
            if r?.records.isEmpty == false {
                self.refreshOutput(c, block: block)
                self.readTitle(c, session: session, block: block)
            }
        }
    }

    private func removeSession(_ sid: SessionID) {
        guard let i = sessions.firstIndex(where: { $0.id == sid }) else { return }
        let before = snapshotStates()
        for (_, b) in sessions[i].allBlocks { forget(b.id) }
        sessions.remove(at: i)
        rebuild(transitionsFrom: before)
    }

    private func forget(_ block: BlockID) {
        ledger.forget(block)
        lastLines[block] = nil; cwds[block] = nil; since[block] = nil
        cwdFetch[block] = nil
        processTrace[block] = nil; eventProcess[block] = nil; processRecheck[block] = nil
        processReading.remove(block); processReadAgain.remove(block)
        titles[block] = nil; titleRead.remove(block); titleSeq[block] = nil
        childPIDs[block] = nil
        terminals[block] = nil
    }

    private func refreshOrder(_ c: RexConnection) {
        let e = epoch
        Task { [weak self] in
            guard let order = try? await c.listSessions() else { return }
            guard let self, self.epoch == e else { return }
            self.reorder(order.map(\.0))
        }
    }

    private func reorder(_ order: [SessionID]) {
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        sessions.sort { (rank[$0.id] ?? .max) < (rank[$1.id] ?? .max) }
        rebuild(transitionsFrom: nil)
    }

    // MARK: Derived state

    private func noteSince(_ block: BlockID) {
        guard let recs = ledger.records[block], let rep = StatusRecord.representative(of: Array(recs.values)) else {
            since[block] = nil; return
        }
        if let s = since[block], s.state == rep.state { return }
        since[block] = (rep.state, rep.updatedAt)
    }

    private func snapshotStates() -> [BlockID: Agent] {
        Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// Recomputes `agents`; when `before` is given, publishes transitions against it.
    private func rebuild(transitionsFrom before: [BlockID: Agent]?) {
        var list: [Agent] = []
        for s in sessions {
            for (w, b) in s.allBlocks {
                guard let recs = ledger.records[b.id],
                      let rep = StatusRecord.representative(of: StatusRecord.running(Array(recs.values), alive: processAlive))
                else { continue }
                let loc = BlockLocation(sessionID: s.id, windowID: w.id, blockID: b.id)
                let a = Agent(location: loc, sessionLabel: s.label, windowLabel: w.label, blockLabel: b.label,
                              status: rep, since: since[b.id]?.date ?? rep.updatedAt, cwd: cwds[b.id],
                              lastLines: lastLines[b.id] ?? [], terminalTitle: titles[b.id]?.title,
                              titleOwner: titles[b.id]?.owner, spawnedBy: lineage?.parent(window: w.id, session: s.id))
                list.append(a)
            }
        }
        list.sort(by: Agent.overviewOrder)
        agents = list
        generation += 1
        guard let before, !transitionObservers.isEmpty else { return }
        let now = Date()
        var changes: [AgentTransition] = []
        let after = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for a in list where before[a.id]?.state != a.state {
            changes.append(AgentTransition(agent: a, from: before[a.id]?.state, to: a.state, at: now))
        }
        for (id, a) in before where after[id] == nil {
            changes.append(AgentTransition(agent: a, from: a.state, to: nil, at: now))
        }
        for t in changes { for f in transitionObservers.values { f(t) } }
    }

    /// A program whose process exited goes from `agents`, even when the server keeps its record. Not while
    /// disconnected: then the last known state stays (a stopped server takes its programs with it).
    private func dropExitedPrograms() {
        guard connection != nil, agents.contains(where: { $0.status.ownerPID.map { !processAlive($0) } ?? false }) else { return }
        rebuild(transitionsFrom: snapshotStates())
    }

    /// Re-applies the task resolver (call after task records change).
    // MARK: Output and cwd

    private func refreshOutputLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: outputRefreshInterval)
            dropExitedPrograms()
            guard let c = connection, !outputRefreshPaused else { continue }
            refreshAllOutput(c)
        }
    }

    private func refreshAllOutput(_ c: RexConnection) {
        for a in agents { refreshOutput(c, block: a.id, session: a.location.sessionID) }
    }

    private func refreshOutput(_ c: RexConnection, block: BlockID, session: SessionID? = nil) {
        guard let sid = session ?? sessions.first(where: { $0.window(containing: block) != nil })?.id,
              !outputInFlight.contains(block) else { return }
        outputInFlight.insert(block)
        let count = lastLineCount
        let e = epoch
        Task { [weak self] in
            let lines = try? await c.lastLines(session: sid, block: block, count: count)
            guard let self, self.epoch == e else { return }
            self.applyLines(block, lines)
        }
    }

    private func applyLines(_ block: BlockID, _ lines: [String]?) {
        outputInFlight.remove(block)
        guard let lines, ledger.records[block] != nil, lastLines[block] != lines else { return }
        lastLines[block] = lines
        if let i = agents.firstIndex(where: { $0.id == block }) { agents[i].lastLines = lines }
        generation += 1
    }

    /// Reads a block's processes: its cwd, its foreground process's name, and its own process for lineage.
    /// At most one read per block per `processReadInterval`: the first request reads at once, requests
    /// during the read or the wait after it make one more read once the wait is over (a shell reporting its
    /// directory at every prompt can't start a storm of calls).
    private func fetchCwd(_ c: RexConnection, session: SessionID, block: BlockID) {
        guard processReading.insert(block).inserted else { processReadAgain.insert(block); return }
        let e = epoch
        Task { [weak self] in
            while true {
                guard let self, self.epoch == e else { return }
                await self.readProcess(c, session: session, block: block, epoch: e)
                try? await Task.sleep(for: self.processReadInterval)
                guard self.epoch == e else { return }
                guard self.processReadAgain.remove(block) != nil, self.location(of: block) != nil else { break }
            }
            if let self, self.epoch == e { self.processReading.remove(block) }
        }
    }

    /// One read of a block's processes. Right after a terminal starts, `process` may not know the
    /// foreground process yet (and the login process's cwd can't be read), so it tries a few times.
    private func readProcess(_ c: RexConnection, session: SessionID, block: BlockID, epoch e: Int) async {
        cwdFetchCounter += 1
        let ticket = cwdFetchCounter
        cwdFetch[block] = ticket
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(250 * attempt)) }
            let info: TerminalProcesses
            do {
                processReadCount += 1
                info = try await c.process(session: session, block: block)
            } catch let err as RexAPIError where err.code == "not_found" || err.code == "session_not_found" {
                return
            } catch {
                continue
            }
            guard epoch == e else { return }
            applyChildPID(block, info.childPID)
            // A process event that arrived meanwhile is newer than this answer.
            guard cwdFetch[block] == ticket else {
                trace(block, "read #\(ticket) dropped: \(info.foregroundName ?? "-")")
                return
            }
            trace(block, "read #\(ticket) try \(attempt): \(info.foregroundName ?? "-")")
            let name = RexNaming.processName(info.foregroundName)
            applyProcessName(block, name)
            if let name, let evented = eventProcess[block], name != evented {
                recheckProcess(c, session: session, block: block, epoch: e)
            } else {
                processRecheck[block] = nil
            }
            if let cwd = info.cwd {
                cwdFetch[block] = nil
                applyCwd(block, cwd)
                return
            }
        }
        // Gave up for now; a later process change or state change tries again.
        if cwdFetch[block] == ticket { cwdFetch[block] = nil }
    }

    private func applyCwd(_ block: BlockID, _ cwd: String) {
        guard location(of: block) != nil else { return }
        let changed = updateTerminal(block) { $0.cwd = cwd }
        guard cwds[block] != cwd else {
            if changed { generation += 1 }
            return
        }
        cwds[block] = cwd
        if let i = agents.firstIndex(where: { $0.id == block }) {
            agents[i].cwd = cwd
        }
        generation += 1
    }

    /// Stores the name of a block's foreground process; nil (not known yet) keeps the last one.
    /// A read saw a different foreground process than Rex's events last named. Under load Rex reports a
    /// program that comes and goes quickly late or not at all, and then no event follows when it exits
    /// either: the terminal looked stuck on a program that was gone (seen in tests: events said zsh, a read
    /// in between saw a script, nothing after). So read again, waiting 1 s and then twice as long up to
    /// 5 s, until a read agrees with the events or an event comes.
    private func recheckProcess(_ c: RexConnection, session: SessionID, block: BlockID, epoch e: Int) {
        let wait = processRecheck[block].map { min($0 * 2, .seconds(5)) } ?? .seconds(1)
        processRecheck[block] = wait
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, self.epoch == e, self.processRecheck[block] == wait, self.location(of: block) != nil else { return }
            self.fetchCwd(c, session: session, block: block)
        }
    }

    private func trace(_ block: BlockID, _ line: String) {
        processTrace[block, default: []].append(line)
        if processTrace[block]!.count > 20 { processTrace[block]!.removeFirst() }
    }

    private func applyProcessName(_ block: BlockID, _ name: String?) {
        guard let name, location(of: block) != nil else { return }
        if updateTerminal(block, { $0.process = name }) { generation += 1 }
    }

    /// Changes a block's `terminals` entry; true only when it really changed (only then is it published).
    @discardableResult
    private func updateTerminal(_ block: BlockID, _ change: (inout TerminalInfo) -> Void) -> Bool {
        var info = terminals[block] ?? TerminalInfo()
        change(&info)
        guard terminals[block] != info else { return false }
        terminals[block] = info
        return true
    }

    // MARK: Titles

    /// Reads a terminal block's title once per connection; `title_changed` keeps it current afterwards.
    private func readTitle(_ c: RexConnection, session: SessionID, block: BlockID) {
        guard titleRead.insert(block).inserted else { return }
        let e = epoch
        Task { [weak self] in
            let r = try? await c.terminalTitle(session: session, block: block)
            guard let self, self.epoch == e, self.titleRead.contains(block) else { return }
            guard let r else { self.titleRead.remove(block); return } // a later status change tries again
            self.applyTitle(block, r.title, seq: r.seq)
        }
    }

    /// Stores a block's title from a read or a `title_changed` event, unless a newer one is already stored.
    private func applyTitle(_ block: BlockID, _ t: TerminalTitle, seq: Int) {
        if let s = titleSeq[block], seq < s { return }
        titleSeq[block] = seq
        titleRead.insert(block)
        let changed = updateTerminal(block) { $0.title = t.title; $0.titleOwner = t.owner }
        guard titles[block] != t else {
            if changed { generation += 1 }
            return
        }
        titles[block] = t
        if let i = agents.firstIndex(where: { $0.id == block }) {
            agents[i].terminalTitle = t.title
            agents[i].titleOwner = t.owner
        }
        generation += 1
    }

    // MARK: Lineage

    private func applyChildPID(_ block: BlockID, _ pid: Int32?) {
        guard location(of: block) != nil, childPIDs[block] != pid else { return }
        childPIDs[block] = pid
        if pid != nil { resolveLineage() }
    }

    /// A session or window appeared: work out which block's program created it (see `LineageTracker`).
    private func noteCreated(_ child: LineageTracker.Child) {
        guard lineage != nil else { return }
        spawns.created(child, at: Date())
        resolveLineage()
    }

    /// Records the links whose creator block is known by now.
    private func resolveLineage() {
        guard let lineage, !spawns.pending.isEmpty else { return }
        var blocks: [Int32: BlockLocation] = [:]
        var windows: Set<WindowID> = []
        for s in sessions {
            for w in s.windows {
                windows.insert(w.id)
                for b in w.blocks {
                    if let pid = childPIDs[b.id] { blocks[pid] = BlockLocation(sessionID: s.id, windowID: w.id, blockID: b.id) }
                }
            }
        }
        let links = spawns.resolve(blocks: blocks, windows: windows, at: Date())
        guard !links.isEmpty else { return }
        for l in links { lineage.record(child: l.child, parent: l.parent) }
        rebuild(transitionsFrom: nil)
    }

    // MARK: Queries

    public func session(_ id: SessionID) -> RexSession? { sessions.first { $0.id == id } }

    public func location(of block: BlockID) -> BlockLocation? {
        for s in sessions { if let w = s.window(containing: block) { return BlockLocation(sessionID: s.id, windowID: w.id, blockID: block) } }
        return nil
    }

}
