import Foundation
import Darwin
import RexsideCore

/// Path comparison that agrees with what Rex reports. A process's cwd comes from the kernel with symlinks
/// resolved (`/private/tmp/x`), while callers may pass `/tmp/x`, a trailing slash, or a directory that is
/// already gone. Foundation's `resolvingSymlinksInPath`/`standardizingPath` strip `/private` again, so
/// both sides go through `realpath(3)` here instead.
enum CanonicalPath {
    /// The absolute path with `.`/`..`/duplicate slashes removed and symlinks resolved as far as the path
    /// exists; the missing rest is appended as written.
    static func of(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : FileManager.default.currentDirectoryPath + "/" + expanded
        let lexical = normalized(absolute)
        var head = lexical
        var rest: [String] = []
        while true {
            if let real = realpath(head, nil) {
                defer { free(real) }
                let base = String(cString: real)
                return rest.isEmpty ? base : normalized(base + "/" + rest.reversed().joined(separator: "/"))
            }
            guard head != "/", let slash = head.lastIndex(of: "/") else { return lexical }
            rest.append(String(head[head.index(after: slash)...]))
            head = slash == head.startIndex ? "/" : String(head[..<slash])
        }
    }

    /// Lexical clean-up only: no file system access.
    static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for c in path.split(separator: "/", omittingEmptySubsequences: true) {
            if c == "." { continue }
            if c == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(c)
        }
        return "/" + parts.joined(separator: "/")
    }

    /// True when `path` is `directory` or inside it (both already canonical).
    static func isInside(_ path: String, _ directory: String) -> Bool {
        if directory == "/" { return path.hasPrefix("/") }
        return path == directory || path.hasPrefix(directory + "/")
    }
}
