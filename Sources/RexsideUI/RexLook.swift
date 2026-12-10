import AppKit
import SwiftUI
import RexsideCore

/// Everything rexside borrows from Rex.app to look like it, all read-only and all in this file: the theme
/// Rex is using (its design tokens), its program glyphs, and which session Rex.app is showing. Rex.app is found by bundle id and nothing of it is copied into this repo; without it (or if a
/// Rex update changes these formats) the baked-in Merino Dark is used and the rest is simply absent.
@MainActor
@Observable
public final class RexLook {
    public static let shared = RexLook()

    public private(set) var palette: RexPalette = .merinoDark
    /// The session Rex.app shows (it records it in its preferences when the user switches).
    public private(set) var focusedSessionID: SessionID?
    /// Rex.app › 设置 › interface style: how its window chrome is drawn.
    public private(set) var chrome: RexChrome = .blendTheme
    /// Blocks with activity Rex.app alerted about that nobody has looked at yet, and blocks marked unread
    /// (Rex's unread dot, decisions 9), from its preferences `Workspace.programActivitySeen` and
    /// `Workspace.unreadMarks`.
    public private(set) var unreadBlocks: Set<BlockID> = []
    /// Tabs muted in Rex.app (its preference `Workspace.mutedTabs`).
    public private(set) var mutedWindows: Set<WindowID> = []
    /// Set while windows are drawn into PNGs (debug snapshots), which can't capture glass.
    public var snapshotting = false
    /// Debug only: show this Rex theme / interface style instead of the one Rex.app uses.
    @ObservationIgnored public var forcedTheme: String? { didSet { reload() } }
    @ObservationIgnored public var forcedChrome: RexChrome? { didSet { reload() } }
    /// Debug only (screenshots on an isolated server, where Rex.app records nothing): pretend Rex.app shows
    /// this session, and that these blocks are unread.
    @ObservationIgnored public var forcedFocusedSession: SessionID? { didSet { reload() } }
    @ObservationIgnored public var forcedUnread: Set<BlockID>? { didSet { lastActivitySeen = nil; reload() } }

    static let bundleID = "com.superlogical.rex"
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var themes: [String: RexPalette]?
    /// The last `Workspace.programActivitySeen` and `Workspace.unreadMarks` read; parsed again only when
    /// one of them changes.
    @ObservationIgnored private var lastActivitySeen: NSObject?
    @ObservationIgnored private var lastUnreadMarks: NSObject?
    @ObservationIgnored private var glyphs: [String: NSImage] = [:]
    @ObservationIgnored private lazy var glyphBundle: Bundle? = Self.appURL.flatMap {
        Bundle(url: $0.appendingPathComponent("Contents/Resources/SuperBlockIcons_SuperBlockIcons.bundle"))
    }

    static var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }

    /// Reads Rex's settings now and then once a second (cheap: preferences are cached by cfprefsd).
    public func start() {
        reload()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { RexLook.shared.reload() }
        }
    }

    func reload() {
        let domain = Self.bundleID as CFString
        CFPreferencesAppSynchronize(domain)
        func pref(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, domain) }

        let appearance = pref("Workspace.appearance") as? String
        // The system's own setting (NSApp's appearance is ours to set, so it can't tell).
        let systemDark = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        let dark = appearance == "dark" || (appearance != "light" && systemDark)
        let id = forcedTheme ?? (pref(dark ? "Workspace.darkThemeID" : "Workspace.lightThemeID") as? String)
            ?? (dark ? "merino-dark" : "merino-light")
        if id != palette.id {
            let next = loadTheme(id) ?? (dark ? .merinoDark : loadTheme("merino-light") ?? .merinoDark)
            if next != palette { palette = next }
        }
        // Every rexside window (panel, settings, menus) in Rex's light or dark.
        let named: NSAppearance.Name = palette.isDark ? .darkAqua : .aqua
        // (No NSApp in unit tests.)
        if let app = NSApp, app.appearance?.name != named { app.appearance = NSAppearance(named: named) }

        let style = forcedChrome ?? RexChrome(rawValue: pref("Workspace.interfaceStyle") as? String ?? "") ?? .blendTheme
        if style != chrome { chrome = style }

        let focused = forcedFocusedSession
            ?? (pref("Workspace.lastFocusedSession") as? Data).flatMap(Self.sessionID(fromFocusRecord:))
        if focused != focusedSessionID { focusedSessionID = focused }

        if let forced = forcedUnread {
            if forced != unreadBlocks { unreadBlocks = forced }
        } else {
            // Rex keeps about a thousand entries: compare the raw value, parse only when Rex wrote a new one.
            let seen = (pref("Workspace.programActivitySeen") as? NSObject) ?? NSNull()
            let marks = (pref("Workspace.unreadMarks") as? NSObject) ?? NSNull()
            if (lastActivitySeen.map({ !$0.isEqual(seen) }) ?? true) || (lastUnreadMarks.map({ !$0.isEqual(marks) }) ?? true) {
                lastActivitySeen = seen
                lastUnreadMarks = marks
                let unread = Self.unreadBlocks(activitySeen: seen, marks: marks)
                if unread != unreadBlocks { unreadBlocks = unread }
            }
        }
        let muted = Self.mutedWindows(pref("Workspace.mutedTabs"))
        if muted != mutedWindows { mutedWindows = muted }
    }

    private func loadTheme(_ id: String) -> RexPalette? {
        if themes == nil {
            let url = Self.appURL?.appendingPathComponent(
                "Contents/Resources/SuperUI_SuperDesignTokens.bundle/Contents/Resources/themes.json")
            themes = url.flatMap { try? Data(contentsOf: $0) }.map(RexPalette.parse) ?? [:]
        }
        return themes?[id]
    }

    /// Rex's glyph for a program ("claude", "codex", "terminal", …) as a template image, nil when Rex has none.
    public func glyph(_ name: String) -> NSImage? {
        if let g = glyphs[name] { return g }
        guard let img = glyphBundle?.image(forResource: "block-glyph-\(name)")?.copy() as? NSImage else { return nil }
        img.isTemplate = true
        glyphs[name] = img
        return img
    }

    /// `{"sessionID":"session:…"}`, as Rex.app stores it.
    nonisolated static func sessionID(fromFocusRecord data: Data) -> SessionID? {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["sessionID"] as? String
    }

    /// Rex.app's unread rule (decisions 9): `alerted` and `receipts` are lists of `{block, date, record}`;
    /// a block is unread when its latest alert has no receipt for that block dated at or after it.
    /// "Mark as Unread" goes to `marks` (`Workspace.unreadMarks`, a list of `{block, date, server, session}`,
    /// seen on the real Rex.app; "Mark as Read" takes the entry out): a mark counts like an alert.
    nonisolated static func unreadBlocks(activitySeen value: Any?, marks: Any? = nil) -> Set<BlockID> {
        let dict = value as? [String: Any] ?? [:]
        func latest(_ entries: Any?, into out: inout [BlockID: Date]) {
            for entry in entries as? [[String: Any]] ?? [] {
                guard let block = entry["block"] as? String, let date = entry["date"] as? Date else { continue }
                if let d = out[block], d >= date { continue }
                out[block] = date
            }
        }
        var read: [BlockID: Date] = [:]
        latest(dict["receipts"], into: &read)
        var alerted: [BlockID: Date] = [:]
        latest(dict["alerted"], into: &alerted)
        latest(marks, into: &alerted)
        return Set(alerted.compactMap { block, alerted in
            if let r = read[block], r >= alerted { return nil }
            return block
        })
    }

    /// `Workspace.mutedTabs`: a list of `{server, session, window}` (seen on the real Rex.app).
    nonisolated static func mutedWindows(_ value: Any?) -> Set<WindowID> {
        Set((value as? [[String: Any]] ?? []).compactMap { $0["window"] as? String })
    }

    /// The tab Rex.app shows: the focused session's active tab (its only tab when Rex didn't say).
    nonisolated public static func focusedTab(in sessions: [RexSession], session: SessionID?) -> WindowID? {
        guard let session, let s = sessions.first(where: { $0.id == session }) else { return nil }
        if let a = s.activeWindowID, s.windows.contains(where: { $0.id == a }) { return a }
        return s.windows.count == 1 ? s.windows.first?.id : nil
    }

    /// The block Rex.app shows: the focused session's active tab's focused pane. nil when unknown.
    nonisolated public static func focusedBlock(in sessions: [RexSession], session: SessionID?) -> BlockID? {
        guard let session, let s = sessions.first(where: { $0.id == session }) else { return nil }
        let w = s.windows.first { $0.id == s.activeWindowID } ?? (s.windows.count == 1 ? s.windows.first : nil)
        guard let w else { return nil }
        return w.focusedBlockID ?? (w.blocks.count == 1 ? w.blocks.first?.id : nil)
    }
}

/// Rex's interface styles (`MaterialStyles-*.json` in Rex.app). The window chrome is glass in the first
/// three and a solid color in the last two.
public enum RexChrome: String, Sendable {
    /// Glass tinted with the theme's surface color over a 40% black backdrop.
    case blendTheme
    /// Glass tinted 40% black.
    case modern
    case sequoia
    /// The theme's canvas color.
    case useTheme
    /// macOS's own window color.
    case system
}

/// A Rex theme's semantic colors (`themes.json` › `semantic`), e.g. content, contentSecondary, surface,
/// strokeSubtle, accent, danger, success, warning, info, terminalAnsi0…15.
public struct RexPalette: Equatable, Sendable {
    public struct RGBA: Equatable, Sendable {
        var red, green, blue, alpha: Double
        var p3 = true
    }

    public var id: String
    public var name: String = ""
    public var isDark: Bool
    var tokens: [String: RGBA]

    public func color(_ key: String) -> Color {
        guard let c = tokens[key] ?? RexPalette.merinoDark.tokens[key] else { return .pink }
        return Color(c.p3 ? .displayP3 : .sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha)
    }

    /// All themes in a `themes.json`, by id. Themes without semantic colors are skipped.
    nonisolated static func parse(_ data: Data) -> [String: RexPalette] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [:] }
        var out: [String: RexPalette] = [:]
        for t in list {
            guard let id = t["id"] as? String, let sem = t["semantic"] as? [String: Any] else { continue }
            var tokens: [String: RGBA] = [:]
            for (k, v) in sem {
                guard let c = v as? [String: Any], let r = c["red"] as? Double, let g = c["green"] as? Double,
                      let b = c["blue"] as? Double else { continue }
                tokens[k] = RGBA(red: r, green: g, blue: b, alpha: c["alpha"] as? Double ?? 1,
                                 p3: (c["colorSpace"] as? String ?? "display-p3") == "display-p3")
            }
            guard tokens["content"] != nil else { continue }
            out[id] = RexPalette(id: id, name: t["name"] as? String ?? id,
                                 isDark: (t["appearance"] as? String ?? "dark") != "light", tokens: tokens)
        }
        return out
    }

    /// Rex's default dark theme, as shipped in Rex.app (display P3).
    public static let merinoDark = RexPalette(id: "merino-dark", name: "Merino Dark", isDark: true, tokens: [
        "canvas": RGBA(red: 0.048333, green: 0.054664, blue: 0.065916, alpha: 1),
        "surface": RGBA(red: 0.061199, green: 0.074037, blue: 0.097118, alpha: 1),
        "surfaceSubtle": RGBA(red: 0.07595, green: 0.082103, blue: 0.096615, alpha: 1),
        "surfaceRaised": RGBA(red: 0.118969, green: 0.125246, blue: 0.136337, alpha: 1),
        "terminalBackground": RGBA(red: 0.053328, green: 0.066193, blue: 0.089364, alpha: 1),
        "strokeSubtle": RGBA(red: 0.182656, green: 0.19196, blue: 0.205952, alpha: 1),
        "stroke": RGBA(red: 0.260483, green: 0.27133, blue: 0.286545, alpha: 1),
        "content": RGBA(red: 0.90627, green: 0.928648, blue: 0.951336, alpha: 1),
        "contentSecondary": RGBA(red: 0.512947, green: 0.528468, blue: 0.546957, alpha: 1),
        "contentTertiary": RGBA(red: 0.402159, green: 0.415671, blue: 0.432813, alpha: 1),
        "accent": RGBA(red: 0.271796, green: 0.508495, blue: 0.97707, alpha: 1),
        "danger": RGBA(red: 1, green: 0.449782, blue: 0.406294, alpha: 1),
        "success": RGBA(red: 0.274063, green: 0.743064, blue: 0.246304, alpha: 1),
        "warning": RGBA(red: 0.809409, green: 0.600994, blue: 0.137924, alpha: 1),
        "info": RGBA(red: 0.399202, green: 0.641636, blue: 1, alpha: 1),
        "terminalAnsi1": RGBA(red: 1, green: 0.449782, blue: 0.406294, alpha: 1),
        "terminalAnsi2": RGBA(red: 0.274063, green: 0.743064, blue: 0.246304, alpha: 1),
        "terminalAnsi3": RGBA(red: 0.809409, green: 0.600994, blue: 0.137924, alpha: 1),
        "terminalAnsi4": RGBA(red: 0.399202, green: 0.641636, blue: 1, alpha: 1),
        "terminalAnsi5": RGBA(red: 0.71343, green: 0.543466, blue: 1, alpha: 1),
        "terminalAnsi6": RGBA(red: 0.245832, green: 0.780464, blue: 0.837685, alpha: 1),
    ])
}
