import SwiftUI
import RexsideCore

/// The repo section: the git repos that terminals in Rex are working in, each repo's main checkout as a row
/// and its other worktrees indented under it, with what the tab list below can't show: uncommitted
/// changes, ↑/↓, the PR and its CI. Agents' states, where Rex.app is and going to a terminal are the tab
/// list's (user 2026-12-10: the two sections don't do each other's job), so rows don't show or do those.
/// What only this section can do besides: ⊕ under the pointer opens a new Rex session in that checkout.
/// Nothing is configured: repos come from the directories open in Rex.
struct ReposSection: View {
    let model: UIModel

    var body: some View {
        let repos = model.repoEntries()
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(title: L("Repos", zh: "仓库"), count: nil)
                .padding(.horizontal, 8).padding(.top, 2).padding(.bottom, 4)
            ForEach(repos) { repo in
                VStack(alignment: .leading, spacing: 0) {
                    RepoLine(model: model, repo: repo)
                    ForEach(model.reposCollapsed(repo) ? [] : repo.worktrees.filter { !$0.isMain }) { w in
                        WorktreeLine(model: model, repo: repo, entry: w)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity))
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(Theme.listAnimation, value: repos.map {
            "\($0.id):\(model.reposCollapsed($0)):\($0.worktrees.map(\.id).joined(separator: ","))"
        })
    }
}

struct RepoLine: View {
    let model: UIModel
    let repo: RepoEntry
    @State private var hovering = false

    private var main: WorktreeEntry? { repo.worktrees.first(where: \.isMain) }

    /// Why PRs couldn't be read for this repo (gh failed for its branches), nil when they could.
    private var prFailure: String? {
        for w in repo.worktrees { if case .failed(let m) = w.pr { return m } }
        return nil
    }

    var body: some View {
        HStack(spacing: 8) {
            NewSessionIcon(model: model, shown: hovering || model.tabsUI.forcedHover == repo.path,
                           path: main?.path, label: repo.name) {
                RoundedRectangle(cornerRadius: 2.5).fill(Theme.repoColor(repo.path)).frame(width: 9, height: 9)
            }
            HStack(spacing: 8) {
                Text(repo.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                    .layoutPriority(1)
                if model.reposCollapsed(repo), repo.worktrees.count > 1 {
                    // How many are folded away; a click anywhere on the row unfolds them.
                    Text("+\(repo.worktrees.count - 1)").font(Theme.metaFont).foregroundStyle(Theme.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.text.opacity(0.08)))
                        .transition(.opacity)
                }
                Spacer(minLength: 6)
                if repo.error == nil, let main {
                    if let why = prFailure {
                        Text("PR").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.blocked.opacity(0.9))
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Theme.blocked.opacity(0.5)))
                            .help(L("Couldn't read this repo's PRs (retrying automatically): \(why)",
                                    zh: "读不到这个仓库的 PR（会自动重试）：\(why)"))
                    }
                    if let b = main.branch {
                        Text(b).font(Theme.metaFont).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: 90, alignment: .trailing)
                    }
                }
            }
            if let error = repo.error {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(Theme.blocked)
                    .help(error)
            } else if let main {
                GitCounts(status: main.status, againstBase: false)
                // The main checkout's PR, opened by a click like a worktree row's.
                if case .found(let p) = main.pr { PRMark(pr: p) { model.openPR(p) } }
            }
        }
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        // A repo with worktrees folds like a group (user 2026-12-09). Nothing else here is a click: going to a
        // terminal is the tab list's job (decisions 3b).
        .rowChrome(action: repo.worktrees.count > 1 ? { withAnimation(Theme.listAnimation) { model.toggleCollapsed(repo) } } : nil)
        .accessibilityLabel(L("Repo \(repo.name)", zh: "仓库 \(repo.name)"))
        .accessibilityActions {
            if let main { Button(L("New Session Here", zh: "在这里新建会话")) { model.newSession(at: main.path, label: repo.name) } }
        }
        .contextMenu { WorktreeMenu(model: model, entry: main) }
        .help(abbreviateHome(repo.path))
    }
}

struct WorktreeLine: View {
    let model: UIModel
    let repo: RepoEntry
    let entry: WorktreeEntry
    @State private var hovering = false

    private var name: String { (entry.path as NSString).lastPathComponent }

    var body: some View {
        let status = entry.status
        let pr = entry.pr
        HStack(spacing: 7) {
            NewSessionIcon(model: model, shown: hovering || model.tabsUI.forcedHover == entry.path,
                           path: entry.path, label: name) { WorktreeGlyph() }
            // The worktree's name wins the space; the branch (only shown when it differs) gives way first.
            HStack(spacing: 7) {
                Text(name).font(Theme.rowFont).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                if let b = entry.branch, WorktreeLayout.directoryName(forBranch: b) != name {
                    Text(b).font(Theme.metaFont).foregroundStyle(Theme.tertiary).lineLimit(1).truncationMode(.middle)
                        .frame(minWidth: 34, maxWidth: 80, alignment: .trailing)
                }
            }
            GitCounts(status: status, againstBase: true)
            if case .found(let p) = pr { PRMark(pr: p) { model.openPR(p) } }
        }
        .onHoverAlways { h in withAnimation(.easeOut(duration: 0.12)) { hovering = h } }
        .rowChrome(indent: 14)
        .accessibilityLabel(accessibilityText)
        .accessibilityActions { Button(L("New Session Here", zh: "在这里新建会话")) { model.newSession(at: entry.path, label: name) } }
        .contextMenu { WorktreeMenu(model: model, entry: entry) }
        .help([entry.branch ?? L("(detached HEAD)", zh: "（分离的 HEAD）"), abbreviateHome(entry.path)].joined(separator: "\n"))
    }

    private var accessibilityText: String {
        guard let b = entry.branch else { return "worktree \(name)" }
        return L("worktree \(name), branch \(b)", zh: "worktree \(name)，分支 \(b)")
    }
}

/// Rex's git glyph (the one it shows for git in its tabs), or a branch symbol without Rex.app.
struct WorktreeGlyph: View {
    var body: some View {
        Group {
            if let g = RexLook.shared.glyph("git") {
                Image(nsImage: g).renderingMode(.template).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 11, height: 11)
            } else {
                Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .medium))
            }
        }
        .foregroundStyle(Theme.tertiary)
        .frame(width: 16)
    }
}

/// ↑ahead ↓behind (against the upstream, else the base) and the number of uncommitted changes.
/// A checkout's git state: "✎3" files with uncommitted changes, then "↑2" commits not pushed and "↓1" not
/// pulled yet (against the upstream; a worktree without one counts against the base, e.g. origin/main).
/// Neutral colors: none of it needs you right away, unlike the agent column.
struct GitCounts: View {
    let status: GitStatus?
    let againstBase: Bool

    var body: some View {
        if let s = status {
            let upstream = s.upstream != nil || !againstBase
            let (ahead, behind) = upstream ? (s.ahead, s.behind) : (s.aheadOfBase, s.behindBase)
            let fallback = upstream ? L("upstream", zh: "上游") : L("base", zh: "基线")
            let ref = (upstream ? s.upstream : s.base) ?? fallback
            HStack(spacing: 5) {
                if s.changedFiles > 0 {
                    let files = s.changedFiles == 1 ? "file has" : "files have"
                    HStack(spacing: 1.5) {
                        Image(systemName: "pencil").font(.system(size: 8.5, weight: .bold))
                        Text("\(s.changedFiles)").font(Theme.metaFont).contentTransition(.numericText())
                    }
                    .help(L("\(s.changedFiles) \(files) uncommitted changes", zh: "\(s.changedFiles) 个文件有未提交的改动"))
                }
                if ahead > 0 {
                    let commits = ahead == 1 ? "commit" : "commits"
                    count("↑", ahead).help(upstream
                        ? L("\(ahead) \(commits) not yet pushed to \(ref)", zh: "\(ahead) 个提交还没推到 \(ref)")
                        : L("\(ahead) \(commits) ahead of \(ref)", zh: "比 \(ref) 多 \(ahead) 个提交"))
                }
                if behind > 0 {
                    let commits = behind == 1 ? "commit" : "commits"
                    count("↓", behind).help(upstream
                        ? L("\(behind) \(commits) on \(ref) not yet pulled", zh: "\(ref) 有 \(behind) 个提交还没拉下来")
                        : L("\(behind) \(commits) behind \(ref)", zh: "落后 \(ref) \(behind) 个提交"))
                }
            }
            .foregroundStyle(Theme.secondary)
            .animation(.snappy, value: [ahead, behind, s.changedFiles])
            .fixedSize() // never wraps; the names give way instead
        }
    }

    private func count(_ arrow: String, _ n: Int) -> some View {
        Text("\(arrow)\(n)").font(Theme.metaFont).contentTransition(.numericText())
    }
}

/// "#42" in the PR's color (open green, draft gray, merged purple, closed dim), then CI while it is open:
/// ✓ passed, ✕ failed, a gray clock while running (not orange: next to a working agent's spinner the two
/// looked alike). Click opens it.
struct PRMark: View {
    let pr: PRStatus
    let open: () -> Void
    var body: some View {
        // It opens a web page, so it points like a link; the rest of the panel keeps the arrow (decisions 3b).
        button.fixedSize().onHoverAlways(cursor: .pointingHand) { _ in }
    }

    private var button: some View {
        Button(action: open) {
            HStack(spacing: 3) {
                Text(verbatim: "#\(pr.number)").font(Theme.metaFont)
                if let symbol = ciSymbol, pr.state == .open || pr.state == .draft {
                    Image(systemName: symbol).font(.system(size: 8, weight: .heavy)).foregroundStyle(ciColor)
                }
            }
            .foregroundStyle(stateColor)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(Text(verbatim: L("PR #\(pr.number): \(pr.title) (\(pr.state.label), CI \(ciText))",
                               zh: "PR #\(pr.number)：\(pr.title)（\(pr.state.label)，CI \(ciText)）")))
    }

    private var stateColor: Color {
        switch pr.state {
        case .open: Theme.green
        case .draft: Theme.secondary
        case .merged: Theme.merged
        case .closed: Theme.tertiary
        }
    }

    /// A mark, not a dot: dots already mean an agent's state in the column to the right.
    private var ciSymbol: String? {
        switch pr.ci {
        case .success: "checkmark"
        case .failure: "xmark"
        case .pending: "clock"
        case .none: nil
        }
    }

    private var ciColor: Color {
        switch pr.ci {
        case .success: Theme.green
        case .failure: Theme.error
        case .pending: Theme.secondary
        case .none: .clear
        }
    }

    private var ciText: String {
        switch pr.ci {
        case .success: L("passed", zh: "通过")
        case .failure: L("failed", zh: "失败")
        case .pending: L("running", zh: "进行中")
        case .none: L("none", zh: "无")
        }
    }
}

/// The icon at the start of a repo or worktree row, which turns into ⊕ under the pointer: a new Rex session
/// in that checkout, named after it, which Rex then shows (user 2026-12-10, like the ⊕ on a session title;
/// Rex's own new sessions can't pick a repo). At the start, not the end: the end holds the Git marks and
/// the PR number, which a ⊕ there would cover, push aside or keep a gap open for (a reserved slot there
/// cut off names and left every row a ragged right edge: "ui 不太好吧").
struct NewSessionIcon<Icon: View>: View {
    let model: UIModel
    let shown: Bool
    let path: String?
    let label: String
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        ZStack {
            if shown, let path {
                HoverPlusButton(help: L("New Session in \(label)", zh: "在 \(label) 里新建会话")) { model.newSession(at: path, label: label) }
                    .transition(.opacity)
            } else {
                icon().transition(.opacity)
            }
        }
        .frame(width: 16)
    }
}

struct WorktreeMenu: View {
    let model: UIModel
    let entry: WorktreeEntry?

    var body: some View {
        if let entry {
            // Only what a click can't do (the PR number opens the PR). Going to a terminal there is the tab
            // list's job.
            OpenInMenu(model: model, path: entry.path)
        }
    }
}

// MARK: - What the repo section needs from the model

extension UIModel {
    /// Every worktree of the repos that terminals in Rex are working in (from the Git layer).
    func repoEntries() -> [RepoEntry] { services.repoOverview.repos }

    func reposCollapsed(_ repo: RepoEntry) -> Bool { settings.settings.collapsedRepos.contains(repo.path) }

    /// A new Rex session in `path` (a repo's main checkout or a worktree), named `label`; Rex shows it.
    func newSession(at path: String, label: String) {
        run(.newSession(label: label, cwd: path))
    }

    func toggleCollapsed(_ repo: RepoEntry) {
        if reposCollapsed(repo) { settings.settings.collapsedRepos.removeAll { $0 == repo.path } }
        else { settings.settings.collapsedRepos.append(repo.path) }
    }

    /// The deepest known worktree containing `directory`.
    func worktree(containing directory: String) -> WorktreeEntry? {
        let dir = Self.canonical(directory)
        var best: (WorktreeEntry, Int)?
        for r in repoEntries() {
            for w in r.worktrees {
                let p = Self.canonical(w.path)
                if dir == p || dir.hasPrefix(p + "/"), p.count > (best?.1 ?? -1) { best = (w, p.count) }
            }
        }
        return best?.0
    }

    /// Agents whose working directory is in this worktree (and not in a worktree nested inside it).
    func agents(inWorktree path: String) -> [Agent] {
        let all = repoEntries().flatMap { $0.worktrees.map { Self.canonical($0.path) } }
        let me = Self.canonical(path)
        return monitor.agents.filter { a in
            guard let cwd = a.cwd.map(Self.canonical) else { return false }
            let owner = all.filter { cwd == $0 || cwd.hasPrefix($0 + "/") }.max { $0.count < $1.count }
            return owner == me
        }
    }

    /// The path with `~` expanded and symlinks resolved. Cached: rows ask for the same few paths on every
    /// redraw, and resolving touches the file system.
    static func canonical(_ path: String) -> String {
        if let hit = canonicalCache[path] { return hit }
        let p = (path as NSString).expandingTildeInPath
        let out = URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path
        if canonicalCache.count > 2000 { canonicalCache.removeAll() }
        canonicalCache[path] = out
        return out
    }

    private static var canonicalCache: [String: String] = [:]
}
