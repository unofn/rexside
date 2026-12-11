import Foundation
import RexsideCore

/// Typed wrappers around the documented control API (`/llms.txt` on the server, API revision 31).
extension RexConnection {
    static let terminal = "com.superlogical.terminal"

    /// `session.attach_all`: start receiving events for the whole server. Joins no session, so rexside
    /// shows up in `session.list_clients` of the user's sessions only while it holds a close there to undo
    /// (`RexCommands`).
    public func attachAll(scope: String = "all") async throws -> (sessions: [(SessionID, String)], seq: Int) {
        let r = try await callWithSeq("session.attach_all", ["event_scope": .string(scope)])
        let list = (r.payload["sessions"]?.array ?? []).compactMap { s -> (SessionID, String)? in
            guard let id = s["session_id"]?.string else { return nil }
            return (id, s["label"]?.string ?? "")
        }
        return (list, r.seq)
    }

    public func listSessions() async throws -> [(SessionID, String)] {
        let r = try await call("session.list")
        return Self.parseSessionList(r)
    }

    nonisolated static func parseSessionList(_ r: JSONValue) -> [(SessionID, String)] {
        (r["sessions"]?.array ?? []).compactMap { s in
            s["session_id"]?.string.map { ($0, s["label"]?.string ?? "") }
        }
    }

    /// `session.view`: a session's windows and blocks.
    public func view(session: SessionID) async throws -> RexSession {
        Self.parseView(try await call("session.view", ["session_id": .string(session)]), fallbackID: session)
    }

    nonisolated static func parseView(_ v: JSONValue, fallbackID: SessionID) -> RexSession {
        let windows: [RexWindow] = (v["windows"]?.array ?? []).compactMap { w in
            guard let wid = w["window_id"]?.string else { return nil }
            var blocks: [RexBlock] = []
            // Every layer, minimized ones included: their blocks still run and can hold agents.
            for layer in w["layers"]?.array ?? [] {
                for b in layer["blocks"]?.array ?? [] {
                    guard let bid = b["block_id"]?.string else { continue }
                    blocks.append(RexBlock(id: bid, label: b["label"]?.string, creator: b["creator_name"]?.string,
                                           flavor: b["flavor"]?.string))
                }
            }
            return RexWindow(id: wid, label: w["label"]?.string, focusedBlockID: w["focused_block_id"]?.string, blocks: blocks)
        }
        return RexSession(id: v["session_id"]?.string ?? fallbackID, label: v["label"]?.string ?? "",
                          revision: v["revision"]?.int ?? 0, activeWindowID: v["active_window_id"]?.string, windows: windows)
    }

    /// Calls a block method, such as `com.superlogical.terminal.format`.
    public func blockCall(_ method: String, session: SessionID, block: BlockID, args: JSONValue = [:],
                          timeout: Duration = .seconds(10)) async throws -> JSONValue {
        try await call(method, ["session_id": .string(session), "block_id": .string(block), "args": args], timeout: timeout)
    }

    /// `com.superlogical.terminal.program_status`.
    public func programStatus(session: SessionID, block: BlockID) async throws -> [StatusRecord] {
        try await programStatusWithSeq(session: session, block: block).records
    }

    /// `program_status` with the response's `seq`: the block's events up to `seq` are already in it.
    public func programStatusWithSeq(session: SessionID, block: BlockID) async throws -> (records: [StatusRecord], seq: Int) {
        let r = try await callWithSeq("\(Self.terminal).program_status",
                                      ["session_id": .string(session), "block_id": .string(block), "args": [:]])
        return ((r.payload["records"]?.array ?? []).compactMap(Self.parseRecord(id: nil)), r.seq)
    }

    nonisolated static func parseRecord(id: String?) -> (JSONValue) -> StatusRecord? {
        { r in
            guard let state = r["state"]?.string else { return nil }
            let updated = r["updated_at"]?.string.flatMap(RFC3339.parse) ?? Date()
            return StatusRecord(id: id ?? r["id"]?.string ?? "", state: AgentState(reported: state),
                                kind: r["kind"]?.string.flatMap(BlockedKind.init(rawValue:)),
                                progress: r["progress"]?.int, app: r["effective_app"]?.string ?? r["app"]?.string,
                                title: r["title"]?.string, msg: r["msg"]?.string, updatedAt: updated,
                                ownerPID: r["owner"]?["pid"]?.int.map(Int32.init))
        }
    }

    /// `com.superlogical.terminal.process`: where the terminal's program is and which processes it has.
    public func process(session: SessionID, block: BlockID) async throws -> TerminalProcesses {
        TerminalProcesses(try await blockCall("\(Self.terminal).process", session: session, block: block))
    }

    /// `com.superlogical.terminal.title` with the response's `seq` (to combine with `title_changed` events).
    public func terminalTitle(session: SessionID, block: BlockID) async throws -> (title: TerminalTitle, seq: Int) {
        let r = try await callWithSeq("\(Self.terminal).title",
                                      ["session_id": .string(session), "block_id": .string(block), "args": [:]])
        return (TerminalTitle(r.payload), r.seq)
    }

    /// `server.status`'s `pid`: the server's process ID.
    public func serverPID() async throws -> Int32? {
        try await call("server.status")["pid"]?.int.flatMap { Int32(exactly: $0) }
    }

    /// The last `count` non-empty lines of a terminal's screen and scrollback, as plain text.
    /// `format` with `max_bytes` returns the head of the output, so a longer output's tail is read with
    /// `blob_read` from `total - tailBytes`. The server keeps only its few newest results, so when ours is
    /// already gone, the whole read is done once more.
    public func lastLines(session: SessionID, block: BlockID, count: Int = 4, tailBytes: Int = 8192) async throws -> [String] {
        var retried = false
        while true {
            let first = try await blockCall("\(Self.terminal).format", session: session, block: block,
                                            args: ["format": "text", "trim": true, "unwrap": true,
                                                   "max_bytes": .number(Double(tailBytes))])
            let head = first["content"]?.string ?? ""
            // Without an id, `content` is the whole output.
            guard let id = first["id"]?.int, let total = first["total"]?.int else {
                return Self.tailLines(head, count: count, dropFirstPartial: false)
            }
            let start = max(0, total - tailBytes)
            do {
                let tail = try await readResult(id: id, from: start, total: total, session: session, block: block,
                                                partBytes: tailBytes)
                return Self.tailLines(tail, count: count, dropFirstPartial: start > 0)
            } catch let e as RexAPIError where e.code == "not_found" && !retried {
                retried = true
            }
        }
    }

    /// Reads a stored result (`blob_read`) from `offset` to its end.
    private func readResult(id: Int, from offset: Int, total: Int, session: SessionID, block: BlockID,
                            partBytes: Int) async throws -> String {
        var offset = offset
        var text = ""
        var first = true
        // `max_bytes` counts the JSON-encoded string; ask for some slack so the tail usually comes in one part.
        let ask = min(983_040, partBytes * 2 + 1024)
        for _ in 0..<64 {
            let part = try await blockCall("\(Self.terminal).blob_read", session: session, block: block,
                                           args: ["id": .number(Double(id)), "offset": .number(Double(offset)),
                                                  "max_bytes": .number(Double(ask))])
            let data = part["data"]?.string ?? ""
            text += data
            offset += Self.resultBytes(of: data, readFromAnyOffset: first)
            first = false
            if part["eof"]?.bool ?? true || data.isEmpty || offset >= total { break }
        }
        return text
    }

    /// How many bytes of the stored result `data` covers. A read that starts inside a UTF-8 character
    /// comes back with one U+FFFD per stray continuation byte at its start (at most 3). Each of those
    /// stands for one byte of the result, not the 3 bytes U+FFFD takes in UTF-8. Later parts always start
    /// on a character, because `data` never ends inside one.
    nonisolated static func resultBytes(of data: String, readFromAnyOffset: Bool) -> Int {
        let bytes = data.utf8.count
        guard readFromAnyOffset else { return bytes }
        let stray = data.unicodeScalars.prefix(3).prefix { $0 == "\u{FFFD}" }.count
        return bytes - 2 * stray
    }

    /// The last `count` non-empty lines of `text`, trimmed. With `dropFirstPartial` (the text starts
    /// somewhere inside the output), the first line is cut, so it is dropped, unless it is the only line.
    nonisolated static func tailLines(_ text: String, count: Int, dropFirstPartial: Bool) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
        if dropFirstPartial, lines.count > 1 {
            lines.removeFirst()
        } else if dropFirstPartial, let only = lines.first {
            // One very long line: keep its end, without the replacement characters of a cut character.
            lines = [String(only.drop { $0 == "\u{FFFD}" })]
        }
        return Array(lines.filter { !$0.isEmpty }.suffix(count))
    }
}

/// What `com.superlogical.terminal.process` says about a terminal.
public struct TerminalProcesses: Sendable, Equatable {
    /// The first working directory Rex could read, from the foreground process outwards: the foreground
    /// process, the processes between it and the terminal's own process, then that one. A process of
    /// another user (`login`, `sudo`) has none, so e.g. `sudo` under a shell gives the shell's directory.
    /// A program started without a shell under `login` (`shell: none`, login left on) stays `login` in
    /// the foreground, so it has no cwd at all.
    public var cwd: String?
    /// The foreground process, the processes between it and the terminal's own process, and that one.
    public var pids: [Int32]
    /// The foreground program's name (`script`, then `argv0`, then `name`), if known.
    public var foregroundName: String?
    /// The terminal's own process (`child`: what it started, often `login`), while it runs. Every program
    /// in the terminal descends from it.
    public var childPID: Int32?

    public init(cwd: String?, pids: [Int32], foregroundName: String? = nil, childPID: Int32? = nil) {
        self.cwd = cwd; self.pids = pids; self.foregroundName = foregroundName; self.childPID = childPID
    }

    public init(_ r: JSONValue) {
        var pids: [Int32] = []
        var cwd: String?
        let chain: [JSONValue?] = [r["foreground"]] + (r["ancestors"]?.array ?? []).map { Optional($0) } + [r["child"]]
        for p in chain {
            if let pid = p?["pid"]?.int, pid > 0, !pids.contains(Int32(pid)) { pids.append(Int32(pid)) }
            if cwd == nil, let c = p?["cwd"]?.string, !c.isEmpty { cwd = c }
        }
        self.cwd = cwd
        self.pids = pids
        let fg = r["foreground"]
        foregroundName = fg?["script"]?.string ?? fg?["argv0"]?.string ?? fg?["name"]?.string
        childPID = r["child"]?["pid"]?.int.flatMap { $0 > 0 ? Int32(exactly: $0) : nil }
    }
}

/// A terminal's title as a program last set it (OSC 0/2): the result of `com.superlogical.terminal.title`
/// and the payload of the `title_changed` block event have the same shape, `{title, owner: {pid, name}?}`.
public struct TerminalTitle: Sendable, Equatable {
    /// nil when no title is set.
    public var title: String?
    /// The name of the process that set it (claude, codex, zsh, …), if the server could tell.
    public var owner: String?

    public init(title: String?, owner: String?) { self.title = title; self.owner = owner }

    public init(_ r: JSONValue) {
        let t = r["title"]?.string ?? ""
        title = t.isEmpty ? nil : t
        owner = t.isEmpty ? nil : r["owner"]?["name"]?.string
    }
}
