import CoreGraphics

/// What Accessibility says about one of Rex's windows (the AX window whose frame matches the window
/// server's).
enum RexWindowAX: Sendable, Equatable {
    /// Accessibility can't be asked (no permission, or Rex didn't answer).
    case unavailable
    /// Rex answered, but none of its AX windows has this frame. `listsSessionWindow`: Rex did list a main
    /// session window (so this one is something else, e.g. a sheet or an open panel, which often aren't in
    /// the AX window list at all).
    case notFound(listsSessionWindow: Bool)
    /// The matching AX window's subrole and identifier.
    case found(subrole: String?, identifier: String?)
}

/// Which of Rex's windows the panel follows: only its main session windows, never a dialog, sheet or the
/// settings window (seen on the real machine: the panel followed a 371×214 dialog).
enum RexWindowFilter {
    /// Without an answer from Accessibility, anything at least this big counts as a main window.
    static let minimumSize = CGSize(width: 480, height: 320)
    /// Rex's main windows report identifiers like `session-AppWindow-1` (decisions 9).
    static let mainIdentifierPrefix = "session-"
    static let standardSubrole = "AXStandardWindow"

    static func isMainWindow(size: CGSize, ax: RexWindowAX) -> Bool {
        switch ax {
        case .found(let subrole, let identifier):
            return isSessionWindow(subrole: subrole, identifier: identifier)
        case .notFound(listsSessionWindow: true):
            return false
        case .unavailable, .notFound(listsSessionWindow: false):
            return size.width >= minimumSize.width && size.height >= minimumSize.height
        }
    }

    /// An AX window that is one of Rex's main session windows.
    static func isSessionWindow(subrole: String?, identifier: String?) -> Bool {
        guard subrole == standardSubrole else { return false }
        guard let identifier, !identifier.isEmpty else { return true }
        return identifier.hasPrefix(mainIdentifierPrefix)
    }
}
