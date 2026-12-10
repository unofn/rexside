import CoreGraphics
import Foundation
import Testing
import RexsideCore
@testable import RexsideUI

@Suite struct HoverCardGeometryTests {
    let size = CGSize(width: 280, height: 120)
    /// A row 100 pt below the panel's top, 44 tall.
    let row = CGRect(x: 8, y: 100, width: 284, height: 44)
    let v = screen.visibleFrame // x 0...1440, y 70...875

    @Test func leftPanelPutsTheCardToItsRightLevelWithTheRow() {
        let panel = CGRect(x: 94, y: 206, width: 300, height: 588) // outside Rex's left edge (Rex at x 400)
        let f = HoverCardGeometry.frame(size: size, row: row, panel: panel, side: .left, visible: v)
        #expect(f.minX == panel.maxX + 6)
        // The card's top is the row's top: 100 below the panel's top.
        #expect(f.maxY == panel.maxY - 100)
        #expect(f.size == size)
    }

    @Test func rightPanelPutsTheCardToItsLeft() {
        let panel = CGRect(x: 1006, y: 206, width: 300, height: 588)
        let f = HoverCardGeometry.frame(size: size, row: row, panel: panel, side: .right, visible: v)
        #expect(f.maxX == panel.minX - 6)
        #expect(f.maxY == panel.maxY - 100)
    }

    @Test func flipsWhenThereIsNoRoomTowardsRex() {
        // Left panel at the screen's right edge (e.g. floating there): no room on the right.
        let atRight = CGRect(x: 1120, y: 206, width: 300, height: 588)
        let f = HoverCardGeometry.frame(size: size, row: row, panel: atRight, side: .left, visible: v)
        #expect(f.maxX == atRight.minX - 6)
        // Right panel at the screen's left edge: no room on the left.
        let atLeft = CGRect(x: 20, y: 206, width: 300, height: 588)
        let g = HoverCardGeometry.frame(size: size, row: row, panel: atLeft, side: .right, visible: v)
        #expect(g.minX == atLeft.maxX + 6)
    }

    @Test func noRoomEitherSideStaysOnScreen() {
        let narrow = CGRect(x: 0, y: 0, width: 500, height: 800)
        let panel = CGRect(x: 100, y: 100, width: 300, height: 600)
        let f = HoverCardGeometry.frame(size: size, row: row, panel: panel, side: .left, visible: narrow)
        #expect(f.minX >= narrow.minX && f.maxX <= narrow.maxX)
    }

    @Test func clampsToTheBottomAndTopOfTheVisibleArea() {
        let panel = CGRect(x: 94, y: 70, width: 300, height: 805)
        // A row near the panel's bottom: the card would hang below the Dock, so it moves up.
        let low = CGRect(x: 8, y: 760, width: 284, height: 40)
        let f = HoverCardGeometry.frame(size: size, row: low, panel: panel, side: .left, visible: v)
        #expect(f.minY == v.minY)
        // A row scrolled above the panel's top: the card stays under the menu bar.
        let high = CGRect(x: 8, y: -30, width: 284, height: 40)
        let g = HoverCardGeometry.frame(size: size, row: high, panel: panel, side: .left, visible: v)
        #expect(g.maxY == v.maxY)
        // Taller than the screen: the top (the title) stays visible.
        let tall = CGSize(width: 280, height: 900)
        #expect(HoverCardGeometry.frame(size: tall, row: row, panel: panel, side: .left, visible: v).maxY == v.maxY)
    }

    @Test func worksOnAScreenWithAnOffsetOrigin() {
        let v2 = screen2.visibleFrame // x 1440...2880
        let panel = CGRect(x: 2560, y: 100, width: 300, height: 700)
        let f = HoverCardGeometry.frame(size: size, row: row, panel: panel, side: .left, visible: v2)
        // No room to the right on screen 2: to the panel's left, still on screen 2.
        #expect(f.maxX == panel.minX - 6)
        #expect(f.minX >= v2.minX)
        #expect(f.maxY == panel.maxY - 100)
    }

    @Test func framesAreWholePoints() {
        let panel = CGRect(x: 94.4, y: 206.6, width: 300, height: 588)
        let f = HoverCardGeometry.frame(size: size, row: CGRect(x: 8, y: 100.3, width: 284, height: 44), panel: panel,
                                        side: .left, visible: v)
        #expect(f.minX == f.minX.rounded() && f.minY == f.minY.rounded())
    }
}

@Suite struct HoverCardContentTests {
    let home = "/Users/me"

    func agent(_ block: String, _ state: AgentState, title: String, app: String = "claude", kind: BlockedKind? = nil,
               msg: String? = nil, cwd: String? = nil, lines: [String] = []) -> Agent {
        Agent(location: BlockLocation(sessionID: "s1", windowID: "w1", blockID: block), sessionLabel: "rexside-verify",
              windowLabel: "Window 0000000w1", status: StatusRecord(state: state, kind: kind, app: app, title: title, msg: msg,
                                                                updatedAt: Date(timeIntervalSince1970: 0)),
              since: Date(timeIntervalSince1970: 0), cwd: cwd, lastLines: lines)
    }

    func tab(_ agents: [Agent], blocks: [BlockID] = ["b1"], programs: [TabProgram] = [], detail: String? = nil) -> TabItem {
        TabItem(id: "w1", sessionID: "s1", sessionLabel: "rexside-verify", title: "跑集成测试", detail: detail,
                programs: programs, blocks: blocks, focusedBlock: blocks.first, agents: agents)
    }

    @Test func failedAgentLikeRexsPopover() {
        let a = agent("b1", .error, title: "跑集成测试", app: "codex", msg: "测试失败了", cwd: "/Users/me/Code/usefn/rexside")
        let c = HoverCardContent(tab: tab([a]), terminals: [:], home: home)
        #expect(c.title == "跑集成测试")
        #expect(c.session == "rexside-verify")
        #expect(c.programs == [.init(icon: .codex, title: "跑集成测试", state: .error, message: "测试失败了", lines: [],
                                     path: "~/Code/usefn/rexside")])
        #expect(HoverCardContent.badge(.error) == "Failed")
    }

    @Test func blockedShowsWhy() {
        let a = agent("b1", .blocked, title: "迁移数据库", kind: .permission, msg: "要运行数据库迁移吗？")
        #expect(HoverCardContent(tab: tab([a]), terminals: [:], home: home).programs.first?.message
            == "Waiting for permission: 要运行数据库迁移吗？")
        let bare = agent("b1", .blocked, title: "迁移数据库")
        #expect(HoverCardContent(tab: tab([bare]), terminals: [:], home: home).programs.first?.message == "Waiting for you")
        Localization.$override.withValue(.zhHans) {
            #expect(HoverCardContent(tab: tab([a]), terminals: [:], home: home).programs.first?.message == "要授权：要运行数据库迁移吗？")
            #expect(HoverCardContent(tab: tab([bare]), terminals: [:], home: home).programs.first?.message == "等你处理")
        }
    }

    @Test func withoutAMessageTheLastFourLines() {
        let a = agent("b1", .done, title: "修复登录跳转", lines: ["one", "  ", "two", "three", "four", "five  "])
        let p = HoverCardContent(tab: tab([a]), terminals: [:], home: home).programs.first
        #expect(p?.message == nil)
        #expect(p?.lines == ["two", "three", "four", "five"])
        // A message wins over the screen.
        let m = agent("b1", .done, title: "修复登录跳转", msg: "好了", lines: ["one"])
        #expect(HoverCardContent(tab: tab([m]), terminals: [:], home: home).programs.first?.lines == [])
    }

    @Test func cwdFromTheTerminalWhenTheAgentHasNone() {
        let a = agent("b1", .working, title: "重构存储层")
        let c = HoverCardContent(tab: tab([a]), terminals: ["b1": TerminalInfo(process: "claude", cwd: "/tmp/x")], home: home)
        #expect(c.programs.first?.path == "/tmp/x")
    }

    @Test func everyAgentOfASplitTabUpToFour() {
        let agents = (1...6).map { agent("b\($0)", .working, title: "a\($0)") }
        let c = HoverCardContent(tab: tab(agents, blocks: agents.map(\.id)), terminals: [:], home: home)
        #expect(c.programs.map(\.title) == ["a1", "a2", "a3", "a4"])
    }

    @Test func plainShellShowsProcessAndDirectory() {
        let t = tab([], programs: [.shell])
        let c = HoverCardContent(tab: t, terminals: ["b1": TerminalInfo(process: "zsh", cwd: "/Users/me/Code/demo")], home: home)
        #expect(c.programs == [.init(icon: .other, title: "zsh", state: nil, message: nil, lines: [], path: "~/Code/demo")])
    }

    @Test func plainShellBeforeTerminalsAreKnown() {
        // rex-tabs not merged yet, or not read yet: the row's own detail, a generic name.
        let c = HoverCardContent(tab: tab([], detail: "~/Code/demo"), terminals: [:], home: home)
        #expect(c.programs == [.init(icon: .other, title: "shell", state: nil, message: nil, lines: [], path: "~/Code/demo")])
        let none = HoverCardContent(tab: tab([], blocks: []), terminals: [:], home: home)
        #expect(none.programs.isEmpty)
    }

    @Test func badgesUseRexsWords() {
        #expect(AgentState.allCases.map(HoverCardContent.badge) == ["Idle", "Working", "Done", "Blocked", "Failed"])
    }
}
