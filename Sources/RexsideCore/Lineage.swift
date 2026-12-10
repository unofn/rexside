import Foundation
import Observation

/// Which block created a session or window. Rex doesn't record it, so the Rex layer infers it: a `rex`
/// command-line client joins (its pid is in `client_joined`), its parent processes lead to the `login`
/// process of some terminal block, and the session or window it creates right after belongs to that block.
public struct LineageLink: Codable, Sendable, Hashable {
    /// The terminal block whose program ran `rex new` / `rex window new`.
    public var parent: BlockLocation
    public var at: Date
    public init(parent: BlockLocation, at: Date) { self.parent = parent; self.at = at }
}

/// Child session or window → the block that created it. Persisted as `lineage.json` in the data directory
/// so it survives restarts; links for sessions and windows that no longer exist are pruned.
@MainActor
@Observable
public final class LineageStore {
    /// Keyed by the child's session ID or window ID.
    public private(set) var links: [String: LineageLink] = [:]
    @ObservationIgnored private let file: JSONFile<[String: LineageLink]>?

    /// `dataDirectory` nil keeps everything in memory (tests).
    public init(dataDirectory: URL?) {
        file = dataDirectory.map { JSONFile($0.appendingPathComponent("lineage.json")) }
        links = (try? file?.load()) ?? [:]
    }

    public func record(child: String, parent: BlockLocation, at: Date = Date()) {
        guard links[child]?.parent != parent else { return }
        links[child] = LineageLink(parent: parent, at: at)
        persist()
    }

    /// Forgets links whose child no longer exists (call after a full read of the server).
    public func prune(keeping live: Set<String>) {
        let kept = links.filter { live.contains($0.key) }
        guard kept.count != links.count else { return }
        links = kept
        persist()
    }

    /// The creator of a window, else of its session.
    public func parent(window: WindowID?, session: SessionID) -> BlockLocation? {
        if let window, let l = links[window] { return l.parent }
        return links[session]?.parent
    }

    private func persist() { try? file?.save(links) }
}
