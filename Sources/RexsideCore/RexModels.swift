import Foundation

/// A terminal (or other) block as rexside sees it.
public struct RexBlock: Sendable, Equatable, Identifiable, Hashable {
    public var id: BlockID
    public var label: String?
    public var creator: String?
    public var flavor: String?
    public init(id: BlockID, label: String? = nil, creator: String? = nil, flavor: String? = nil) {
        self.id = id; self.label = label; self.creator = creator; self.flavor = flavor
    }
    public var isTerminal: Bool { creator == "com.superlogical.terminal" }
}

/// A window (Rex.app tab) and its blocks in layout order (floating layers after the tiled one).
public struct RexWindow: Sendable, Equatable, Identifiable, Hashable {
    public var id: WindowID
    public var label: String?
    public var focusedBlockID: BlockID?
    public var blocks: [RexBlock]
    public init(id: WindowID, label: String? = nil, focusedBlockID: BlockID? = nil, blocks: [RexBlock] = []) {
        self.id = id; self.label = label; self.focusedBlockID = focusedBlockID; self.blocks = blocks
    }
}

/// A session's structure from `session.view`.
public struct RexSession: Sendable, Equatable, Identifiable, Hashable {
    public var id: SessionID
    public var label: String
    public var revision: Int
    public var activeWindowID: WindowID?
    public var windows: [RexWindow]
    public init(id: SessionID, label: String, revision: Int = 0, activeWindowID: WindowID? = nil, windows: [RexWindow] = []) {
        self.id = id; self.label = label; self.revision = revision; self.activeWindowID = activeWindowID; self.windows = windows
    }

    public var allBlocks: [(window: RexWindow, block: RexBlock)] {
        windows.flatMap { w in w.blocks.map { (w, $0) } }
    }

    public func window(containing block: BlockID) -> RexWindow? {
        windows.first { $0.blocks.contains { $0.id == block } }
    }
}

/// The state of rexside's connection to the Rex server.
public enum RexConnectionState: Sendable, Equatable {
    case connecting
    case connected
    /// Lost or failed; `retryAt` is when the next attempt starts.
    case disconnected(reason: String, retryAt: Date?)

    public var isConnected: Bool { self == .connected }
}
