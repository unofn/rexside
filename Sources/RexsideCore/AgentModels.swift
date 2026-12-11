import Foundation

/// A program's state as reported with OSC 7501.
public enum AgentState: String, Sendable, Codable, CaseIterable, Hashable {
    case idle, working, done, blocked, error

    /// Unknown values count as idle, as the protocol says.
    public init(reported: String?) { self = reported.flatMap(AgentState.init(rawValue:)) ?? .idle }

    /// Sort rank in the overview: blocked first, then done, error, working, idle.
    public var rank: Int {
        switch self {
        case .blocked: 0
        case .done: 1
        case .error: 2
        case .working: 3
        case .idle: 4
        }
    }

    /// True for states that are waiting on the user (they sort first and count wait time).
    public var needsUser: Bool { self == .blocked || self == .done || self == .error }

    public var label: String {
        switch self {
        case .idle: L("Idle", zh: "空闲")
        case .working: L("Working", zh: "工作中")
        case .done: L("Done", zh: "完成")
        case .blocked: L("Blocked", zh: "等你")
        case .error: L("Failed", zh: "出错")
        }
    }
}

/// What a blocked program is waiting for.
public enum BlockedKind: String, Sendable, Codable, Hashable {
    case permission, question, auth

    public var label: String {
        switch self {
        case .permission: L("Waiting for permission", zh: "要授权")
        case .question: L("Waiting for an answer", zh: "要回答")
        case .auth: L("Waiting for a password", zh: "要输密码")
        }
    }
}

/// One program status record of a terminal block (`com.superlogical.terminal.program_status`).
public struct StatusRecord: Sendable, Equatable, Hashable, Codable {
    /// Record id; empty string for the root record.
    public var id: String
    public var state: AgentState
    public var kind: BlockedKind?
    public var progress: Int?
    public var app: String?
    public var title: String?
    /// Already decoded from base64 by the server.
    public var msg: String?
    public var updatedAt: Date
    /// The process that reported it (`owner.pid`).
    public var ownerPID: Int32?

    public init(id: String = "", state: AgentState, kind: BlockedKind? = nil, progress: Int? = nil, app: String? = nil,
                title: String? = nil, msg: String? = nil, updatedAt: Date, ownerPID: Int32? = nil) {
        self.id = id; self.state = state; self.kind = kind; self.progress = progress
        self.app = app; self.title = title; self.msg = msg; self.updatedAt = updatedAt; self.ownerPID = ownerPID
    }

    /// Records whose reporting process still runs. A program that exited can leave its record behind on the
    /// server (seen on the real Rex: an `antigravity` record, idle, whose process was gone), and Rex.app then
    /// shows the tab as its shell. Records without an owner count as running.
    public static func running(_ records: [StatusRecord], alive: (Int32) -> Bool) -> [StatusRecord] {
        records.filter { $0.ownerPID.map(alive) ?? true }
    }
}

/// Opaque Rex identifiers. They never change and are never reused.
public typealias SessionID = String
public typealias WindowID = String
public typealias BlockID = String
public typealias ClientID = String

/// Where an agent lives in Rex.
public struct BlockLocation: Sendable, Hashable, Codable {
    public var sessionID: SessionID
    public var windowID: WindowID?
    public var blockID: BlockID
    public init(sessionID: SessionID, windowID: WindowID?, blockID: BlockID) {
        self.sessionID = sessionID; self.windowID = windowID; self.blockID = blockID
    }
}

/// One row of the agent overview: a terminal block with at least one status record.
public struct Agent: Sendable, Identifiable, Equatable {
    public var id: BlockID { location.blockID }
    public var location: BlockLocation
    public var sessionLabel: String
    public var windowLabel: String?
    public var blockLabel: String?
    /// The record that represents the block (highest priority, then most recent).
    public var status: StatusRecord
    /// When the block entered its current state (for "waited for").
    public var since: Date
    /// Working directory of the block's program, if known.
    public var cwd: String?
    /// Last few non-empty lines of the screen, plain text.
    public var lastLines: [String]
    /// The terminal's title as a program last set it (OSC 0/2, `terminal.title` / `title_changed`), raw.
    public var terminalTitle: String?
    /// The name of the process that set `terminalTitle` (e.g. claude, codex, zsh).
    public var titleOwner: String?
    /// The block whose program created this agent's window or session (`rex new` / `rex window new` run
    /// from that block), if rexside saw it happen. See `LineageStore`.
    public var spawnedBy: BlockLocation?

    public init(location: BlockLocation, sessionLabel: String, windowLabel: String? = nil, blockLabel: String? = nil,
                status: StatusRecord, since: Date, cwd: String? = nil, lastLines: [String] = [],
                terminalTitle: String? = nil, titleOwner: String? = nil, spawnedBy: BlockLocation? = nil) {
        self.location = location; self.sessionLabel = sessionLabel; self.windowLabel = windowLabel
        self.blockLabel = blockLabel; self.status = status; self.since = since; self.cwd = cwd
        self.lastLines = lastLines
        self.terminalTitle = terminalTitle; self.titleOwner = titleOwner; self.spawnedBy = spawnedBy
    }

    public var state: AgentState { status.state }

    /// A short name: the reported app, else the block or window label.
    public var displayName: String {
        status.title ?? status.app ?? blockLabel ?? windowLabel ?? "agent"
    }

    /// The name Rex.app shows for this tab (checked against Rex.app 1.0.1): a window label the user or a
    /// script chose wins; with the default label ("Window 89abcdef"), the title the program set; then what
    /// the agent reports about itself.
    public var displayTitle: String {
        if let w = windowLabel, !w.isEmpty, !RexNaming.isDefaultWindowLabel(w, windowID: location.windowID) { return w }
        if !RexNaming.isShell(titleOwner), let t = RexNaming.cleanTitle(terminalTitle) { return t }
        return status.title ?? status.app ?? "agent"
    }
}

/// How Rex names things, for showing the same names as Rex.app.
public enum RexNaming {
    /// Rex gives an unlabeled window the label "Window " + the last 8 characters of its ID.
    public static func isDefaultWindowLabel(_ label: String, windowID: WindowID?) -> Bool {
        guard let windowID, windowID.count >= 8 else { return label.hasPrefix("Window ") }
        return label == "Window " + windowID.suffix(8)
    }

    /// Shells set titles like "user@host:~/dir"; Rex.app doesn't show those as the tab name.
    public static func isShell(_ process: String?) -> Bool {
        guard let p = process?.trimmingCharacters(in: CharacterSet(charactersIn: "-")) else { return false }
        return ["zsh", "bash", "fish", "sh", "dash", "tcsh", "csh", "ksh", "nu", "login"].contains(p)
    }

    /// Drops the spinner or status glyph programs put in front of their title ("✳ Fix login", "⠂ Fix
    /// login") and surrounding space. nil when nothing is left.
    public static func cleanTitle(_ title: String?) -> String? {
        guard var t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        let keep = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "~/.([\"'#@_"))
        while let first = t.unicodeScalars.first, !keep.contains(first) {
            t = String(t.unicodeScalars.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        return t.isEmpty ? nil : t
    }
}

extension Agent {
    /// Overview order: by state rank, then the one waiting longest first, then by name for stability.
    public static func overviewOrder(_ a: Agent, _ b: Agent) -> Bool {
        if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
        if a.since != b.since { return a.since < b.since }
        if a.sessionLabel != b.sessionLabel { return a.sessionLabel < b.sessionLabel }
        return a.id < b.id
    }
}

extension StatusRecord {
    /// Picks the record that represents a block: highest-priority state, then most recently updated.
    public static func representative(of records: [StatusRecord]) -> StatusRecord? {
        records.min { a, b in
            if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
            return a.updatedAt > b.updatedAt
        }
    }
}

/// Formats a wait duration compactly: 8s, 5m, 2h 3m, 3d.
public func formatWait(_ interval: TimeInterval) -> String {
    let s = max(0, Int(interval))
    if s < 60 { return "\(s)s" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { let m = (s % 3600) / 60; return m == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(m)m" }
    return "\(s / 86400)d"
}

/// A change of an agent's state, published by the Rex layer. Consumer: turn tracking for "last round"
/// diffs (Git layer).
public struct AgentTransition: Sendable, Equatable {
    public var agent: Agent
    /// nil when the block had no status before.
    public var from: AgentState?
    /// nil when the block's records were all removed.
    public var to: AgentState?
    public var at: Date
    public init(agent: Agent, from: AgentState?, to: AgentState?, at: Date) {
        self.agent = agent; self.from = from; self.to = to; self.at = at
    }

    /// A round starts when the agent enters `working` from anything else.
    public var startsRound: Bool { to == .working && from != .working }
    /// A round ends when the agent leaves `working`.
    public var endsRound: Bool { from == .working && to != .working }
}
