import AppKit
import SwiftUI
import RexsideCore

/// An app a worktree can be opened in ("在应用中打开"): Finder, editors and IDEs, terminals.
struct OpenInApp: Identifiable {
    let id: String // bundle id
    let name: String
    let url: URL
    let icon: NSImage

    /// Known apps in menu order; only the installed ones are offered.
    static let candidates = [
        "com.apple.finder",
        "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "dev.zed.Zed",
        "com.sublimetext.4",
        "com.apple.dt.Xcode", "com.google.android.studio",
        "com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm", "com.jetbrains.goland",
        "com.jetbrains.pycharm", "com.jetbrains.pycharm.ce",
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
    ]

    /// Looked up once at launch: an app installed later shows up after a restart.
    @MainActor static let installed: [OpenInApp] = candidates.compactMap { id in
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        // The name Finder shows (localized, e.g. 访达, 终端), without ".app".
        let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icon.size = NSSize(width: 16, height: 16)
        return OpenInApp(id: id, name: name, url: url, icon: icon)
    }
}

/// "在应用中打开 ›" with the installed apps; nothing when there is no directory.
struct OpenInMenu: View {
    let model: UIModel
    let path: String?

    var body: some View {
        if let path, !OpenInApp.installed.isEmpty {
            Menu(L("Open in", zh: "在应用中打开")) {
                ForEach(OpenInApp.installed) { app in
                    Button { model.open(path, in: app) } label: {
                        Label { Text(app.name) } icon: { Image(nsImage: app.icon) }
                    }
                }
            }
        }
    }
}

extension UIModel {
    /// Opens a directory in `app` (Finder shows the folder itself).
    func open(_ path: String, in app: OpenInApp) {
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.path) else {
            show(L("Folder doesn't exist: \(abbreviateHome(path))", zh: "目录不存在：\(abbreviateHome(path))"))
            return
        }
        EventLog.log("open \(app.id) \(path)")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        let name = app.name
        NSWorkspace.shared.open([dir], withApplicationAt: app.url, configuration: config) { [weak self] _, error in
            guard let error else { return }
            let message = L("Failed to open with \(name): \(error.localizedDescription)",
                            zh: "用 \(name) 打开失败：\(error.localizedDescription)")
            Task { @MainActor in self?.show(message) }
        }
    }
}
