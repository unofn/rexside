import Foundation
import RexsideCore

/// A request for the detail card beside the panel (see `UIModel.hoverCard`).
public struct HoverCard: Equatable, Sendable {
    public var tab: WindowID
    /// The row's frame in the panel window (points, top-left origin).
    public var rowFrame: CGRect
    public init(tab: WindowID, rowFrame: CGRect) { self.tab = tab; self.rowFrame = rowFrame }
}
