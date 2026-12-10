import SwiftUI
import RexsideCore

// Small pieces shared by the side panel's sections. The panel's own look is in `Look.swift`.

extension PRStatus.State {
    var label: String {
        switch self {
        case .open: "open"
        case .draft: "draft"
        case .merged: "merged"
        case .closed: "closed"
        }
    }
}

/// `~/…` for paths under the home directory.
func abbreviateHome(_ path: String, home: String = NSHomeDirectory()) -> String {
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}
