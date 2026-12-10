import Foundation
import Darwin

/// The little of WebSocket (RFC 6455) that Rex's local socket needs: a client over a Unix stream socket,
/// whole text messages, masked client frames, ping/pong, no compression. Network.framework can't open a
/// WebSocket on a `.unix` endpoint with a request path, so this is hand-rolled (see docs/decisions.md).
///
/// One thread reads (`readMessage`), any thread writes (`sendText`); writes are serialized by a lock.
public final class UnixWebSocket: @unchecked Sendable {
    public enum Failure: Error, CustomStringConvertible {
        case socket(String, Int32)
        case pathTooLong(String)
        case handshake(String)
        case closed(code: UInt16?, reason: String)
        case protocolError(String)

        public var description: String {
            switch self {
            case .socket(let what, let e): "\(what): \(String(cString: strerror(e)))"
            case .pathTooLong(let p): "socket path too long (\(p.utf8.count) bytes): \(p)"
            case .handshake(let s): "handshake failed: \(s)"
            case .closed(let code, let reason): "closed \(code.map(String.init) ?? "-") \(reason)"
            case .protocolError(let s): "protocol error: \(s)"
            }
        }
    }

    private let fd: Int32
    private let writeLock = NSLock()
    private var closed = false
    private var buffer: [UInt8] = []
    private var bufferStart = 0
    /// Largest message we accept; Rex's limit is 1 MiB.
    private let maxMessage = 64 << 20

    /// Connects to `socketPath` and upgrades `target` to a WebSocket speaking `subprotocol`.
    ///
    /// The error paths below don't close `fd`: every stored property is set by then, so a throw still runs
    /// `deinit`, which closes it. Closing it here too closed it twice, and the second close could hit
    /// whatever file another thread had opened under the same number meanwhile (seen as "Bad file
    /// descriptor" elsewhere; in the app, on every failed reconnect while Rex's server was down).
    public init(socketPath: String, target: String, subprotocol: String) throws {
        fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.socket("socket", errno) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < capacity else { throw Failure.pathTooLong(socketPath) }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else { throw Failure.socket("connect \(socketPath)", errno) }

        // Bound the handshake so a wedged server can't hang us.
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        try handshake(target: target, subprotocol: subprotocol)
        var none = timeval(tv_sec: 0, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
    }

    /// The only place `fd` is closed (also when `init` throws).
    deinit { if fd >= 0 { Darwin.close(fd) } }

    private func handshake(target: String, subprotocol: String) throws {
        var keyBytes = [UInt8](repeating: 0, count: 16)
        arc4random_buf(&keyBytes, 16)
        let key = Data(keyBytes).base64EncodedString()
        let request = "GET \(target) HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: \(subprotocol)\r\n\r\n"
        try writeAll(Array(request.utf8))
        // Read the response head up to the blank line; anything after it is frames.
        var head: [UInt8] = []
        while true {
            let b = try readBytes(1)
            head.append(b[0])
            if head.count >= 4, head.suffix(4) == [13, 10, 13, 10] { break }
            if head.count > 16384 { throw Failure.handshake("response head too long") }
        }
        let text = String(decoding: head, as: UTF8.self)
        let status = text.split(separator: "\r\n").first.map(String.init) ?? ""
        guard status.split(separator: " ").dropFirst().first == "101" else { throw Failure.handshake(status) }
    }

    // MARK: Reading

    /// Blocks until the next whole text or binary message. Answers pings. Throws when the connection ends.
    public func readMessage() throws -> Data {
        var message: [UInt8] = []
        var inMessage = false
        while true {
            let h = try readBytes(2)
            let fin = h[0] & 0x80 != 0
            let opcode = h[0] & 0x0F
            let masked = h[1] & 0x80 != 0
            var len = UInt64(h[1] & 0x7F)
            if len == 126 {
                let b = try readBytes(2); len = UInt64(b[0]) << 8 | UInt64(b[1])
            } else if len == 127 {
                let b = try readBytes(8); len = b.reduce(0) { $0 << 8 | UInt64($1) }
            }
            guard len <= UInt64(maxMessage) else { throw Failure.protocolError("frame too large: \(len)") }
            let mask = masked ? try readBytes(4) : []
            var payload = try readBytes(Int(len))
            if masked { for i in payload.indices { payload[i] ^= mask[i % 4] } }

            switch opcode {
            case 0x0: // continuation
                guard inMessage else { throw Failure.protocolError("unexpected continuation") }
                message += payload
                guard message.count <= maxMessage else { throw Failure.protocolError("message too large") }
                if fin { return Data(message) }
            case 0x1, 0x2:
                if fin { return Data(payload) }
                message = payload; inMessage = true
            case 0x8:
                var code: UInt16?
                var reason = ""
                if payload.count >= 2 {
                    code = UInt16(payload[0]) << 8 | UInt16(payload[1])
                    reason = String(decoding: payload.dropFirst(2), as: UTF8.self)
                }
                try? sendFrame(opcode: 0x8, payload: payload.count >= 2 ? Array(payload.prefix(2)) : [])
                close()
                throw Failure.closed(code: code, reason: reason)
            case 0x9:
                try sendFrame(opcode: 0xA, payload: payload)
            case 0xA:
                break
            default:
                throw Failure.protocolError("opcode \(opcode)")
            }
        }
    }

    private func readBytes(_ n: Int) throws -> [UInt8] {
        while buffer.count - bufferStart < n {
            if bufferStart > 0 && bufferStart == buffer.count { buffer.removeAll(keepingCapacity: true); bufferStart = 0 }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let got = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, 65536) }
            if got < 0 {
                if errno == EINTR { continue }
                throw Failure.socket("read", errno)
            }
            if got == 0 { throw Failure.closed(code: nil, reason: "eof") }
            buffer += chunk.prefix(got)
        }
        let out = Array(buffer[bufferStart..<bufferStart + n])
        bufferStart += n
        if bufferStart > 1 << 20 { buffer.removeFirst(bufferStart); bufferStart = 0 }
        return out
    }

    // MARK: Writing

    public func sendText(_ text: String) throws {
        try sendFrame(opcode: 0x1, payload: Array(text.utf8))
    }

    public func sendPing() throws {
        try sendFrame(opcode: 0x9, payload: [])
    }

    private func sendFrame(opcode: UInt8, payload: [UInt8]) throws {
        var frame: [UInt8] = [0x80 | opcode]
        let n = payload.count
        if n < 126 {
            frame.append(0x80 | UInt8(n))
        } else if n < 65536 {
            frame.append(0x80 | 126)
            frame += [UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF)]
        } else {
            frame.append(0x80 | 127)
            for shift in stride(from: 56, through: 0, by: -8) { frame.append(UInt8(UInt64(n) >> UInt64(shift) & 0xFF)) }
        }
        var mask = [UInt8](repeating: 0, count: 4)
        arc4random_buf(&mask, 4)
        frame += mask
        frame.reserveCapacity(frame.count + n)
        for (i, b) in payload.enumerated() { frame.append(b ^ mask[i % 4]) }
        writeLock.lock()
        defer { writeLock.unlock() }
        guard !closed else { throw Failure.closed(code: nil, reason: "closed locally") }
        try writeAll(frame)
    }

    private func writeAll(_ bytes: [UInt8]) throws {
        var off = 0
        while off < bytes.count {
            let w = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + off, bytes.count - off) }
            if w < 0 {
                if errno == EINTR { continue }
                throw Failure.socket("write", errno)
            }
            off += w
        }
    }

    /// Sends a close frame (best effort) and shuts the socket, which ends a blocked reader.
    public func close() {
        writeLock.lock()
        if closed { writeLock.unlock(); return }
        let frame: [UInt8] = [0x88, 0x82, 0, 0, 0, 0, 0x03, 0xE8] // close 1000, zero mask
        _ = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, frame.count) }
        closed = true
        Darwin.shutdown(fd, SHUT_RDWR)
        writeLock.unlock()
    }
}
