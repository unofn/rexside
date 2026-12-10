import Foundation
import Testing
import RexsideCore
@testable import RexsideUI

@MainActor
private final class FakePoster: NotificationPosting {
    var onClick: (@MainActor (PRNotification) -> Void)?
    private(set) var posted: [PRNotification] = []
    private(set) var authorizationRequested = false
    func requestAuthorization() { authorizationRequested = true }
    func post(_ notification: PRNotification) { posted.append(notification) }
}

private func event(_ kind: PREvent.Kind, number: Int = 5001) -> PREvent {
    let state: PRStatus.State = switch kind { case .ciFailed: .open; case .merged: .merged; case .closed: .closed }
    return PREvent(kind: kind, repoName: "acme-app", repoPath: "/code/acme-app", worktree: "/code/wt/login",
                   branch: "feat/login",
                   pr: PRStatus(number: number, title: "Add login page", url: "https://github.invalid/acme/app/pull/\(number)",
                                state: state, ci: kind == .ciFailed ? .failure : .success))
}

@MainActor
@Suite struct PRNotifierTests {
    final class Recorder {
        var jumps: [BlockLocation] = []
        var opened: [PRStatus] = []
        var agentAt: [String: BlockLocation] = [:]
    }

    private func make() -> (PRNotifier, FakePoster, Recorder) {
        let poster = FakePoster()
        let rec = Recorder()
        let n = PRNotifier(poster: poster, actions: .init(agent: { rec.agentAt[$0] }, jump: { rec.jumps.append($0) },
                                                          openPR: { rec.opened.append($0) }))
        return (n, poster, rec)
    }

    @Test func textsHaveRepoNumberKindTitleAndBranch() {
        let (n, poster, _) = make()
        n.notify(event(.ciFailed))
        n.notify(event(.merged, number: 5002))
        n.notify(event(.closed, number: 5003))
        #expect(poster.posted.map(\.title) == ["acme-app #5001 CI failed", "acme-app #5002 merged", "acme-app #5003 closed (not merged)"])
        #expect(poster.posted.allSatisfy { $0.body == "Add login page\nfeat/login" })
        #expect(Set(poster.posted.map(\.id)).count == 3)
        #expect(poster.posted.first?.id == "pr-/code/acme-app#5001-ciFailed")
    }

    @Test func titlesUseTheLanguageAtPostingTime() {
        let (n, poster, _) = make()
        Localization.$override.withValue(.zhHans) {
            n.notify(event(.ciFailed))
            n.notify(event(.merged, number: 5002))
            n.notify(event(.closed, number: 5003))
        }
        n.notify(event(.merged, number: 5004))
        #expect(poster.posted.map(\.title) == ["acme-app #5001 CI 失败", "acme-app #5002 已合并", "acme-app #5003 已关闭（未合并）",
                                               "acme-app #5004 merged"])
        // Only the text follows the language.
        #expect(poster.posted.first?.id == "pr-/code/acme-app#5001-ciFailed")
        #expect(poster.posted.first?.userInfo["kind"] == "ciFailed")
    }

    @Test func clickJumpsToTheAgentInTheWorktreeElseOpensThePR() throws {
        let (n, poster, rec) = make()
        n.notify(event(.ciFailed))
        let posted = try #require(poster.posted.first)
        // No agent there: the browser.
        poster.onClick?(posted)
        #expect(rec.opened.map(\.url) == ["https://github.invalid/acme/app/pull/5001"] && rec.jumps.isEmpty)
        // An agent works in that worktree: jump to it.
        let loc = BlockLocation(sessionID: "s1", windowID: "w1", blockID: "b1")
        rec.agentAt["/code/wt/login"] = loc
        poster.onClick?(posted)
        #expect(rec.jumps == [loc] && rec.opened.count == 1)
    }

    @Test func aClickNeedsOnlyTheUserInfo() throws {
        let original = PRNotification(event(.merged))
        // What the system hands back after a restart: [AnyHashable: Any].
        let info: [AnyHashable: Any] = original.userInfo.reduce(into: [:]) { $0[$1.key] = $1.value }
        let back = try #require(PRNotification(userInfo: info))
        #expect(back == original)
        #expect(back.pr.url == original.url && back.pr.number == 5001 && back.pr.state == .merged)
        #expect(PRNotification(userInfo: ["id": "x"]) == nil)
    }

    @Test func headlessAndTheLogVariableOnlyLog() {
        let plain = RexsideEnvironment(["REXSIDE_DATA_DIR": "/tmp/x"])
        let headless = RexsideEnvironment(["REXSIDE_DATA_DIR": "/tmp/x", "REXSIDE_HEADLESS": "1"])
        #expect(!PRNotifier.logsOnly(plain, variables: [:]))
        #expect(PRNotifier.logsOnly(headless, variables: [:]))
        #expect(PRNotifier.logsOnly(plain, variables: ["REXSIDE_NOTIFY_LOG": "1"]))
    }

    @Test func theLogPosterAppendsOneJSONLinePerNotification() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rexside-notify-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("notifications.jsonl")
        let poster = NotificationLogPoster(url: url)
        let n = PRNotifier(poster: poster, actions: .init(agent: { _ in nil }, jump: { _ in }, openPR: { _ in }))
        n.notify(event(.ciFailed))
        n.notify(event(.closed, number: 7))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        let d = JSONDecoder()
        let first = try d.decode(PRNotification.self, from: Data(lines[0].utf8))
        #expect(first.title == "acme-app #5001 CI failed" && first.kind == .ciFailed && first.worktree == "/code/wt/login")
        let raw = try #require(try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any])
        #expect(raw["title"] as? String == "acme-app #7 closed (not merged)")
        #expect((raw["at"] as? String)?.hasPrefix("20") == true)
    }
}
