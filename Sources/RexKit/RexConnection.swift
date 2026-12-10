import Foundation
import RexsideCore

/// An error the server returned for a request (`response.error`).
public struct RexAPIError: Error, Sendable, CustomStringConvertible, Equatable {
    public var code: String
    public var message: String
    public var status: Int
    public var description: String { "\(code): \(message)" }
}

public enum RexConnectionError: Error, Sendable, CustomStringConvertible {
    case notOpen
    case disconnected(String)
    case timeout(String)
    case badWelcome(String)
    /// The request is larger than the server accepts; sending it would close the connection (1009).
    case requestTooLarge(method: String, bytes: Int, limit: Int)

    public var description: String {
        switch self {
        case .notOpen: "not connected to Rex"
        case .disconnected(let why): "lost Rex: \(why)"
        case .timeout(let m): "Rex did not answer \(m)"
        case .badWelcome(let s): "unexpected welcome: \(s)"
        case .requestTooLarge(let m, let bytes, let limit): "\(m) request is \(bytes) bytes, Rex accepts \(limit)"
        }
    }
}

/// The one thing services need from a control connection: calling a method. `RexConnection` is the real
/// one; tests pass a fake to check exactly which calls a service makes.
public protocol RexCalling: Sendable {
    func call(_ method: String, _ payload: JSONValue?, timeout: Duration) async throws -> JSONValue
}

/// A server event as it arrives on the control connection: `{type, payload}` plus its `seq`.
public struct RexEvent: Sendable {
    public var seq: Int
    public var type: String
    public var payload: JSONValue
    /// `client_joined` of a client with a process ID: that process and its parent processes, nearest first,
    /// read as the event arrived (a `rex` command line exits moments later). Empty if it was already gone.
    public var clientProcesses: [Int32]?
}

/// A successful response: the method's result and the `seq` of the last event queued before it ran.
public struct RexResponse: Sendable {
    public var seq: Int
    public var payload: JSONValue
}

/// One control connection (`rex.control.v1`) to a Rex server. Requests may run concurrently; events are
/// delivered in order on `events`, which finishes when the connection ends. Make a new one to reconnect.
public actor RexConnection {
    public static let apiRevision = 31
    /// The oldest revision whose shapes this code reads (program status events, `session.bootstrap`).
    public static let apiMinRevision = 20

    public let socketPath: String
    public nonisolated let events: AsyncStream<RexEvent>
    private let eventSink: AsyncStream<RexEvent>.Continuation

    private var socket: UnixWebSocket?
    private var pending: [String: CheckedContinuation<RexResponse, Error>] = [:]
    private var nextID = 1
    private var ended: String?
    public private(set) var clientID: ClientID?
    public private(set) var negotiatedRevision: Int?
    /// `limits.max_message_bytes` from the welcome (every server allows at least 64 KiB).
    public private(set) var maxMessageBytes = 65536

    public init(socketPath: String) {
        self.socketPath = socketPath
        (events, eventSink) = AsyncStream.makeStream(of: RexEvent.self, bufferingPolicy: .unbounded)
    }

    /// Connects, says hello and waits for the welcome.
    public func open(clientName: String = "rexside", version: String = "0.1") async throws {
        let path = socketPath
        let ws = try await Task.detached { try UnixWebSocket(socketPath: path, target: "/api/control", subprotocol: "rex.control.v1") }.value
        socket = ws
        // Hello: kind "other" so that looking up Rex.app among `app` clients never finds rexside.
        let hello = "{\"type\":\"hello\",\"api_revision\":\(Self.apiRevision),\"api_min_revision\":\(Self.apiMinRevision),"
            + "\"client\":{\"kind\":\"other\",\"platform\":\"macos\",\"name\":\"\(clientName)\",\"version\":\"\(version)\"}}"
        try ws.sendText(hello)

        let (raw, sink) = AsyncStream.makeStream(of: Data.self, bufferingPolicy: .unbounded)
        let reader = Thread {
            while true {
                do { sink.yield(try ws.readMessage()) } catch { break }
            }
            sink.finish()
        }
        reader.name = "rex-control-reader"
        reader.start()

        let first: Data = try await withCheckedThrowingContinuation { cont in
            welcomeWaiter = cont
            Task { await self.pump(raw) }
        }
        let welcome = try JSONValue.parse(first)
        guard welcome["type"]?.string == "welcome", welcome["protocol"]?.string == "rex.control.v1" else {
            ws.close()
            throw RexConnectionError.badWelcome(String(decoding: first.prefix(200), as: UTF8.self))
        }
        clientID = welcome["client"]?["id"]?.string
        negotiatedRevision = welcome["api_revision"]?.int
        if let limit = welcome["limits"]?["max_message_bytes"]?.int, limit >= 65536 { maxMessageBytes = limit }
    }

    private var welcomeWaiter: CheckedContinuation<Data, Error>?

    private func pump(_ raw: AsyncStream<Data>) async {
        for await data in raw {
            if let w = welcomeWaiter {
                welcomeWaiter = nil
                w.resume(returning: data)
                continue
            }
            guard let message = try? JSONValue.parse(data) else { continue }
            switch message["type"]?.string {
            case "response":
                guard let id = message["id"]?.string, let cont = pending.removeValue(forKey: id) else { continue }
                let seq = message["seq"]?.int ?? 0
                if let error = message["error"], !error.isNull {
                    cont.resume(throwing: RexAPIError(code: error["code"]?.string ?? "internal",
                                                      message: error["message"]?.string ?? "",
                                                      status: error["status"]?.int ?? 500))
                } else {
                    cont.resume(returning: RexResponse(seq: seq, payload: message["payload"] ?? .null))
                }
            case "event":
                let inner = message["payload"] ?? .null
                let type = inner["type"]?.string ?? ""
                let payload = inner["payload"] ?? .null
                var processes: [Int32]?
                if type == "client_joined", let pid = payload["client"]?["principal"]?["pid"]?.int, pid > 1, pid <= Int(Int32.max) {
                    processes = ProcessTree.chain(from: Int32(pid))
                }
                eventSink.yield(RexEvent(seq: message["seq"]?.int ?? 0, type: type, payload: payload, clientProcesses: processes))
            default:
                continue // a newer server's message type: skip it
            }
        }
        finish("connection closed")
    }

    private func finish(_ why: String) {
        guard ended == nil else { return }
        ended = why
        socket?.close()
        welcomeWaiter?.resume(throwing: RexConnectionError.disconnected("closed before welcome: \(why)"))
        welcomeWaiter = nil
        let waiting = pending
        pending.removeAll()
        for (_, cont) in waiting { cont.resume(throwing: RexConnectionError.disconnected(why)) }
        eventSink.finish()
    }

    public var isOpen: Bool { socket != nil && ended == nil }

    /// Calls a method and returns its result payload.
    @discardableResult
    public func call(_ method: String, _ payload: JSONValue? = nil, timeout: Duration = .seconds(10)) async throws -> JSONValue {
        try await callWithSeq(method, payload, timeout: timeout).payload
    }

    /// Calls a method and returns the response with its `seq` (to combine with events).
    public func callWithSeq(_ method: String, _ payload: JSONValue? = nil, timeout: Duration = .seconds(10)) async throws -> RexResponse {
        guard let socket, ended == nil else { throw ended.map { RexConnectionError.disconnected($0) } ?? RexConnectionError.notOpen }
        let id = String(nextID)
        nextID += 1
        var request: [String: JSONValue] = ["type": "request", "id": .string(id), "method": .string(method)]
        if let payload { request["payload"] = payload }
        let data = try JSONValue.object(request).serialized()
        // A request over the limit makes the server close the whole connection; fail only this request.
        guard data.count <= maxMessageBytes else {
            throw RexConnectionError.requestTooLarge(method: method, bytes: data.count, limit: maxMessageBytes)
        }
        let text = String(decoding: data, as: UTF8.self)
        return try await withCheckedThrowingContinuation { cont in
            pending[id] = cont
            do {
                try socket.sendText(text)
            } catch {
                pending.removeValue(forKey: id)
                cont.resume(throwing: RexConnectionError.disconnected("\(error)"))
                return
            }
            Task {
                try? await Task.sleep(for: timeout)
                self.expire(id, method: method)
            }
        }
    }

    private func expire(_ id: String, method: String) {
        pending.removeValue(forKey: id)?.resume(throwing: RexConnectionError.timeout(method))
    }

    public func close() {
        finish("closed by rexside")
    }
}

extension RexConnection: RexCalling {}
