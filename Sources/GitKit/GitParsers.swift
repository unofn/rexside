import Foundation
import RexsideCore

/// Parsers for git's machine-readable outputs. Pure functions, unit-tested directly.
enum GitParsers {
    // MARK: status --porcelain=v2 --branch -z

    struct StatusEntry: Sendable, Equatable {
        enum Kind: Sendable, Equatable { case ordinary, renamed, unmerged, untracked, ignored }
        var kind: Kind
        /// Two-letter XY code ("?" "?" for untracked); '.' means unchanged.
        var xy: String
        var path: String
        var origPath: String?

        /// A `git status --short`-style line: "XY path" or "XY old -> new".
        var shortLine: String {
            let code = kind == .untracked ? "??" : kind == .ignored ? "!!" : xy.replacingOccurrences(of: ".", with: " ")
            if let o = origPath { return "\(code) \(o) -> \(path)" }
            return "\(code) \(path)"
        }
    }

    struct Status: Sendable, Equatable {
        var oid: String?
        var head: String?
        var upstream: String?
        var ahead = 0
        var behind = 0
        var entries: [StatusEntry] = []
    }

    static func parseStatusV2(_ data: Data) -> Status {
        var st = Status()
        let fields = splitNUL(data)
        var i = 0
        while i < fields.count {
            let f = fields[i]
            i += 1
            if f.hasPrefix("# ") {
                let parts = f.dropFirst(2).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }
                let value = String(parts[1])
                switch parts[0] {
                case "branch.oid": st.oid = value == "(initial)" ? nil : value
                case "branch.head": st.head = value == "(detached)" ? nil : value
                case "branch.upstream": st.upstream = value
                case "branch.ab":
                    for token in value.split(separator: " ") {
                        if token.hasPrefix("+") { st.ahead = Int(token.dropFirst()) ?? 0 }
                        if token.hasPrefix("-") { st.behind = Int(token.dropFirst()) ?? 0 }
                    }
                default: break
                }
                continue
            }
            guard let type = f.first else { continue }
            switch type {
            case "1":
                // 1 XY sub mH mI mW hH hI path
                let p = f.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard p.count == 9 else { continue }
                st.entries.append(StatusEntry(kind: .ordinary, xy: String(p[1]), path: String(p[8])))
            case "2":
                // 2 XY sub mH mI mW hH hI Xscore path NUL origPath
                let p = f.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                let orig = i < fields.count ? fields[i] : nil
                i += 1
                guard p.count == 10 else { continue }
                st.entries.append(StatusEntry(kind: .renamed, xy: String(p[1]), path: String(p[9]), origPath: orig))
            case "u":
                // u XY sub m1 m2 m3 mW h1 h2 h3 path
                let p = f.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard p.count == 11 else { continue }
                st.entries.append(StatusEntry(kind: .unmerged, xy: String(p[1]), path: String(p[10])))
            case "?":
                st.entries.append(StatusEntry(kind: .untracked, xy: "??", path: String(f.dropFirst(2))))
            case "!":
                st.entries.append(StatusEntry(kind: .ignored, xy: "!!", path: String(f.dropFirst(2))))
            default:
                continue
            }
        }
        return st
    }

    // MARK: worktree list --porcelain -z

    struct WorktreeRecord: Sendable, Equatable {
        var path: String
        var head: String?
        var branch: String?
        var detached = false
        var bare = false
        var locked = false
        var prunable = false
    }

    static func parseWorktreeList(_ data: Data) -> [WorktreeRecord] {
        var out: [WorktreeRecord] = []
        var current: WorktreeRecord?
        for f in splitNUL(data, keepEmpty: true) {
            if f.isEmpty {
                if let c = current { out.append(c) }
                current = nil
                continue
            }
            if f.hasPrefix("worktree ") {
                if let c = current { out.append(c) }
                current = WorktreeRecord(path: String(f.dropFirst("worktree ".count)))
                continue
            }
            guard current != nil else { continue }
            if f.hasPrefix("HEAD ") { current!.head = String(f.dropFirst(5)) }
            else if f.hasPrefix("branch ") {
                let ref = String(f.dropFirst(7))
                current!.branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            }
            else if f == "detached" { current!.detached = true }
            else if f == "bare" { current!.bare = true }
            else if f == "locked" || f.hasPrefix("locked ") { current!.locked = true }
            else if f == "prunable" || f.hasPrefix("prunable ") { current!.prunable = true }
        }
        if let c = current { out.append(c) }
        return out
    }

    // MARK: log --format=%H%x00%ct%x00%s

    struct CommitInfo: Sendable, Equatable {
        var date: Date
        var subject: String
    }

    static func parseCommitInfo(_ data: Data) -> [String: CommitInfo] {
        var out: [String: CommitInfo] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let f = line.split(separator: "\0", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 3, let t = TimeInterval(f[1]) else { continue }
            out[f[0]] = CommitInfo(date: Date(timeIntervalSince1970: t), subject: f[2])
        }
        return out
    }

    // MARK: helpers

    static func splitNUL(_ data: Data, keepEmpty: Bool = false) -> [String] {
        var fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        // The output ends with a NUL; drop the empty tail it produces.
        if fields.last == "" { fields.removeLast() }
        return keepEmpty ? fields : fields.filter { !$0.isEmpty }
    }
}
