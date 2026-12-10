import AppKit
import Foundation

/// A small local diagnostics log at `<data dir>/events.log`: jumps, panel visibility, window-follow
/// placements and the hotkey. Evidence for checks that can't be screenshotted
/// (no Screen Recording), and help for bug reports. Never leaves the machine; capped at ~1 MiB.
@MainActor
enum EventLog {
    private static var url: URL?
    private static let limit = 1 << 20

    static func configure(dataDirectory: URL) {
        url = dataDirectory.appendingPathComponent("events.log")
    }

    static func log(_ message: @autoclosure () -> String) {
        guard let url else { return }
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        let line = "\(stamp) \(message())\n"
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int, size > limit {
            try? FileManager.default.removeItem(at: url)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile()
            h.write(Data(line.utf8))
            try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }

    static var frontmost: String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?" }

    static func rect(_ r: CGRect) -> String {
        "(\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height)))"
    }
}
