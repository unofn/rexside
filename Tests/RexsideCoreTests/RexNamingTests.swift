import Foundation
import Testing
@testable import RexsideCore

@Suite struct RexNamingTests {
    let wid = "window:01a25980-c299-7683-970f-82b2d392e3db"

    @Test func defaultWindowLabels() {
        #expect(RexNaming.isDefaultWindowLabel("Window d392e3db", windowID: wid))
        #expect(!RexNaming.isDefaultWindowLabel("lead", windowID: wid))
        #expect(!RexNaming.isDefaultWindowLabel("Window 00000000", windowID: wid))
    }

    @Test func titlesLoseTheirSpinnerGlyph() {
        #expect(RexNaming.cleanTitle("✳ Acme-app PR 5001 评论模式") == "Acme-app PR 5001 评论模式")
        #expect(RexNaming.cleanTitle("⠂ fix login") == "fix login")
        #expect(RexNaming.cleanTitle("解释图片内容及用途 | proxy-deploy") == "解释图片内容及用途 | proxy-deploy")
        #expect(RexNaming.cleanTitle("~/Code/app") == "~/Code/app")
        #expect(RexNaming.cleanTitle("  ✳  ") == nil)
        #expect(RexNaming.cleanTitle(nil) == nil)
    }

    @Test func shells() {
        #expect(RexNaming.isShell("zsh"))
        #expect(RexNaming.isShell("-zsh"))
        #expect(!RexNaming.isShell("claude"))
        #expect(!RexNaming.isShell(nil))
    }

    /// The four tabs of the real Rex.app check (2026-12-08) and what Rex.app showed for them.
    @Test func displayTitleMatchesRexApp() {
        func agent(label: String, title: String?, owner: String?, app: String = "claude-code") -> Agent {
            Agent(location: BlockLocation(sessionID: "s", windowID: wid, blockID: "b"), sessionLabel: "s", windowLabel: label,
                  status: StatusRecord(state: .working, app: app, updatedAt: Date()), since: Date(),
                  terminalTitle: title, titleOwner: owner)
        }
        #expect(agent(label: "lead", title: "rexside-lead", owner: "claude").displayTitle == "lead")
        #expect(agent(label: "Window d392e3db", title: "Acme-app PR 5001 评论模式", owner: "claude").displayTitle
                == "Acme-app PR 5001 评论模式")
        #expect(agent(label: "Window d392e3db", title: "✳ 解释图片内容及用途 | proxy-deploy", owner: "codex", app: "codex").displayTitle
                == "解释图片内容及用途 | proxy-deploy")
        // A title a shell set is not the agent's name; fall back to what the agent reports.
        #expect(agent(label: "Window d392e3db", title: "me@host:~/x", owner: "zsh").displayTitle == "claude-code")
        #expect(agent(label: "Window d392e3db", title: nil, owner: nil).displayTitle == "claude-code")
    }

    @MainActor @Test func lineageStoreRecordsPrunesAndPersists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let parent = BlockLocation(sessionID: "s1", windowID: "w1", blockID: "b1")
        let store = LineageStore(dataDirectory: dir)
        store.record(child: "s2", parent: parent)
        store.record(child: "w9", parent: parent)
        #expect(store.parent(window: "w-other", session: "s2") == parent)
        #expect(store.parent(window: "w9", session: "s-other") == parent)
        #expect(LineageStore(dataDirectory: dir).links.count == 2)
        store.prune(keeping: ["s2"])
        #expect(LineageStore(dataDirectory: dir).links.keys.sorted() == ["s2"])
    }
}
