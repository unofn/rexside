import Foundation

/// Picks what an agent last said from the tail of its terminal: skips TUI chrome (input boxes, rules,
/// key hints, context meters) and blank lines, and strips leading bullets. nil when nothing is left.
enum LastWords {
    static func pick(_ lines: [String]) -> String? {
        for raw in lines.reversed() {
            if let l = clean(raw) { return l }
        }
        return nil
    }

    static func clean(_ raw: String) -> String? {
        var l = raw.trimmingCharacters(in: .whitespaces)
        // Frame of an input box: "│ > text │".
        l = l.trimmingCharacters(in: CharacterSet(charactersIn: "│┃|").union(.whitespaces))
        guard !l.isEmpty else { return nil }
        if l.unicodeScalars.contains(where: isBoxDrawing) && boxShare(l) > 0.3 { return nil }
        let lower = l.lowercased()
        if hints.contains(where: lower.contains) { return nil }
        // The prompt line of an input box, typed or placeholder.
        if let f = l.unicodeScalars.first, ">›❯".unicodeScalars.contains(f) { return nil }
        // Leading bullets and status glyphs ("⏺ Done.", "• Updated", "✻ Thinking…").
        while let f = l.unicodeScalars.first, !CharacterSet.alphanumerics.contains(f),
              !"\"'([`~/.#@$".unicodeScalars.contains(f) {
            l.unicodeScalars.removeFirst()
            l = l.trimmingCharacters(in: .whitespaces)
        }
        guard l.unicodeScalars.filter({ CharacterSet.letters.contains($0) }).count >= 2 else { return nil }
        return l
    }

    /// Key hints and meters shown under the input box by Claude Code, Codex and similar TUIs.
    static let hints = [
        "for shortcuts", "to interrupt", "for agents", "shift+tab", "ctrl+", "esc to", "⏎ send", "⇧⏎",
        "context left", "auto-accept", "accept edits", "bypass permissions", "plan mode on", "to cycle",
        "auto mode on", "to manage",
    ]

    private static func isBoxDrawing(_ s: Unicode.Scalar) -> Bool { (0x2500...0x259F).contains(s.value) }

    private static func boxShare(_ l: String) -> Double {
        let all = l.unicodeScalars.filter { !CharacterSet.whitespaces.contains($0) }
        guard !all.isEmpty else { return 1 }
        return Double(all.filter(isBoxDrawing).count) / Double(all.count)
    }
}
