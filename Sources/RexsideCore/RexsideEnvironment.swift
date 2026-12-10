import Foundation

/// Process-wide configuration read from environment variables. Dev runs and tests always point these
/// at `.scratch/`; the defaults are the user's real Rex server and Application Support.
public struct RexsideEnvironment: Sendable {
    /// `REXSIDE_REX_SERVER`: the Rex server address (`unix:///abs/path.sock` or a bare socket path).
    public var rexServer: String
    /// `REXSIDE_DATA_DIR`: where settings and task records live.
    public var dataDirectory: URL
    /// `REXSIDE_GH`: the `gh` executable (tests point it at a fake script).
    public var ghPath: String?
    /// `REXSIDE_REX_CLI`: the `rex` executable, used only for diagnostics.
    public var rexCLI: String
    /// `REXSIDE_PANEL=floating`: never follow Rex's window (dev runs), keep a fixed floating panel.
    public var floatingPanel: Bool
    /// `REXSIDE_ALWAYS_SHOW=1`: show the side panel whatever app is in front (dev runs and screenshots).
    public var alwaysShowPanel: Bool
    /// Testing on a screen someone is using: the panel is an ordinary window kept behind everything
    /// (`REXSIDE_PANEL_BEHIND=1`), driven by background clicks and window captures.
    public var panelBehind: Bool
    /// `REXSIDE_HEADLESS=1`: windows are fully transparent and ignore the mouse; snapshots still render them.
    public var headless: Bool
    /// `REXSIDE_DEBUG=1`: accept debug commands (`dev.usefn.rexside.debug` distributed notifications).
    public var debugCommands: Bool
    /// `REXSIDE_INSTANCE`: name that debug commands address (`"to"`); several dev instances can run at once.
    public var instance: String

    public static let defaultRexSocket = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/rex/server.sock").path
    public static let defaultRexCLI = "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"

    public init(_ env: [String: String] = ProcessInfo.processInfo.environment) {
        rexServer = env["REXSIDE_REX_SERVER"] ?? "unix://" + Self.defaultRexSocket
        if let d = env["REXSIDE_DATA_DIR"], !d.isEmpty {
            dataDirectory = URL(fileURLWithPath: (d as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            dataDirectory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/rexside", isDirectory: true)
        }
        ghPath = env["REXSIDE_GH"]
        rexCLI = env["REXSIDE_REX_CLI"] ?? Self.defaultRexCLI
        floatingPanel = env["REXSIDE_PANEL"] == "floating"
        alwaysShowPanel = env["REXSIDE_ALWAYS_SHOW"] == "1"
        panelBehind = env["REXSIDE_PANEL_BEHIND"] == "1"
        headless = env["REXSIDE_HEADLESS"] == "1"
        debugCommands = env["REXSIDE_DEBUG"] == "1"
        instance = env["REXSIDE_INSTANCE"] ?? "default"
    }

    /// The Unix socket path of `rexServer`.
    public var rexSocketPath: String { Self.socketPath(fromServer: rexServer) }

    /// Connected to the user's own Rex server (not an isolated dev or test server).
    public var usesUsersRexServer: Bool {
        func canonical(_ p: String) -> String { URL(fileURLWithPath: p).standardizedFileURL.resolvingSymlinksInPath().path }
        return canonical(rexSocketPath) == canonical(Self.defaultRexSocket)
    }

    public static func socketPath(fromServer s: String) -> String {
        if s.hasPrefix("unix://") {
            let rest = String(s.dropFirst("unix://".count))
            return rest.removingPercentEncoding ?? rest
        }
        return (s as NSString).expandingTildeInPath
    }

    public func ensureDataDirectory() throws {
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    }
}
