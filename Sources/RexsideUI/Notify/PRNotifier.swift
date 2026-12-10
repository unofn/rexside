import Foundation
import UserNotifications
import RexsideCore

// PR notifications (decisions「PR 通知」): rexside only notifies about what Rex.app can't know — a PR's CI
// starting to fail, the PR being merged, or it being closed without merging. Agent "waiting" and "done"
// notifications are Rex.app's.

/// What one PR notification says, plus everything a click needs. A click is handled from these values alone
/// (they ride in `userInfo`), so clicking a notification posted before a restart still works.
public struct PRNotification: Sendable, Codable, Equatable {
    /// Stable per PR and kind: posting the same one again replaces it instead of stacking.
    public var id: String
    public var kind: PREvent.Kind
    public var title: String
    public var body: String
    public var repo: String
    public var worktree: String
    public var branch: String
    public var number: Int
    public var prTitle: String
    public var url: String

    /// "acme-app #5001 CI failed", "… merged", "… closed (not merged)" (「… CI 失败」「… 已合并」「… 已关闭（未合并）」),
    /// in the UI language at the time it's posted; the body is the PR title and the branch.
    public init(_ e: PREvent) {
        kind = e.kind
        repo = e.repoPath
        worktree = e.worktree
        branch = e.branch
        number = e.pr.number
        prTitle = e.pr.title
        url = e.pr.url
        id = "pr-\(e.repoPath)#\(e.pr.number)-\(e.kind.rawValue)"
        let what = switch e.kind {
        case .ciFailed: L("CI failed", zh: "CI 失败")
        case .merged: L("merged", zh: "已合并")
        case .closed: L("closed (not merged)", zh: "已关闭（未合并）")
        }
        title = "\(e.repoName) #\(e.pr.number) \(what)"
        body = [e.pr.title, e.branch].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Enough of the PR to open it in the browser.
    var pr: PRStatus {
        let state: PRStatus.State = switch kind {
        case .ciFailed: .open
        case .merged: .merged
        case .closed: .closed
        }
        return PRStatus(number: number, title: prTitle, url: url, state: state, ci: kind == .ciFailed ? .failure : .none)
    }

    var userInfo: [String: String] {
        ["id": id, "kind": kind.rawValue, "title": title, "body": body, "repo": repo, "worktree": worktree,
         "branch": branch, "number": String(number), "prTitle": prTitle, "url": url]
    }

    init?(userInfo: [AnyHashable: Any]) {
        func s(_ k: String) -> String? { userInfo[k] as? String }
        guard let id = s("id"), let kind = s("kind").flatMap(PREvent.Kind.init(rawValue:)), let worktree = s("worktree"),
              let number = s("number").flatMap({ Int($0) }), let url = s("url") else { return nil }
        self.id = id; self.kind = kind; self.worktree = worktree; self.number = number; self.url = url
        title = s("title") ?? ""; body = s("body") ?? ""; repo = s("repo") ?? ""; branch = s("branch") ?? ""
        prTitle = s("prTitle") ?? ""
    }
}

/// Where notifications go: the system's notification center, or a log file in headless and test runs.
@MainActor
public protocol NotificationPosting: AnyObject {
    /// Called with the notification the user clicked.
    var onClick: (@MainActor (PRNotification) -> Void)? { get set }
    func requestAuthorization()
    func post(_ notification: PRNotification)
}

/// Turns PR events into notifications; a click jumps to the agent working in that worktree, else opens
/// the PR in the browser.
@MainActor
public final class PRNotifier {
    public struct Actions {
        /// The agent to jump to for a worktree; nil when no agent works there.
        public var agent: @MainActor (_ worktree: String) -> BlockLocation?
        public var jump: @MainActor (BlockLocation) -> Void
        public var openPR: @MainActor (PRStatus) -> Void

        public init(agent: @escaping @MainActor (String) -> BlockLocation?, jump: @escaping @MainActor (BlockLocation) -> Void,
                    openPR: @escaping @MainActor (PRStatus) -> Void) {
            self.agent = agent; self.jump = jump; self.openPR = openPR
        }
    }

    public let poster: NotificationPosting
    private let actions: Actions

    public init(poster: NotificationPosting, actions: Actions) {
        self.poster = poster
        self.actions = actions
        poster.onClick = { [weak self] in self?.clicked($0) }
    }

    /// Entry point for `RepoOverviewMonitor.onPREvent` (which already reports each PR and kind once).
    public func notify(_ event: PREvent) {
        let n = PRNotification(event)
        EventLog.log("pr \(n.kind.rawValue) \(n.title) \(n.branch)")
        poster.post(n)
    }

    public func clicked(_ n: PRNotification) {
        if let loc = actions.agent(n.worktree) {
            EventLog.log("pr notification clicked \(n.id): jump \(loc.sessionID) \(loc.blockID)")
            actions.jump(loc)
        } else {
            EventLog.log("pr notification clicked \(n.id): open \(n.url)")
            actions.openPR(n.pr)
        }
    }

    /// `REXSIDE_NOTIFY_LOG=1`: write notifications to `<data dir>/notifications.jsonl` instead of posting them.
    public static let logVariable = "REXSIDE_NOTIFY_LOG"

    /// Headless runs and `REXSIDE_NOTIFY_LOG=1` only log; nothing reaches the notification center.
    public static func logsOnly(_ env: RexsideEnvironment, variables: [String: String]) -> Bool {
        env.headless || variables[logVariable] == "1"
    }

    /// The app's notifier: system notifications (asking for permission once, now), or the log file.
    public static func live(env: RexsideEnvironment, ui: UIModel,
                            variables: [String: String] = ProcessInfo.processInfo.environment) -> PRNotifier {
        let poster: NotificationPosting
        if logsOnly(env, variables: variables) {
            poster = NotificationLogPoster(url: env.dataDirectory.appendingPathComponent("notifications.jsonl"))
        } else {
            let system = SystemNotificationPoster()
            system.requestAuthorization()
            poster = system
        }
        return PRNotifier(poster: poster, actions: Actions(
            agent: { ui.agents(inWorktree: $0).min(by: Agent.overviewOrder)?.location },
            jump: { ui.jump($0) },
            openPR: { ui.openPR($0) }))
    }
}

/// Appends one JSON object per notification to a file (`notifications.jsonl`), for headless runs and tests.
@MainActor
public final class NotificationLogPoster: NotificationPosting {
    public let url: URL
    public var onClick: (@MainActor (PRNotification) -> Void)?

    public init(url: URL) { self.url = url }

    public func requestAuthorization() {}

    public func post(_ notification: PRNotification) {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        do {
            var line = try e.encode(Line(at: Date(), notification: notification))
            line.append(0x0A)
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            let h = try FileHandle(forWritingTo: url)
            defer { try? h.close() }
            try h.seekToEnd()
            try h.write(contentsOf: line)
        } catch {
            NSLog("rexside: couldn't log a notification to \(url.path): \(error)")
        }
    }

    /// The notification's fields plus when it was posted, flat.
    struct Line: Encodable {
        var at: Date
        var notification: PRNotification
        private enum Keys: String, CodingKey { case at }
        func encode(to encoder: Encoder) throws {
            try notification.encode(to: encoder)
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(at, forKey: .at)
        }
    }
}

/// The real poster (`UNUserNotificationCenter`, which only works inside the app bundle).
@MainActor
public final class SystemNotificationPoster: NotificationPosting {
    public var onClick: (@MainActor (PRNotification) -> Void)?
    /// The center keeps its delegate weakly.
    private var delegate: Delegate?

    public init() {
        let d = Delegate { [weak self] n in
            Task { @MainActor in self?.onClick?(n) }
        }
        delegate = d
        UNUserNotificationCenter.current().delegate = d
    }

    public func requestAuthorization() {
        Task {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch {
                NSLog("rexside: notification authorization failed: \(error)")
            }
        }
    }

    public func post(_ n: PRNotification) {
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        content.sound = .default
        content.threadIdentifier = "pr-\(n.repo)#\(n.number)"
        content.userInfo = n.userInfo
        let request = UNNotificationRequest(identifier: n.id, content: content, trigger: nil)
        Task {
            do { try await UNUserNotificationCenter.current().add(request) } catch {
                NSLog("rexside: posting notification failed: \(error)")
            }
        }
    }

    /// Called by the system off the main actor: parse plain values out, then hand them over.
    final class Delegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
        let onClick: @Sendable (PRNotification) -> Void
        init(onClick: @escaping @Sendable (PRNotification) -> Void) { self.onClick = onClick }

        nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                  let n = PRNotification(userInfo: response.notification.request.content.userInfo) else { return }
            onClick(n)
        }

        nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
            [.banner, .sound]
        }
    }
}
