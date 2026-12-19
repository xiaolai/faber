#if !FABER_APP_STORE
import Dispatch
import FaberProtocol
import Foundation
import Synchronization

/// Subscribers own their backlog from the moment the control reply is
/// issued. Media connections may arrive later, in any order.
public final class MediaHub: Sendable {
    private struct Stream {
        let generation: UInt64
        let seq: UInt64
        let keyframe: MediaFrame?
    }

    private struct State {
        var streams: [UInt64: Stream] = [:]
        var subscriptions: [String: Subscriber] = [:]
        var listeners: [Data: UnixSocket] = [:]
    }
    private let state = Mutex(State())

    let allowsListeners: Bool
    let logsDirectory: URL?
    public init(allowsListeners: Bool = false, logsDirectory: URL? = nil) {
        self.allowsListeners = allowsListeners
        self.logsDirectory = logsDirectory
    }

    func hasSubscribers(session: String) -> Bool {
        let hash = MediaFrameHeader.sessionHash(session)
        return state.withLock { $0.subscriptions.values.contains { $0.hash == hash } }
    }

    func matches(_ request: PreviewInputRequest) -> Bool {
        state.withLock { state in
            guard let header = state.streams[MediaFrameHeader.sessionHash(request.session)]?.keyframe?.header else { return false }
            return header.generation == request.epoch && header.width == request.width && header.height == request.height
        }
    }

    func hasFrame(session: String, generation: UInt64) -> Bool {
        let hash = MediaFrameHeader.sessionHash(session)
        return state.withLock { $0.streams[hash]?.keyframe?.header.generation == generation }
    }

    public func subscribe(session: String, generation: UInt64, maxFps: Int? = nil) throws -> JSONValue {
        try subscribe(session: session, generation: generation, maxFps: maxFps, peer: nil, dedicated: true)
    }

    func subscribe(session: String, generation: UInt64, maxFps: Int?, peer: Data?, dedicated: Bool) throws -> JSONValue {
        guard !session.isEmpty, maxFps.map({ (1...240).contains($0) }) != false else {
            throw JSONRPCError(code: -32602, message: "Invalid media subscription")
        }
        let hash = MediaFrameHeader.sessionHash(session)
        let token = UUID().uuidString
        return try state.withLock { state in
            // Re-syncing the Workbench refreshes a subscription, without
            // duplicating frames or exhausting the process subscription budget.
            if let peer, !dedicated, let old = state.subscriptions.first(where: {
                $0.value.peer == peer && !$0.value.dedicated && $0.value.hash == hash
            }) {
                state.subscriptions.removeValue(forKey: old.key)?.close()
            }
            guard state.subscriptions.count < 32 else {
                throw JSONRPCError(code: -32000, message: "Too many media subscriptions")
            }
            let generation = max(generation, state.streams[hash]?.generation ?? 0)
            let subscriber = Subscriber(hash: hash, generation: generation, maxFps: maxFps,
                                        peer: peer, dedicated: dedicated, logsDirectory: logsDirectory)
            if !dedicated, let peer, let socket = state.listeners[peer] { _ = subscriber.attach(socket) }
            if let first = state.streams[hash]?.keyframe { subscriber.enqueue(first) }
            state.subscriptions[token] = subscriber
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { [weak self] in
                self?.expireUnused(token)
            }
            let value = Int64(exactly: generation).map(JSONValue.integer) ?? .unsigned(generation)
            return .object(["streamToken": .string(token), "generation": value])
        }
    }

    public func publish(_ frame: MediaFrame) throws {
        let header = frame.header
        guard header.payloadLen == frame.payload.count else { throw WireCodecError.invalidLength }
        state.withLock { state in
            let previous = state.streams[header.sessionHash]
            if let previous, (header.generation, header.seq) <= (previous.generation, previous.seq) { return }
            let decodable = header.codec != .h264AnnexB || header.flags.contains(.keyframe)
            let cached = previous?.generation == header.generation ? previous?.keyframe : nil
            state.streams[header.sessionHash] = Stream(
                generation: header.generation, seq: header.seq, keyframe: decodable ? frame : cached
            )
            for subscriber in state.subscriptions.values where subscriber.hash == header.sessionHash {
                subscriber.enqueue(frame)
            }
        }
    }

    public func end(session: String) {
        let hash = MediaFrameHeader.sessionHash(session)
        state.withLock { state in
            state.streams[hash] = nil
            for (token, subscriber) in state.subscriptions where subscriber.hash == hash {
                state.subscriptions.removeValue(forKey: token)?.close()
            }
        }
    }

    /// A receive-only listener may connect before or after its control RPCs.
    /// Dedicated clients opt in to a single-use ticket for each socket.
    func attachListener(_ socket: UnixSocket, peer: Data) -> Bool {
        state.withLock { state in
            guard state.listeners[peer] == nil,
                  !state.subscriptions.values.contains(where: { $0.peer == peer && $0.dedicated && $0.isPending })
            else { return false }
            state.listeners[peer] = socket
            for subscriber in state.subscriptions.values where subscriber.peer == peer && !subscriber.dedicated {
                _ = subscriber.attach(socket)
            }
            return true
        }
    }

    func detachListener(_ peer: Data) {
        state.withLock { state in
            state.listeners.removeValue(forKey: peer)?.close()
            for (token, sub) in state.subscriptions where sub.peer == peer && !sub.dedicated {
                state.subscriptions.removeValue(forKey: token)?.close()
            }
        }
    }

    func attach(_ socket: UnixSocket, token: String, peer: Data?) throws {
        try state.withLock { state in
            guard let subscriber = state.subscriptions[token], subscriber.dedicated,
                  subscriber.peer == peer, subscriber.attach(socket) else {
                throw POSIXError(.EACCES)
            }
        }
    }

    private func expireUnused(_ token: String) {
        state.withLock { state in
            if state.subscriptions[token]?.isPending == true { state.subscriptions[token] = nil }
        }
    }

    func detach(_ token: String) {
        state.withLock { state in state.subscriptions.removeValue(forKey: token)?.close() }
    }

    func stop() {
        state.withLock { state in
            for subscriber in state.subscriptions.values { subscriber.close() }
            state.subscriptions.removeAll()
            for socket in state.listeners.values { socket.close() }
            state.listeners.removeAll()
            state.streams.removeAll()
        }
    }
}

/// Only the writer touches send(2). Producers append synchronously under a
/// short lock, without accumulating work items that retain dropped frames.
private final class Subscriber: Sendable {
    let hash: UInt64
    let peer: Data?
    let dedicated: Bool
    let logsDirectory: URL?
    private let interval: UInt64
    private struct State {
        var socket: UnixSocket?
        var generation: UInt64
        var ring: [MediaFrame] = []
        var writing = false
        var nextSend: UInt64 = 0
    }
    private let state: Mutex<State>

    init(hash: UInt64, generation: UInt64, maxFps: Int?, peer: Data?, dedicated: Bool, logsDirectory: URL? = nil) {
        self.peer = peer
        self.dedicated = dedicated
        self.hash = hash
        self.logsDirectory = logsDirectory
        state = Mutex(State(generation: generation))
        interval = maxFps.map { 1_000_000_000 / UInt64($0) } ?? 0
    }

    var isPending: Bool { state.withLock { $0.socket == nil } }

    func attach(_ connection: UnixSocket) -> Bool {
        state.withLock { state in
            guard state.socket == nil else { return false }
            state.socket = connection
            scheduleIfNeeded(&state)
            return true
        }
    }

    func enqueue(_ frame: MediaFrame) {
        state.withLock { state in
            guard frame.header.generation >= state.generation else { return }
            if frame.header.generation > state.generation {
                state.generation = frame.header.generation
                state.ring.removeAll()
            }
            if state.ring.count == 2 { state.ring.removeFirst() }
            state.ring.append(frame)
            scheduleIfNeeded(&state)
        }
    }

    func close() {
        state.withLock { state in
            if dedicated { state.socket?.close() }
            state.socket = nil
            state.ring.removeAll()
        }
    }

    private func scheduleIfNeeded(_ state: inout State) {
        guard !state.writing, state.socket != nil, !state.ring.isEmpty else { return }
        state.writing = true
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: DispatchTime(uptimeNanoseconds: max(state.nextSend, DispatchTime.now().uptimeNanoseconds))
        ) { [weak self] in self?.writeNext() }
    }

    private func writeNext() {
        let next = state.withLock { state -> (UnixSocket, MediaFrame)? in
            guard let socket = state.socket, !state.ring.isEmpty else { return nil }
            state.nextSend = DispatchTime.now().uptimeNanoseconds + interval
            return (socket, state.ring.removeFirst())
        }
        guard let (socket, frame) = next else { return }
        do {
            try socket.writeFrame(frame)
        } catch {
            socket.close()
            let logsDir = self.logsDirectory
            let message = "Media socket frame write failed: \(error.localizedDescription)"
            DispatchQueue.global(qos: .background).async {
                FaberErrorLog.log(
                    level: .warn,
                    source: .daemon,
                    component: "media.socket",
                    message: message,
                    directory: logsDir
                )
            }
            return
        }
        state.withLock { state in
            state.writing = false
            scheduleIfNeeded(&state)
        }
    }
}
#endif
