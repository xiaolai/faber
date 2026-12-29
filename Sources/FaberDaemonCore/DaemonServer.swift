import Darwin
import Dispatch
import FaberProtocol
import Foundation

/// Each control stream is ordered independently. A client that stalls during
/// framing or media delivery cannot hold the accept loop or another client.
public final class DaemonServer: @unchecked Sendable {
    public typealias Handler = @Sendable (String, JSONValue?) throws -> JSONValue

    private let controlURL: URL
    private let mediaURL: URL
    private let mediaHub: MediaHub
    /// Present only during a client callback, never supplied by the request.
    @TaskLocal static var requestPeer: Data?
    /// Request/correlation ID attached to RPC error envelopes and daemon error logs.
    @TaskLocal static var currentRequestId: String?
    private let handler: Handler
    // All lifecycle state, including both listeners, is protected by this lock.
    private let lock = NSLock()
    private var owner: Int32 = -1
    private var listeners: [Listener] = []
    private enum Binding {
        case ticket(String)
        case listener(Data)
    }
    private struct Client {
        let socket: UnixSocket
        let isMedia: Bool
        var stream: (binding: Binding, monitor: DispatchSourceRead)?

        func close() {
            stream?.monitor.cancel()
            socket.close()
        }
    }
    private var clients: [ObjectIdentifier: Client] = [:]

    public init(controlURL: URL, mediaURL: URL, mediaHub: MediaHub = MediaHub(),
                handler: @escaping Handler) {
        self.controlURL = controlURL
        self.mediaURL = mediaURL
        self.mediaHub = mediaHub
        self.handler = handler
    }

    deinit { stop() }

    public func start() throws { try start(onAcquire: {}) }

    func start(onAcquire: () throws -> Void) throws {
        try lock.withLock {
            guard owner == -1 else { return }
            let directory = controlURL.deletingLastPathComponent()
            guard mediaURL.deletingLastPathComponent() == directory, mediaURL != controlURL else {
                throw POSIXError(.EINVAL)
            }
            owner = try Self.lockDirectory(directory)
            do {
                for url in [controlURL, mediaURL] {
                    let listener = try Listener(url: url)
                    listeners.append(listener)
                }
                try onAcquire()
                for listener in listeners {
                    listener.listen { [weak self] socket in self?.accept(socket) }
                }
            } catch {
                stopLocked()
                throw error
            }
        }
    }

    public func stop() { lock.withLock { stopLocked() } }

    private func stopLocked() {
        guard owner >= 0 else { return }
        for listener in listeners { listener.stop() }
        listeners.removeAll()
        for client in clients.values { client.close() }
        clients.removeAll()
        mediaHub.stop()
        Darwin.close(owner)
        owner = -1
    }

    private static func lockDirectory(_ url: URL) throws -> Int32 {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else { throw POSIXError(.EACCES) }
        let path = url.appendingPathComponent("sockets.lock").path
        let fd = open(path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw UnixSocket.failure() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EADDRINUSE)
        }
        return fd
    }

    private func accept(_ listener: UnixSocket) {
        lock.withLock {
            guard let current = listeners.first(where: { $0.socket === listener }) else { return }
            let fd = Darwin.accept(listener.fd, nil, nil)
            guard fd >= 0 else { return }
            do {
                let peer = try UnixSocket(descriptor: fd, timeout: 30)
                try peer.verifyPeer(uid: geteuid())
                let isMedia = current.url == mediaURL
                let count = clients.values.lazy.filter { $0.isMedia == isMedia }.count
                guard fcntl(fd, F_SETFL, 0) == 0, count < (isMedia ? 32 : 16) else { return }
                let identity = mediaHub.allowsListeners ? try peer.peerIdentity() : nil
                let key = ObjectIdentifier(peer)
                clients[key] = Client(socket: peer, isMedia: isMedia)
                if isMedia, let identity, mediaHub.attachListener(peer, peer: identity) {
                    monitor(peer, binding: .listener(identity))
                    return
                }
                DispatchQueue.global(qos: isMedia ? .utility : .userInitiated).async { [weak self, handler] in
                    if isMedia {
                        if let bytes = try? peer.readExactly(36),
                           self?.attach(peer, token: String(decoding: bytes, as: UTF8.self), identity: identity) == true { return }
                    } else {
                        try? Self.$requestPeer.withValue(identity) {
                            try Self.serveControl(peer, handler: handler)
                        }
                    }
                    self?.remove(key)
                }
            } catch {
                // The descriptor is owned by UnixSocket. A failed peer
                // credential check must close it before any bytes are read.
            }
        }
    }

    private func remove(_ key: ObjectIdentifier) {
        lock.withLock {
            guard let client = clients.removeValue(forKey: key) else { return }
            switch client.stream?.binding {
            case .ticket(let token): mediaHub.detach(token)
            case .listener(let identity): mediaHub.detachListener(identity, socket: client.socket)
            case nil: break
            }
            client.close()
        }
    }

    private func attach(_ peer: UnixSocket, token: String, identity: Data?) -> Bool {
        lock.withLock {
            guard clients[ObjectIdentifier(peer)] != nil,
                  (try? mediaHub.attach(peer, token: token, peer: identity)) != nil else { return false }
            monitor(peer, binding: .ticket(token))
            return true
        }
    }

    /// Called under the lifecycle lock. Monitor EOF and unexpected client
    /// input without parking a worker per idle stream.
    private func monitor(_ peer: UnixSocket, binding: Binding) {
        let key = ObjectIdentifier(peer)
        let source = DispatchSource.makeReadSource(fileDescriptor: peer.fd, queue: .global())
        source.setEventHandler { [weak self] in self?.remove(key) }
        source.setCancelHandler { [peer] in peer.close() }
        clients[key]?.stream = (binding, source)
        source.resume()
    }

    private static func serveControl(_ peer: UnixSocket, handler: Handler) throws {
        while true {
            let frame = try peer.readControlFrame()
            let reply: JSONRPCMessage?
            do {
                reply = response(to: try JSONRPCCodec.decode(frame), handler: handler)
            } catch is DecodingError {
                reply = .error(id: .null, error: .init(code: -32700, message: "Parse error"))
            } catch WireCodecError.invalidRPC {
                reply = recoverInvalidRequest(frame, handler: handler)
            }
            if let reply { try peer.write(JSONRPCCodec.encode(reply)) }
        }
    }

    /// The shared codec rejects an entire malformed batch before dispatch.
    /// JSON-RPC still requires one reply per invalid member and per valid
    /// non-notification. A nested batch is itself an invalid member.
    private static func recoverInvalidRequest(_ frame: Data, handler: Handler) -> JSONRPCMessage? {
        let body = frame.dropFirst(JSONRPCCodec.headerSize)
        guard !body.contains(0), String(validating: body, as: UTF8.self) != nil,
              let json = try? JSONDecoder().decode(JSONValue.self, from: body) else {
            return .error(id: .null, error: .init(code: -32700, message: "Parse error"))
        }
        let invalid = JSONRPCMessage.error(id: .null, error: .init(code: -32600, message: "Invalid Request"))
        guard case .array(let batch) = json, !batch.isEmpty else { return invalid }
        let replies = batch.compactMap { item -> JSONRPCMessage? in
            guard case .object = item, let request = try? item.decode(JSONRPCMessage.self),
                  case .request = request else { return invalid }
            return response(to: request, handler: handler)
        }
        return replies.isEmpty ? nil : .batch(replies)
    }

    private static func response(to request: JSONRPCMessage, handler: Handler) -> JSONRPCMessage? {
        switch request {
        case .batch(let messages):
            let replies = messages.compactMap { response(to: $0, handler: handler) }
            return replies.isEmpty ? nil : .batch(replies)
        case .request(let id, let method, let params):
            let reqId = Self.requestIdString(from: id) ?? UUID().uuidString
            let error: JSONRPCError
            do {
                let value = try Self.$currentRequestId.withValue(reqId) {
                    try handler(method, params)
                }
                return id.map { .result(id: $0, value: value) }
            } catch let rpc as JSONRPCError {
                error = Self.attachingRequestId(reqId, to: rpc)
            } catch let failure as AgentFailure {
                error = .init(
                    code: -32001,
                    message: failure.code.rawValue,
                    data: Self.attachingRequestId(reqId, toData: try? .init(encoding: failure))
                )
            } catch is DecodingError {
                error = Self.attachingRequestId(reqId, to: .init(code: -32602, message: "Invalid params"))
            } catch {
                return id.map {
                    .error(id: $0, error: Self.attachingRequestId(reqId, to: .init(code: -32603, message: "Internal error")))
                }
            }
            return id.map { .error(id: $0, error: error) }
        case .result, .error:
            return .error(id: .null, error: .init(code: -32600, message: "Invalid Request"))
        }
    }
    private static func requestIdString(from id: JSONValue?) -> String? {
        guard let id else { return nil }
        switch id {
        case .string(let s): return s.isEmpty ? nil : s
        case .integer(let i): return String(i)
        case .unsigned(let u): return String(u)
        case .number(let n): return String(n)
        default: return nil
        }
    }

    private static func attachingRequestId(_ requestId: String, to error: JSONRPCError) -> JSONRPCError {
        JSONRPCError(code: error.code, message: error.message, data: attachingRequestId(requestId, toData: error.data))
    }

    private static func attachingRequestId(_ requestId: String, toData data: JSONValue?) -> JSONValue {
        if case .object(var obj) = data {
            if obj["requestId"] == nil {
                obj["requestId"] = .string(requestId)
            }
            if obj["correlationId"] == nil {
                obj["correlationId"] = .string(requestId)
            }
            return .object(obj)
        }
        var obj: [String: JSONValue] = [
            "requestId": .string(requestId),
            "correlationId": .string(requestId),
        ]
        if let data {
            obj["detail"] = data
        }
        return .object(obj)
    }
}

private final class Listener {
    let socket: UnixSocket
    let url: URL
    private let inode: ino_t
    private var source: DispatchSourceRead?

    init(url: URL) throws {
        self.url = url
        let parent = url.deletingLastPathComponent()
        var parentInfo = stat()
        guard lstat(parent.path, &parentInfo) == 0,
              parentInfo.st_mode & S_IFMT == S_IFDIR,
              parentInfo.st_uid == geteuid(),
              parentInfo.st_mode & 0o077 == 0 else {
            throw POSIXError(.EACCES)
        }
        let socket = try UnixSocket(descriptor: Darwin.socket(AF_UNIX, SOCK_STREAM, 0), timeout: 0)
        self.socket = socket
        var info = stat()
        if lstat(url.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else { throw POSIXError(.EEXIST) }
            // Never replace a live socket, including an owner predating our lock.
            do {
                _ = try UnixSocket.connect(to: url, timeout: 1)
                throw POSIXError(.EADDRINUSE)
            } catch let error as POSIXError where error.code == .ECONNREFUSED {
                guard unlink(url.path) == 0 else { throw UnixSocket.failure() }
            }
        }
        // Parent directory is verified 0o700 and owned by geteuid(), eliminating any external
        // traversal window between bind() and chmod() without mutating process-global umask.
        try UnixSocket.withAddress(url) { address, size in
            guard Darwin.bind(socket.fd, address, size) == 0 else { throw UnixSocket.failure() }
        }
        guard lstat(url.path, &info) == 0 else { throw UnixSocket.failure() }
        inode = info.st_ino
        guard chmod(url.path, 0o600) == 0,
              lstat(url.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFSOCK,
              info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0,
              fcntl(socket.fd, F_SETFL, O_NONBLOCK) == 0,
              Darwin.listen(socket.fd, 32) == 0 else {
            let error = UnixSocket.failure()
            unlink(url.path)
            throw error
        }
    }

    func listen(_ accept: @escaping @Sendable (UnixSocket) -> Void) {
        let source = DispatchSource.makeReadSource(fileDescriptor: socket.fd, queue: .global())
        source.setEventHandler { [socket] in accept(socket) }
        // Keep the fd alive until Dispatch has deregistered it from kqueue.
        source.setCancelHandler { [socket] in socket.close() }
        self.source = source
        source.resume()
    }

    func stop() {
        source?.cancel()
        var info = stat()
        if lstat(url.path, &info) == 0, info.st_ino == inode, info.st_mode & S_IFMT == S_IFSOCK {
            unlink(url.path)
        }
    }
}
