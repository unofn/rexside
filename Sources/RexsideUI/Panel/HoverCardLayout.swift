import Foundation
import RexsideCore

/// Where the detail card goes: beside the panel on the side facing Rex's window (the panel on Rex's left
/// puts the card to its right, over Rex, like Rex's own activity popover), on the other side when there is
/// no room on screen; its top level with the row's top; always inside the screen's visible area.
enum HoverCardGeometry {
    /// Space between the panel's edge and the card.
    static let gap: CGFloat = 6

    /// - Parameters:
    ///   - size: the card's size.
    ///   - row: the row's frame in the panel window (points, top-left origin).
    ///   - panel: the panel window's frame (Cocoa).
    ///   - side: which side of Rex's window the panel is on.
    ///   - visible: the visible frame of the panel's screen (Cocoa).
    /// - Returns: the card's frame (Cocoa), in whole points.
    static func frame(size: CGSize, row: CGRect, panel: CGRect, side: PanelSide, visible: CGRect) -> CGRect {
        let right = panel.maxX + gap
        let left = panel.minX - gap - size.width
        let fitsRight = right + size.width <= visible.maxX + 0.5
        let fitsLeft = left >= visible.minX - 0.5
        var x: CGFloat
        switch side {
        case .left: x = fitsRight || !fitsLeft ? right : left
        case .right: x = fitsLeft || !fitsRight ? left : right
        }
        // Room on neither side: as close as the screen allows (it may then cover the panel).
        x = max(visible.minX, min(x, visible.maxX - size.width))

        let rowTop = panel.maxY - row.minY
        var y = rowTop - size.height
        y = max(y, visible.minY)
        // The top (the tab's title) stays on screen even when the card is taller than the screen.
        y = min(y, visible.maxY - size.height)
        return CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }
}

/// What the card shows for one tab, built from the tab row and what rexside knows about its terminals.
struct HoverCardContent: Equatable {
    struct Program: Equatable {
        var icon: AgentKind
        var title: String
        /// Nil for a plain shell.
        var state: AgentState?
        /// Why it waits, or the message it reported.
        var message: String?
        /// The last lines on its screen, when it reported no message (at most `maxLines`).
        var lines: [String]
        /// Its working directory, `~/…`.
        var path: String?
    }

    var title: String
    var session: String
    var programs: [Program]

    static let maxLines = 4
    static let maxPrograms = 4

    init(title: String, session: String, programs: [Program]) {
        self.title = title; self.session = session; self.programs = programs
    }

    /// Each agent in the tab (most urgent first); a tab without agents shows its focused pane's process and
    /// directory.
    init(tab: TabItem, terminals: [BlockID: TerminalInfo], home: String) {
        title = tab.title
        session = tab.sessionLabel
        if !tab.agents.isEmpty {
            programs = tab.agents.prefix(Self.maxPrograms).map { a in
                let message = Self.message(a)
                let cwd = a.cwd ?? terminals[a.id]?.cwd
                return Program(icon: AgentKind(a), title: a.displayTitle, state: a.state, message: message,
                               lines: message == nil ? Self.lastLines(a.lastLines) : [],
                               path: cwd.map { abbreviateHome($0, home: home) })
            }
        } else if let b = tab.focusedBlock ?? tab.blocks.first {
            let info = terminals[b]
            let program = tab.programs.first
            let name = info?.process ?? program.map(Self.name) ?? "shell"
            let path = info?.cwd.map { abbreviateHome($0, home: home) } ?? tab.detail
            programs = [Program(icon: program.map(Self.icon) ?? .other, title: name, state: nil, message: nil,
                                lines: [], path: path)]
        } else {
            programs = []
        }
    }

    /// Rex's words for the states (its Activity groups and popover badges).
    static func badge(_ state: AgentState) -> String {
        switch state {
        case .blocked: "Blocked"
        case .error: "Failed"
        case .working: "Working"
        case .done: "Done"
        case .idle: "Idle"
        }
    }

    private static func message(_ a: Agent) -> String? {
        let msg = a.status.msg.flatMap { $0.isEmpty ? nil : $0 }
        guard a.state == .blocked else { return msg }
        let reason = [a.status.kind?.label, msg].compactMap { $0 }
        return reason.isEmpty ? L("Waiting for you", zh: "等你处理") : reason.joined(separator: L(": ", zh: "："))
    }

    private static func lastLines(_ lines: [String]) -> [String] {
        Array(lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(maxLines))
    }

    private static func icon(_ p: TabProgram) -> AgentKind {
        switch p {
        case .claude: .claude
        case .codex: .codex
        case .shell, .other: .other
        }
    }

    private static func name(_ p: TabProgram) -> String {
        switch p {
        case .claude: "claude"
        case .codex: "codex"
        case .shell: "shell"
        case .other(let n): n
        }
    }
}
