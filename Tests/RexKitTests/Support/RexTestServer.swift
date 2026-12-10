import Foundation
import Testing
import RexsideCore
@testable import RexKit

/// An isolated Rex server for one test, under `<package root>/.scratch/<name>/`, listening on
/// `<package root>/.scratch/<name>.sock`. Never the user's server. Always stopped by `withRexServer`.
final class RexTestServer: @unchecked Sendable {
    static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let scratch = packageRoot.appendingPathComponent(".scratch")
    static let rexCLI = RexsideEnvironment.defaultRexCLI
    static let fakeAgent = packageRoot.appendingPathComponent("scripts/fake-agent.py").path
    /// macOS keeps 104 bytes for a Unix socket path, NUL included.
    static let maxSocketPath = 103

    let name: String
    let dir: URL
    let socketPath: String
    var address: String { "unix://" + socketPath }
    private let lock = NSLock()
    private var process: Process?
    private var logHandle: FileHandle?

    init(name: String) throws {
        precondition(name.count <= 7, "keep test server names short (the socket file name must stay within 12 bytes): \(name)")
        self.name = name
        dir = Self.scratch.appendingPathComponent(name)
        socketPath = Self.scratch.appendingPathComponent(name + ".sock").path
        let length = socketPath.utf8.count
        try #require(length <= Self.maxSocketPath,
                     "socket path is \(length) bytes, macOS allows \(Self.maxSocketPath): \(socketPath) — use a shorter checkout path or name")
    }

    /// A directory for the test's files (cwds, logs), inside the server's scratch directory.
    func workDir(_ sub: String) throws -> String {
        let url = dir.appendingPathComponent("work").appendingPathComponent(sub)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    func start() async throws {
        // A server left over at this exact address by an interrupted run: stop it by its address.
        if FileManager.default.fileExists(atPath: socketPath) { _ = Self.runCLI(["-S", address, "--autostart=false", "server", "stop"]) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let config = dir.appendingPathComponent("init.lua")
        if !FileManager.default.fileExists(atPath: config.path) { FileManager.default.createFile(atPath: config.path, contents: Data()) }
        let logURL = dir.appendingPathComponent("server.log")
        FileManager.default.createFile(atPath: logURL.path, contents: Data())
        let log = try FileHandle(forWritingTo: logURL)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.rexCLI)
        p.arguments = ["server", "run", "--listen", address, "--state-dir", dir.appendingPathComponent("state").path,
                       "--restore=false", "--config", config.path]
        p.standardOutput = log
        p.standardError = log
        p.standardInput = FileHandle.nullDevice
        try Self.spawn(p)
        lock.withLock { process = p; logHandle = log }
        // Ready once it answers a hello.
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let c = RexConnection(socketPath: socketPath)
            if (try? await c.open()) != nil { await c.close(); return }
            try await Task.sleep(for: .milliseconds(50))
        }
        await stop()
        Issue.record("rex server \(name) did not start; see \(logURL.path)")
        throw CancellationError()
    }

    func stop() async {
        guard let p = lock.withLock({ process }) else { return }
        _ = Self.runCLI(["-S", address, "--autostart=false", "server", "stop"])
        if !(await Self.waitForExit(p, .seconds(5))) {
            p.terminate()
            if !(await Self.waitForExit(p, .seconds(2))) { kill(p.processIdentifier, SIGKILL) }
        }
        let log = lock.withLock { () -> FileHandle? in
            process = nil
            defer { logHandle = nil }
            return logHandle
        }
        Self.spawnLock.withLock { try? log?.close() }
    }

    /// Parallel tests start processes at the same time; `Process.run` then sometimes fails with EBADF
    /// (a descriptor closed by another thread while it spawns). Spawn one at a time and retry that case.
    private static let spawnLock = NSLock()

    static func spawn(_ p: Process) throws {
        var attempt = 0
        while true {
            do {
                try spawnLock.withLock { try p.run() }
                return
            } catch let e as NSError where e.domain == NSPOSIXErrorDomain && e.code == Int(EBADF) && attempt < 3 {
                attempt += 1
            }
        }
    }

    var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }

    private static func waitForExit(_ p: Process, _ timeout: Duration) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while p.isRunning {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @discardableResult
    static func runCLI(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: rexCLI)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try spawn(p) } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// A plain control connection for arranging the test (creating sessions, typing), attached to all sessions.
    func client() async throws -> RexConnection {
        let c = RexConnection(socketPath: socketPath)
        try await c.open(clientName: "rexside-test")
        _ = try await c.attachAll(scope: "session")
        return c
    }
}

/// Runs `body` with a started server and always stops it afterwards, also when `body` throws.
func withRexServer<T>(_ name: String, isolation: isolated (any Actor)? = #isolation,
                      _ body: (RexTestServer) async throws -> T) async throws -> T {
    let server = try RexTestServer(name: name)
    try await server.start()
    do {
        let result = try await body(server)
        await server.stop()
        return result
    } catch {
        await server.stop()
        throw error
    }
}

// MARK: Arranging sessions

extension RexConnection {
    /// Creates a session with one terminal running `command` directly (no shell, no rc files), or an
    /// interactive `zsh -f` when `command` is nil. Returns its location. `login: false`: otherwise Rex
    /// runs the command under `login`, which then stays the (root, cwd-less) foreground process.
    /// `windowLabel` nil leaves Rex's default label ("Window " + the window ID's last 8 characters).
    /// `login: true` keeps Rex's default: the terminal's own process is a root `login`, the command under it.
    func makeSession(_ label: String, cwd: String, command: [String]? = nil, windowLabel: String? = "w",
                     login: Bool = false) async throws -> BlockLocation {
        let cmd = command ?? ["/bin/zsh", "-f", "-i"]
        var options: [String: JSONValue] = ["cwd": .string(cwd), "shell": "none", "command": .array(cmd.map { .string($0) })]
        if !login { options["login"] = false }
        var window: [String: JSONValue] = [
            "layout": ["block": ["flavor": "com.superlogical.terminal.shell", "options": .object(options)]],
        ]
        if let windowLabel { window["window_label"] = .string(windowLabel) }
        let r = try await call("session.create", [
            "label": .string(label),
            "initial_windows": [.object(window)],
        ])
        let w = try #require(r["initial_windows"]?.array?.first)
        return BlockLocation(sessionID: try #require(r["session_id"]?.string), windowID: w["window_id"]?.string,
                             blockID: try #require(w["block_ids"]?.array?.first?.string))
    }

    /// Runs the fake agent directly as the terminal's program.
    func makeAgent(_ label: String, cwd: String, _ args: [String], windowLabel: String? = "w") async throws -> BlockLocation {
        try await makeSession(label, cwd: cwd, command: ["/usr/bin/python3", RexTestServer.fakeAgent] + args, windowLabel: windowLabel)
    }

    func type(_ text: String, _ at: BlockLocation) async throws {
        _ = try await blockCall("com.superlogical.terminal.write", session: at.sessionID, block: at.blockID,
                                args: ["data": .string(text)])
    }

    func destroy(_ session: SessionID) async throws {
        _ = try await call("session.destroy", ["session_id": .string(session)])
    }
}

// MARK: Waiting

/// Polls `condition` on the main actor until it holds or `timeout` passes.
@MainActor
@discardableResult
func eventually(_ what: String, timeout: Duration = .seconds(10), sourceLocation: SourceLocation = #_sourceLocation,
                _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        if ContinuousClock.now >= deadline {
            Issue.record("timed out waiting for: \(what)", sourceLocation: sourceLocation)
            return false
        }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return true
}

/// Records transitions published by a monitor.
@MainActor
final class TransitionLog {
    private(set) var all: [AgentTransition] = []
    init(_ monitor: RexMonitor) {
        monitor.observeTransitions { [weak self] t in self?.all.append(t) }
    }
    func clear() { all = [] }
    func of(_ block: BlockID) -> [(AgentState?, AgentState?)] {
        all.filter { $0.agent.id == block }.map { ($0.from, $0.to) }
    }
}

/// A monitor on a test server with fast reconnects and output refresh.
@MainActor
func makeMonitor(_ server: RexTestServer, lineage: LineageStore? = nil) -> RexMonitor {
    let m = RexMonitor(socketPath: server.socketPath)
    m.lineage = lineage
    m.reconnectDelay = .milliseconds(100)
    m.reconnectMaxDelay = .milliseconds(400)
    m.outputRefreshInterval = .milliseconds(300)
    m.start()
    return m
}
