import Darwin
import FaberProtocol
import Foundation

/// A connected stream has a single reader and a single writer. Anyone may
/// interrupt them with shutdown, but the descriptor cannot be recycled until
/// the last in-flight operation releases this object.
final class UnixSocket: Sendable {
    let fd: Int32

    init(descriptor: Int32, timeout: TimeInterval) throws {
        guard descriptor >= 0 else { throw Self.failure() }
        fd = descriptor
        var enabled: Int32 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))) == 0
        else { throw Self.failure() }
        try setTimeout(timeout)
    }

    deinit { Darwin.close(fd) }

    /// Observe a closed receive-only channel without consuming input or blocking accept.
    var hasReachedEOF: Bool {
        var byte: UInt8 = 0
        let result = Darwin.recv(fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
        return result == 0 || (result < 0 && (errno == ECONNRESET || errno == ENOTCONN))
    }

    func close() { Darwin.shutdown(fd, SHUT_RDWR) }

    func setTimeout(_ seconds: TimeInterval) throws {
        guard seconds.isFinite, (0...86_400).contains(seconds) else { throw POSIXError(.EINVAL) }
        var value = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
        let size = socklen_t(MemoryLayout<timeval>.size)
        guard setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &value, size) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &value, size) == 0 else { throw Self.failure() }
    }

    static func connect(to url: URL, timeout: TimeInterval = 10) throws -> UnixSocket {
        let stream = try UnixSocket(descriptor: socket(AF_UNIX, SOCK_STREAM, 0), timeout: timeout)
        try withAddress(url) { address, size in
            guard Darwin.connect(stream.fd, address, size) == 0 else { throw failure() }
        }
        try stream.verifyPeer(uid: geteuid())
        return stream
    }

    func verifyPeer(uid: uid_t) throws {
        var user: uid_t = 0
        var group: gid_t = 0
        guard getpeereid(fd, &user, &group) == 0, user == uid else { throw POSIXError(.EACCES) }
    }

    #if !FABER_APP_STORE
    /// Across two connections the kernel audit token identifies the same
    /// process lifetime, even if the OS later reuses its numeric PID.
    func peerIdentity() throws -> Data {
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout.size(ofValue: token))
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
              size == MemoryLayout.size(ofValue: token) else { throw POSIXError(.EACCES) }
        return withUnsafeBytes(of: token) { Data($0) }
    }

    // A Workbench connection can carry several sessions. Serialize complete
    // header-payload pairs only on that connection, never under the hub lock.
    private let frameLock = NSLock()
    func writeFrame(_ frame: MediaFrame) throws {
        try frameLock.withLock {
            try write(frame.header.encoded())
            try write(frame.payload)
        }
    }
    #endif

    func write(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = Darwin.send(fd, bytes.baseAddress! + sent, bytes.count - sent, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw n == 0 ? POSIXError(.EPIPE) : Self.failure() }
                sent += n
            }
        }
    }

    func readExactly(_ count: Int) throws -> Data {
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { bytes in
            var received = 0
            while received < count {
                let n = Darwin.recv(fd, bytes.baseAddress! + received, count - received, 0)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw n == 0 ? POSIXError(.ECONNRESET) : Self.failure() }
                received += n
            }
        }
        return data
    }

    func readControlFrame() throws -> Data {
        let prefix = try readExactly(JSONRPCCodec.headerSize)
        let count = try JSONRPCCodec.payloadLength(from: prefix)
        return try prefix + readExactly(count)
    }

    func readRPC() throws -> JSONRPCMessage {
        try JSONRPCCodec.decode(readControlFrame())
    }

    func readFrame() throws -> MediaFrame {
        let header = try MediaFrameHeader.decode(readExactly(MediaFrameHeader.byteCount))
        return MediaFrame(header: header, payload: try readExactly(Int(header.payloadLen)))
    }

    /// Dedicated streams begin with exactly 36 ASCII bytes from media.subscribe.
    /// It is server-to-client FBM1 only after this one-use UUID.
    func sendToken(_ token: String) throws {
        guard token.utf8.count == 36, UUID(uuidString: token) != nil else { throw POSIXError(.EINVAL) }
        try write(Data(token.utf8))
    }

    static func failure() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    static func withAddress(_ url: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> Void) throws {
        guard url.isFileURL, !url.path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let path = url.path.utf8CString
        try withUnsafeMutableBytes(of: &address.sun_path) { bytes in
            guard path.count <= bytes.count else { throw POSIXError(.ENAMETOOLONG) }
            path.withUnsafeBytes { bytes.copyMemory(from: $0) }
        }
        try withUnsafePointer(to: address) { pointer in
            try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                try body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }
}
