import Foundation

// The tab layer: rexside's sidebar replicates Rex.app's own sidebar (decisions 9), whose rows are Rex
// tabs (windows), not agents. It sits on top of the agent (block) layer, which notifications, lineage and
// the repo section keep using.

/// What rexside reads about one terminal block besides the session structure (`com.superlogical.terminal`
/// `process`, `pwd` and `title`), for naming tabs the way Rex.app does.
public struct TerminalInfo: Sendable, Equatable {
    /// The foreground process name ("zsh", "claude"); nil until read.
    public var process: String?
    /// The working directory (absolute path).
    public var cwd: String?
    /// The terminal title a program set (OSC 0/2), and the process that set it.
    public var title: String?
    public var titleOwner: String?

    public init(process: String? = nil, cwd: String? = nil, title: String? = nil, titleOwner: String? = nil) {
        self.process = process; self.cwd = cwd; self.title = title; self.titleOwner = titleOwner
    }
}

/// What a pane runs, for its glyph.
public enum TabProgram: Sendable, Equatable, Hashable {
    case claude, codex, shell
    case other(String)

    /// A terminal whose process hasn't been read yet: drawn like a shell, but closing it asks first, since
    /// something may be running in it.
    public static let unknown = TabProgram.other("")
}

/// One Rex tab as a sidebar row.
public struct TabItem: Identifiable, Sendable, Equatable {
    public var id: WindowID
    public var sessionID: SessionID
    public var sessionLabel: String
    /// Rex.app's name for the tab (`RexTabs.title`).
    public var title: String
    /// Shown dimmer after the title: a shell tab's directory ("~/Code/usefn/rexside").
    public var detail: String?
    /// Each pane's program, the focused pane first (Rex stacks the icons of a split tab).
    public var programs: [TabProgram]
    /// The tab's panes in layout order, and the focused one.
    public var blocks: [BlockID]
    public var focusedBlock: BlockID?
    /// The agents in this tab (panes that report a status), most urgent first.
    public var agents: [Agent]
    /// Muted in Rex.app (no activity alerts), when Rex reports it.
    public var muted: Bool

    public init(id: WindowID, sessionID: SessionID, sessionLabel: String, title: String, detail: String? = nil,
                programs: [TabProgram] = [], blocks: [BlockID] = [], focusedBlock: BlockID? = nil,
                agents: [Agent] = [], muted: Bool = false) {
        self.id = id; self.sessionID = sessionID; self.sessionLabel = sessionLabel; self.title = title
        self.detail = detail; self.programs = programs; self.blocks = blocks; self.focusedBlock = focusedBlock
        self.agents = agents; self.muted = muted
    }

    /// The tab's state in the list: its most urgent agent's; nil for a tab without agents.
    public var state: AgentState? { agents.first?.state }
    /// Where a click on the row goes: the focused pane, else the first.
    public var location: BlockLocation? {
        guard let b = focusedBlock ?? blocks.first else { return nil }
        return BlockLocation(sessionID: sessionID, windowID: id, blockID: b)
    }
}

/// Builds the tab rows from the session structure, the agents and the terminal info.
public enum RexTabs {
    /// All tabs, sessions in Rex's order (`sessions`), tabs in each session's order. `home` is the
    /// directory shown as "~" in a shell tab's `detail`.
    public static func build(sessions: [RexSession], agents: [Agent], terminals: [BlockID: TerminalInfo],
                             home: String = NSHomeDirectory()) -> [TabItem] {
        let byBlock = Dictionary(agents.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return sessions.flatMap { s in
            s.windows.map { tab($0, in: s, agents: byBlock, terminals: terminals, home: home) }
        }
    }

    static func tab(_ w: RexWindow, in s: RexSession, agents: [BlockID: Agent], terminals: [BlockID: TerminalInfo],
                    home: String) -> TabItem {
        let blocks = w.blocks.map(\.id)
        // The pane the name and the first icon come from: the focused one, else the first.
        let lead = w.focusedBlockID.flatMap { blocks.contains($0) ? $0 : nil } ?? blocks.first
        let tabAgents = blocks.compactMap { agents[$0] }.sorted(by: Agent.overviewOrder)
        let name = lead.map { name(windowLabel: w.label, windowID: w.id, agent: agents[$0], terminal: terminals[$0], home: home) }
            ?? name(windowLabel: w.label, windowID: w.id, agent: nil, terminal: nil, home: home)
        let ordered = lead.map { l in w.blocks.filter { $0.id == l } + w.blocks.filter { $0.id != l } } ?? w.blocks
        let programs = ordered.map { program(of: $0, agent: agents[$0.id], terminal: terminals[$0.id]) }
        return TabItem(id: w.id, sessionID: s.id, sessionLabel: s.label, title: name.title, detail: name.detail,
                       programs: programs, blocks: blocks, focusedBlock: w.focusedBlockID, agents: tabAgents)
    }

    /// The tab's name as Rex.app shows it (decisions 9, checked on the real Rex.app): a window label the user
    /// or a script chose; else the title the focused pane's program set, unless a shell set it or a shell
    /// is back in front (the program exited; its title stays set, so this part isn't checked on Rex); else what
    /// the pane's agent says about itself; else the foreground process with its directory as `detail`
    /// ("zsh" + "~/Code/usefn/rexside"); else "Terminal".
    public static func name(windowLabel: String?, windowID: WindowID, agent: Agent?, terminal: TerminalInfo?,
                            home: String = NSHomeDirectory()) -> (title: String, detail: String?) {
        if let l = windowLabel?.trimmingCharacters(in: .whitespaces), !l.isEmpty,
           !RexNaming.isDefaultWindowLabel(l, windowID: windowID) {
            return (l, nil)
        }
        // A title outlives the program that set it; with a shell back in front, that program is gone.
        if let t = terminal, !RexNaming.isShell(t.titleOwner), !RexNaming.isPromptShell(t.process),
           let title = RexNaming.cleanTitle(t.title) {
            return (title, nil)
        }
        if let agent { return (agent.displayTitle, nil) }
        if let p = terminal?.process, !p.isEmpty {
            return (p, terminal?.cwd.map { RexNaming.abbreviatingHome($0, home: home) })
        }
        return ("Terminal", nil)
    }

    /// What a pane runs, for its icon: Claude Code or Codex when its agent or its foreground process says
    /// so (like the agent rows' `AgentKind`), a shell, or another program by name. A terminal whose process
    /// isn't known yet is `.unknown`.
    public static func program(of block: RexBlock, agent: Agent?, terminal: TerminalInfo?) -> TabProgram {
        let hints = [agent?.status.app, agent?.titleOwner, terminal?.process].compactMap { $0?.lowercased() }
        if hints.contains(where: { $0.contains("claude") }) { return .claude }
        if hints.contains(where: { $0.contains("codex") }) { return .codex }
        if let p = terminal?.process, !p.isEmpty { return RexNaming.isShell(p) ? .shell : .other(p) }
        if let app = agent?.status.app, !app.isEmpty { return .other(app) }
        guard block.creator == nil || block.isTerminal else { return .other(block.label ?? block.flavor ?? block.creator ?? "") }
        return .unknown
    }
}

extension RexNaming {
    /// A shell at its prompt: a shell process in the foreground. Not `login`, which stays in the foreground
    /// of a program started without a shell (`shell: none` with login on), so the program runs under it.
    public static func isPromptShell(_ process: String?) -> Bool {
        isShell(process) && process?.trimmingCharacters(in: CharacterSet(charactersIn: "-")) != "login"
    }

    /// A process name as Rex shows it, from what `com.superlogical.terminal.process` reports (a script's
    /// path, `argv0` or the name): the last path component, without the "-" a login shell's `argv0` starts
    /// with ("-zsh" → "zsh", "/bin/zsh" → "zsh", "/x/fake-agent.py" → "fake-agent.py"). nil when empty.
    public static func processName(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        let last = raw.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? raw
        let name = String(last.drop { $0 == "-" })
        return name.isEmpty ? nil : name
    }

    /// `path` with the home directory written as "~" ("/Users/me/Code" → "~/Code", "/Users/me" → "~"),
    /// only on a path-component boundary ("/Users/meg" stays).
    public static func abbreviatingHome(_ path: String, home: String) -> String {
        var h = home
        while h.count > 1, h.hasSuffix("/") { h.removeLast() }
        guard !h.isEmpty, h != "/" else { return path }
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }
}
