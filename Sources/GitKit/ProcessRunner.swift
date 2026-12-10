import Foundation
import Darwin
import Synchronization
import RexsideCore

/// Errors from git, gh and init scripts. The description is shown to the user as is.
public enum GitError: Error, Sendable, Equatable, CustomStringConvertible, LocalizedError {
    /// The command exited non-zero. `message` is its stderr (or stdout when stderr was empty), trimmed.
    case commandFailed(command: String, status: Int32, message: String)
    case timedOut(command: String, seconds: Int)
    case launchFailed(command: String, reason: String)
    /// The repo's init script exited non-zero; `tail` is the end of its output.
    case initScriptFailed(status: Int32, tail: String)
    case invalid(String)

    public var description: String {
        switch self {
        case let .commandFailed(command, status, message):
            message.isEmpty
                ? L("\(command) failed (exit code \(status))", zh: "\(command) 失败（退出码 \(status)）")
                : L("\(command) failed (exit code \(status)): \(message)", zh: "\(command) 失败（退出码 \(status)）：\(message)")
        case let .timedOut(command, seconds): L("\(command) timed out after \(seconds)s", zh: "\(command) 超时（\(seconds) 秒）")
        case let .launchFailed(command, reason): L("Couldn't run \(command): \(reason)", zh: "无法运行 \(command)：\(reason)")
        case let .initScriptFailed(status, tail):
            tail.isEmpty
                ? L("Init script failed (exit code \(status))", zh: "初始化脚本失败（退出码 \(status)）")
                : L("Init script failed (exit code \(status)). Last output:\n\(tail)", zh: "初始化脚本失败（退出码 \(status)），最后的输出：\n\(tail)")
        case let .invalid(s): s
        }
    }

    public var errorDescription: String? { description }
}

/// What a finished command produced.
struct CommandOutput: Sendable {
    var status: Int32
    var stdout: Data
    var stderr: Data
    var timedOut: Bool

    var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    /// stderr, or stdout when stderr is empty, trimmed; for error messages.
    var message: String {
        let e = stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
        return e.isEmpty ? stdoutText.trimmingCharacters(in: .whitespacesAndNewlines) : e
    }
}

/// Runs a process asynchronously with captured (or streamed) output, an optional timeout, stdin data,
/// and cancellation. Pipes are read with non-blocking dispatch sources, so a background child that keeps
/// the pipe open after the main process exits can't hang the caller (we stop reading after `drainGrace`).
enum ProcessRunner {
    struct Options: Sendable {
        var cwd: String?
        /// The complete environment of the child.
        var environment: [String: String]
        var timeout: Duration?
        var input: Data?
        /// Send stderr into the stdout pipe (keeps the order of interleaved output).
        var mergeStderr = false
        /// Called with stdout chunks as they arrive (on a background queue).
        var onOutput: (@Sendable (Data) -> Void)?
        var drainGrace: Duration = .seconds(2)

        init(cwd: String?, environment: [String: String], timeout: Duration?, input: Data? = nil,
             mergeStderr: Bool = false, onOutput: (@Sendable (Data) -> Void)? = nil) {
            self.cwd = cwd; self.environment = environment; self.timeout = timeout; self.input = input
            self.mergeStderr = mergeStderr; self.onOutput = onOutput
        }
    }

    static func run(_ executable: String, _ arguments: [String], _ options: Options) async throws -> CommandOutput {
        let label = ([URL(fileURLWithPath: executable).lastPathComponent] + arguments.prefix(3)).joined(separator: " ")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let cwd = options.cwd { process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true) }
        process.environment = options.environment

        var opened: [Int32] = []
        func closeAll() { for fd in opened { close(fd) }; opened.removeAll() }
        let out: (read: Int32, write: Int32)
        let err: (read: Int32, write: Int32)?
        let inp: (read: Int32, write: Int32)?
        do {
            out = try makePipe(); opened += [out.read, out.write]
            err = options.mergeStderr ? nil : try makePipe()
            if let err { opened += [err.read, err.write] }
            inp = options.input == nil ? nil : try makePipe()
            if let inp { opened += [inp.read, inp.write] }
        } catch {
            closeAll()
            throw GitError.launchFailed(command: label, reason: "\(error)")
        }
        process.standardOutput = FileHandle(fileDescriptor: out.write, closeOnDealloc: false)
        process.standardError = FileHandle(fileDescriptor: (err ?? out).write, closeOnDealloc: false)
        process.standardInput = inp.map { FileHandle(fileDescriptor: $0.read, closeOnDealloc: false) } ?? FileHandle.nullDevice

        let state = RunState(onOutput: options.onOutput)
        process.terminationHandler = { p in state.exited(status: p.terminationStatus, grace: options.drainGrace) }

        do {
            try process.run()
        } catch {
            closeAll()
            throw GitError.launchFailed(command: label, reason: error.localizedDescription)
        }
        // The child has its copies; close ours so EOF arrives when it exits.
        close(out.write)
        if let err { close(err.write) }
        if let inp { close(inp.read) }

        let pid = process.processIdentifier
        state.startReading(fd: out.read, stream: .stdout)
        if let err { state.startReading(fd: err.read, stream: .stderr) } else { state.markEOF(.stderr) }
        if let inp, let data = options.input {
            let fd = inp.write
            DispatchQueue.global(qos: .userInitiated).async {
                _ = fcntl(fd, F_SETNOSIGPIPE, 1)
                data.withUnsafeBytes { buf in
                    var offset = 0
                    while offset < buf.count {
                        let n = write(fd, buf.baseAddress! + offset, buf.count - offset)
                        if n < 0 { if errno == EINTR { continue }; break }
                        offset += n
                    }
                }
                close(fd)
            }
        }
        if let timeout = options.timeout {
            // Weak: a finished run's state (and output) shouldn't live until the timer fires.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval) { [weak state] in
                guard let state, state.markTimedOutIfRunning() else { return }
                kill(pid, SIGTERM)
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak state] in
                    if state?.isRunning == true { kill(pid, SIGKILL) }
                }
            }
        }

        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<CommandOutput, Never>) in
                state.setContinuation(c)
            }
        } onCancel: {
            if state.isRunning { kill(pid, SIGTERM) }
        }
        withExtendedLifetime(process) {}
        if result.timedOut {
            throw GitError.timedOut(command: label, seconds: Int(options.timeout?.timeInterval ?? 0))
        }
        return result
    }

    /// Finds an executable by name on PATH, then in the usual Homebrew and system locations
    /// (apps launched from Finder get a minimal PATH).
    static func findExecutable(_ name: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let extra = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        for dir in path + extra where !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Close-on-exec so processes spawned concurrently don't inherit (and hold open) our pipe ends.
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
        return (fds[0], fds[1])
    }
}

extension Duration {
    var timeInterval: TimeInterval {
        let c = components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }
}

/// Shared state of one running process: collected output, EOF/exit bookkeeping, the continuation.
private final class RunState: Sendable {
    enum Stream { case stdout, stderr }

    private struct State {
        var stdout = Data()
        var stderr = Data()
        var stdoutEOF = false
        var stderrEOF = false
        var status: Int32?
        var timedOut = false
        var continuation: CheckedContinuation<CommandOutput, Never>?
        var finished = false
        var sources: [ReadSource] = []
    }

    private let state = Mutex(State())
    private let onOutput: (@Sendable (Data) -> Void)?

    init(onOutput: (@Sendable (Data) -> Void)?) { self.onOutput = onOutput }

    var isRunning: Bool { state.withLock { $0.status == nil } }

    func markTimedOutIfRunning() -> Bool {
        state.withLock { s in
            guard s.status == nil else { return false }
            s.timedOut = true
            return true
        }
    }

    func startReading(fd: Int32, stream: Stream) {
        let source = ReadSource(fd: fd) { [self] data in
            if stream == .stdout { self.onOutput?(data) }
            self.state.withLock { s in
                if stream == .stdout { s.stdout.append(data) } else { s.stderr.append(data) }
            }
        } onEOF: { [self] in
            self.markEOF(stream)
        }
        state.withLock { $0.sources.append(source) }
        source.start()
    }

    func markEOF(_ stream: Stream) {
        state.withLock { s in
            if stream == .stdout { s.stdoutEOF = true } else { s.stderrEOF = true }
        }
        finishIfDone()
    }

    func exited(status: Int32, grace: Duration) {
        state.withLock { $0.status = status }
        finishIfDone()
        // A background grandchild may hold the pipe open; stop waiting for EOF after a grace period.
        DispatchQueue.global().asyncAfter(deadline: .now() + grace.timeInterval) { [self] in
            let sources = self.state.withLock { $0.sources }
            for s in sources { s.cancel() }
        }
    }

    func setContinuation(_ c: CheckedContinuation<CommandOutput, Never>) {
        state.withLock { $0.continuation = c }
        finishIfDone()
    }

    private func finishIfDone() {
        let ready: (CheckedContinuation<CommandOutput, Never>, CommandOutput)? = state.withLock { s in
            guard !s.finished, let status = s.status, s.stdoutEOF, s.stderrEOF, let c = s.continuation else { return nil }
            s.finished = true
            s.continuation = nil
            s.sources = []
            let output = CommandOutput(status: status, stdout: s.stdout, stderr: s.stderr, timedOut: s.timedOut)
            s.stdout = Data()
            s.stderr = Data()
            return (c, output)
        }
        if let (c, output) = ready { c.resume(returning: output) }
    }
}

/// Non-blocking reader of one pipe end. Owns the fd and closes it when done.
private final class ReadSource: @unchecked Sendable {
    private let fd: Int32
    private let source: DispatchSourceRead
    private let onData: @Sendable (Data) -> Void
    private let onEOF: @Sendable () -> Void
    private let lock = NSLock()
    private var cancelled = false

    init(fd: Int32, onData: @escaping @Sendable (Data) -> Void, onEOF: @escaping @Sendable () -> Void) {
        self.fd = fd
        self.onData = onData
        self.onEOF = onEOF
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: DispatchQueue(label: "rexside.process.read"))
    }

    func start() {
        source.setEventHandler { [self] in self.drain() }
        source.setCancelHandler { [self] in
            close(self.fd)
            self.onEOF()
        }
        source.resume()
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return }
        cancelled = true
        source.cancel()
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                onData(Data(buffer[0..<n]))
                continue
            }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno == EAGAIN { return }
            cancel()   // EOF or error
            return
        }
    }
}
