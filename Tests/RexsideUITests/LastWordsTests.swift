import Testing
@testable import RexsideUI

@Suite struct LastWordsTests {
    @Test func skipsClaudeCodeChrome() {
        let tail = ["⏺ Fixed the login redirect and added a test.", "", "╭────────────────────────╮",
                    "│ >                      │", "╰────────────────────────╯", "  ? for shortcuts"]
        #expect(LastWords.pick(tail) == "Fixed the login redirect and added a test.")
    }

    @Test func skipsCodexChrome() {
        let tail = ["• Updated 3 files; tests pass.", "", "› Ask Codex to do anything",
                    "  ⏎ send   ⇧⏎ newline   ⌃T transcript", "  100% context left · ? for shortcuts"]
        #expect(LastWords.pick(tail) == "Updated 3 files; tests pass.")
    }

    @Test func keepsPlainLinesAndPaths() {
        #expect(LastWords.pick(["done", "~/Code/app is clean"]) == "~/Code/app is clean")
        #expect(LastWords.pick(["← for agents · ? for shortcuts", "────", ""]) == nil)
        #expect(LastWords.pick(["⏺ Committed.", "auto mode on · 1 shell · ↓ to manage"]) == "Committed.")
        #expect(LastWords.pick(["\"quoted\" answer"]) == "\"quoted\" answer")
    }
}
