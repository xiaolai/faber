import CryptoKit
import Dispatch
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation
import Synchronization

/// Subscribers own their backlog from the moment the control reply is
/// issued. Media connections may arrive later, in any order.
public final class MediaHub: Sendable {
    public static let shmFrameThresholdBytes = ReviewShmChannel.defaultThresholdBytes

    private struct Stream {
        let generation: UInt64
        let seq: UInt64
        let keyframe: MediaFrame?
        let shmRef: ReviewShmFrameRef?
    }

    private struct State {
        var overlays: [String: FrozenConsole] = [:]
        var streams: [UInt64: Stream] = [:]
        var subscriptions: [String: Subscriber] = [:]
        var expiryTimers: [String: DispatchWorkItem] = [:]
        var listeners: [Data: UnixSocket] = [:]
        var shmFramesSent: UInt64 = 0
        var shmBytesAvoidedOnSocket: UInt64 = 0
        var socketFallbackFrames: UInt64 = 0
        var pruneInFlight = false
        var prunePending = false
        var prunePendingMaxBytes: UInt64?
        var pruneExecutions = 0

        mutating func cancelExpiry(_ token: String) {
            expiryTimers.removeValue(forKey: token)?.cancel()
        }

        mutating func removeListener(_ peer: Data) {
            listeners.removeValue(forKey: peer)?.close()
            for (token, sub) in subscriptions where sub.peer == peer && !sub.dedicated {
                cancelExpiry(token)
                subscriptions.removeValue(forKey: token)?.close()
            }
        }
    }
    private let state = Mutex(State())

    /// Exposed for unit tests to verify coalesced background prune execution counts.
    var shmPruneExecutionCount: Int {
        state.withLock { $0.pruneExecutions }
    }

    /// Exposed for unit tests to verify pending expiry timers are cancelled on detach/attach/stop.
    var pendingExpiryTimerCount: Int {
        state.withLock { $0.expiryTimers.count }
    }

    let allowsListeners: Bool
    let logsDirectory: URL?
    public let shmChannel: ReviewShmChannel?
    public init(
        allowsListeners: Bool = false,
        logsDirectory: URL? = nil,
        shmChannel: ReviewShmChannel? = nil
    ) {
        self.allowsListeners = allowsListeners
        self.logsDirectory = logsDirectory
        self.shmChannel = shmChannel
    }

    public var shmTelemetry: ShmTelemetrySnapshot {
        state.withLock {
            ShmTelemetrySnapshot(
                shmFramesSent: $0.shmFramesSent,
                shmBytesAvoidedOnSocket: $0.shmBytesAvoidedOnSocket,
                socketFallbackFrames: $0.socketFallbackFrames
            )
        }
    }

    private static func makeShmDescriptorFrame(from frame: MediaFrame, ref: ReviewShmFrameRef) -> MediaFrame? {
        guard frame.payload.count > Fbc2FrameCodec.headerBytes,
              ref.viewEpoch == frame.header.generation,
              ref.fenceValue == frame.header.seq,
              ref.payloadLength == UInt64(frame.payload.count) else { return nil }
        guard let fbc2 = try? Fbc2FrameCodec.encode(
            sha256Bytes: ref.sha256Bytes,
            viewEpoch: ref.viewEpoch,
            seekEpoch: ref.seekEpoch,
            payloadLength: ref.payloadLength,
            flags: UInt16(frame.header.flags.rawValue)
        ) else { return nil }
        guard let descHeader = try? MediaFrameHeader(
            codec: frame.header.codec,
            captureKind: frame.header.captureKind,
            flags: frame.header.flags.union(.shmRef),
            sessionHash: frame.header.sessionHash,
            generation: frame.header.generation,
            seq: frame.header.seq,
            ptsNs: frame.header.ptsNs,
            width: frame.header.width,
            height: frame.header.height,
            payloadLen: UInt32(fbc2.count)
        ) else { return nil }
        return MediaFrame(header: descHeader, payload: fbc2)
    }

    private static func enqueueResolved(
        _ subscriber: Subscriber,
        inlineFrame: MediaFrame,
        shmRef: ReviewShmFrameRef?,
        descriptorFrame: MediaFrame?,
        state: inout State
    ) {
        if subscriber.shmCapable,
           let descriptor = descriptorFrame ?? shmRef.flatMap({ ref -> MediaFrame? in
               guard ref.viewEpoch == inlineFrame.header.generation,
                     ref.fenceValue == inlineFrame.header.seq else { return nil }
               return makeShmDescriptorFrame(from: inlineFrame, ref: ref)
           }) {
            if subscriber.enqueue(descriptor) {
                state.shmFramesSent &+= 1
                if inlineFrame.payload.count > descriptor.payload.count {
                    state.shmBytesAvoidedOnSocket &+= UInt64(inlineFrame.payload.count - descriptor.payload.count)
                }
            }
        } else {
            if subscriber.enqueue(inlineFrame) {
                state.socketFallbackFrames &+= 1
            }
        }
    }

    public func shmFrameRef(session: String, generation: UInt64) -> ReviewShmFrameRef? {
        let hash = MediaFrameHeader.sessionHash(session)
        return state.withLock { state in
            guard let ref = state.streams[hash]?.shmRef, ref.viewEpoch == generation else {
                return nil
            }
            return ref
        }
    }

    public func readShmFrame(session: String, generation: UInt64) throws -> Data? {
        guard let channel = shmChannel, let ref = shmFrameRef(session: session, generation: generation) else {
            return nil
        }
        return try channel.readFullFrame(ref: ref, verifyDigest: true)
    }

    func hasSubscribers(session: String) -> Bool {
        let hash = MediaFrameHeader.sessionHash(session)
        return state.withLock { $0.subscriptions.values.contains { $0.hash == hash } }
    }

    /// A read-only projection must never retire an overlay on a racing epoch change.
    func consoleSummary(_ session: Session) -> JSONValue {
        state.withLock { state in
            let id = session.session
            let stream = state.streams[MediaFrameHeader.sessionHash(id)]
            let frozen = state.overlays[id]?.frame.header
            let active = frozen?.generation == session.epoch
            let live = stream?.generation == session.epoch
            var row: [String: JSONValue] = [
                "session": .string(id), "epoch": .unsigned(session.epoch),
                "platform": .string(session.platform.rawValue), "target": .string(session.targetId),
                "status": .string(session.status), "frozen": .bool(active),
                "frameAvailable": .bool(live && stream?.keyframe != nil),
                "verified": .bool(false)
            ]
            if live { row["liveSeq"] = stream.map { .unsigned($0.seq) } }
            if active { row["frozenSeq"] = frozen.map { .unsigned($0.seq) } }
            if live, let shmRef = stream?.shmRef {
                row["shmBacked"] = .bool(true)
                row["shmSha256"] = .string(shmRef.sha256Hex)
                row["shmPayloadBytes"] = .unsigned(shmRef.payloadLength)
            }
            return .object(row)
        }
    }

    func consoleFrame(_ id: String, epoch: UInt64) -> MediaFrame? {
        state.withLock { state in
            guard let stream = state.streams[MediaFrameHeader.sessionHash(id)],
                  stream.generation == epoch, let frame = stream.keyframe,
                  frame.header.seq == stream.seq, frame.header.generation == epoch,
                  frame.header.codec != .h264AnnexB else { return nil }
            return frame
        }
    }

    func overlay(_ id: String, epoch: UInt64) -> FrozenConsole? {
        state.withLock { state in
            guard let existing = state.overlays[id] else { return nil }
            if existing.frame.header.generation < epoch {
                state.overlays[id] = nil
                return nil
            }
            return existing.frame.header.generation == epoch ? existing : nil
        }
    }

    func show(_ overlay: FrozenConsole?, session: String) {
        state.withLock { $0.overlays[session] = overlay }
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

    public func subscribe(session: String, generation: UInt64, maxFps: Int? = nil,
                          shmCapable: Bool = false) throws -> JSONValue {
        try subscribe(session: session, generation: generation, maxFps: maxFps,
                      peer: nil, dedicated: true, shmCapable: shmCapable)
    }

    func subscribe(session: String, generation: UInt64, maxFps: Int?, peer: Data?, dedicated: Bool,
                   shmCapable: Bool = false) throws -> JSONValue {
        let hash = MediaFrameHeader.sessionHash(session)
        let token = UUID().uuidString
        return try state.withLock { state in
            // A control RPC can reach us before either the new listener or the
            // old socket's EOF callback. Never bind a new stream to that socket.
            if !dedicated, let peer, state.listeners[peer]?.hasReachedEOF == true {
                state.removeListener(peer)
            }
            // Re-syncing the Workbench refreshes a subscription, without
            // duplicating frames or exhausting the process subscription budget.
            let old = state.subscriptions.first {
                $0.value.peer == peer && !$0.value.dedicated && $0.value.hash == hash
            }
            switch faber_stream_subscribe_v1(!session.isEmpty, Int64(maxFps ?? 1), peer != nil,
                                              dedicated, old != nil, state.subscriptions.count) {
            case 1: break
            case 2:
                if let old {
                    state.cancelExpiry(old.key)
                    state.subscriptions.removeValue(forKey: old.key)?.close()
                }
            case 3: throw JSONRPCError(code: -32000, message: "Too many media subscriptions")
            default: throw JSONRPCError(code: -32602, message: "Invalid media subscription")
            }
            let generation = max(generation, state.streams[hash]?.generation ?? 0)
            let subscriber = Subscriber(hash: hash, generation: generation, maxFps: maxFps,
                                        peer: peer, dedicated: dedicated,
                                        shmCapable: shmCapable, logsDirectory: logsDirectory)
            let attachedImmediately = !dedicated && peer.flatMap { state.listeners[$0] }.map { subscriber.attach($0) } == true
            if let stream = state.streams[hash], let first = stream.keyframe {
                Self.enqueueResolved(subscriber, inlineFrame: first, shmRef: stream.shmRef,
                                     descriptorFrame: nil, state: &state)
            }
            state.subscriptions[token] = subscriber
            if !attachedImmediately {
                let timer = DispatchWorkItem { [weak self] in
                    self?.expireUnused(token)
                }
                state.expiryTimers[token] = timer
                DispatchQueue.global().asyncAfter(
                    deadline: .now() + .seconds(Int(faber_stream_expiry_v1())),
                    execute: timer
                )
            }
            let value = Int64(exactly: generation).map(JSONValue.integer) ?? .unsigned(generation)
            return .object(["streamToken": .string(token), "generation": value])
        }
    }

    public func publish(_ frame: MediaFrame, preferShm: Bool = false) throws {
        let header = frame.header
        guard header.payloadLen == frame.payload.count else { throw WireCodecError.invalidLength }
        let publishedShmRef: ReviewShmFrameRef?
        let prePinnedDigest: [UInt8]?
        if let channel = shmChannel, preferShm || frame.payload.count > Self.shmFrameThresholdBytes {
            // Pin digest before publish so concurrent prune can never evict the blob before stream commit.
            let candidateDigest = Array(SHA256.hash(data: frame.payload))
            channel.pin(candidateDigest)
            prePinnedDigest = candidateDigest
            // Skip fsync + dir sync + `.b3t` for ephemeral `.sampledPreview` frames while retaining
            // full durability and `.b3t` Merkle sidecars for settled/continuous review frames.
            let isSampledPreview = header.captureKind == .sampledPreview
            publishedShmRef = try? channel.publishFrame(
                frame.payload,
                viewEpoch: header.generation,
                fenceValue: header.seq,
                width: UInt32(header.width),
                height: UInt32(header.height),
                pixelFormat: UInt32(header.codec.rawValue),
                flags: UInt32(header.flags.rawValue),
                timestampNs: header.ptsNs,
                writeB3t: !isSampledPreview,
                durable: !isSampledPreview
            )
        } else {
            publishedShmRef = nil
            prePinnedDigest = nil
        }
        let descriptorFrame = publishedShmRef.flatMap { Self.makeShmDescriptorFrame(from: frame, ref: $0) }
        var digestsToUnpin: [[UInt8]] = []
        state.withLock { state in
            let previous = state.streams[header.sessionHash]
            let plan = faber_stream_publish_v1(previous != nil, header.generation, header.seq,
                previous?.generation ?? 0, previous?.seq ?? 0, header.codec == .h264AnnexB, header.flags.contains(.keyframe))
            let keyframe: MediaFrame?
            let effectiveShmRef: ReviewShmFrameRef?
            switch plan {
            case 1:
                keyframe = previous?.keyframe
                effectiveShmRef = publishedShmRef ?? previous?.shmRef
            case 2:
                keyframe = frame
                effectiveShmRef = publishedShmRef
            case 3:
                keyframe = nil
                effectiveShmRef = nil
            default:
                if let prePinnedDigest { digestsToUnpin.append(prePinnedDigest) }
                return
            }
            if shmChannel != nil {
                let transferredPrePin = prePinnedDigest != nil
                    && effectiveShmRef?.sha256Bytes == prePinnedDigest
                    && previous?.shmRef?.sha256Bytes != prePinnedDigest
                if let prePinnedDigest, !transferredPrePin {
                    digestsToUnpin.append(prePinnedDigest)
                }
                if let newRef = effectiveShmRef,
                   newRef.sha256Bytes != previous?.shmRef?.sha256Bytes,
                   newRef.sha256Bytes != prePinnedDigest {
                    shmChannel?.pin(newRef.sha256Bytes)
                }
                if let oldRef = previous?.shmRef, oldRef.sha256Bytes != effectiveShmRef?.sha256Bytes {
                    digestsToUnpin.append(oldRef.sha256Bytes)
                }
            }
            state.streams[header.sessionHash] = Stream(
                generation: header.generation,
                seq: header.seq,
                keyframe: keyframe,
                shmRef: effectiveShmRef
            )
            for subscriber in state.subscriptions.values where subscriber.hash == header.sessionHash {
                Self.enqueueResolved(subscriber, inlineFrame: frame, shmRef: publishedShmRef,
                                     descriptorFrame: descriptorFrame, state: &state)
            }
        }
        if let channel = shmChannel {
            for digest in digestsToUnpin {
                channel.unpin(digest)
            }
        }
    }

    public func end(session: String) {
        let hash = MediaFrameHeader.sessionHash(session)
        let releasedDigest: [UInt8]? = state.withLock { state in
            let removed = state.streams.removeValue(forKey: hash)
            for (token, subscriber) in state.subscriptions where subscriber.hash == hash {
                state.cancelExpiry(token)
                state.subscriptions.removeValue(forKey: token)?.close()
            }
            return removed?.shmRef?.sha256Bytes
        }
        if let releasedDigest {
            shmChannel?.unpin(releasedDigest)
        }
        scheduleShmPrune()
    }

    /// Gently prunes `review-shm` on a background utility queue (coalescing concurrent calls so
    /// a request arriving mid-prune triggers one follow-up pass on completion), protecting every
    /// digest currently retained by active `MediaHub` streams.
    public func scheduleShmPrune(maxBytes: UInt64 = ReviewShmChannel.configuredMaxBytes) {
        guard let channel = shmChannel else { return }
        let startNow: Bool = state.withLock { state in
            if state.pruneInFlight {
                state.prunePending = true
                state.prunePendingMaxBytes = min(state.prunePendingMaxBytes ?? maxBytes, maxBytes)
                return false
            }
            state.pruneInFlight = true
            state.prunePending = false
            state.prunePendingMaxBytes = nil
            return true
        }
        guard startNow else { return }
        let logsDir = self.logsDirectory
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var currentCap = maxBytes
            while let self {
                let protectedDigests = self.state.withLock { state in
                    state.streams.values.compactMap { $0.shmRef?.sha256Bytes }
                }
                do {
                    let reclaimed = try channel.prune(maxBytes: currentCap, protectedDigests: protectedDigests)
                    if reclaimed > 0 {
                        FaberErrorLog.log(
                            level: .info,
                            source: .daemon,
                            component: "review.shm.gc",
                            message: "Pruned \(reclaimed) bytes from review-shm CAS (cap=\(currentCap)).",
                            directory: logsDir
                        )
                    }
                } catch {
                    FaberErrorLog.log(
                        level: .warn,
                        source: .daemon,
                        component: "review.shm.gc",
                        message: "review-shm CAS prune failed: \(error.localizedDescription)",
                        directory: logsDir
                    )
                }
                let nextCap: UInt64? = self.state.withLock { state in
                    state.pruneExecutions += 1
                    if state.prunePending {
                        let cap = state.prunePendingMaxBytes ?? maxBytes
                        state.prunePending = false
                        state.prunePendingMaxBytes = nil
                        return cap
                    }
                    state.pruneInFlight = false
                    return nil
                }
                guard let nextCap else { break }
                currentCap = nextCap
            }
        }
    }

    /// A receive-only listener may connect before or after its control RPCs.
    /// Dedicated clients opt in to a single-use ticket for each socket.
    func attachListener(_ socket: UnixSocket, peer: Data) -> Bool {
        state.withLock { state in
            let prior = state.listeners[peer]
            let pending = state.subscriptions.values.contains { $0.peer == peer && $0.dedicated && $0.isPending }
            switch faber_stream_listener_v1(pending, prior != nil, prior?.hasReachedEOF == true) {
            case 1: break
            case 2:
                // A previous writer may still be unwinding. Give the new connection
                // its own queue so the old writer cannot affect the new stream.
                for (token, old) in state.subscriptions where old.peer == peer && !old.dedicated {
                    let stream = state.streams[old.hash]
                    let next = old.replacement(generation: stream?.generation ?? 0)
                    old.close()
                    if let keyframe = stream?.keyframe {
                        Self.enqueueResolved(next, inlineFrame: keyframe, shmRef: stream?.shmRef,
                                             descriptorFrame: nil, state: &state)
                    }
                    state.subscriptions[token] = next
                }
            default: return false
            }
            state.listeners[peer] = socket
            for (token, subscriber) in state.subscriptions where subscriber.peer == peer && !subscriber.dedicated {
                if subscriber.attach(socket) {
                    state.cancelExpiry(token)
                }
            }
            return true
        }
    }

    func detachListener(_ peer: Data, socket: UnixSocket) {
        state.withLock { state in
            guard state.listeners[peer] === socket else { return }
            state.removeListener(peer)
        }
    }

    func attach(_ socket: UnixSocket, token: String, peer: Data?) throws {
        try state.withLock { state in
            guard let subscriber = state.subscriptions[token], subscriber.dedicated,
                  subscriber.peer == peer, subscriber.attach(socket) else {
                throw POSIXError(.EACCES)
            }
            state.cancelExpiry(token)
        }
    }

    private func expireUnused(_ token: String) {
        state.withLock { state in
            state.expiryTimers[token] = nil
            if state.subscriptions[token]?.isPending == true { state.subscriptions[token] = nil }
        }
    }

    func detach(_ token: String) {
        state.withLock { state in
            state.cancelExpiry(token)
            state.subscriptions.removeValue(forKey: token)?.close()
        }
    }

    func stop() {
        let releasedDigests: [[UInt8]] = state.withLock { state in
            for timer in state.expiryTimers.values { timer.cancel() }
            state.expiryTimers.removeAll()
            for subscriber in state.subscriptions.values { subscriber.close() }
            state.subscriptions.removeAll()
            for socket in state.listeners.values { socket.close() }
            state.listeners.removeAll()
            state.overlays.removeAll()
            let digests = state.streams.values.compactMap { $0.shmRef?.sha256Bytes }
            state.streams.removeAll()
            return digests
        }
        if let channel = shmChannel {
            for digest in releasedDigests {
                channel.unpin(digest)
            }
        }
    }
}

/// Only the writer touches send(2). Producers append synchronously under a
/// short lock, without accumulating work items that retain dropped frames.
private final class Subscriber: Sendable {
    let hash: UInt64
    let peer: Data?
    let dedicated: Bool
    let shmCapable: Bool
    let logsDirectory: URL?
    private let interval: UInt64
    private let maxFps: Int?
    private struct State {
        var socket: UnixSocket?
        var generation: UInt64
        var ring: [MediaFrame] = []
        var writing = false
        var nextSend: UInt64 = 0
    }
    private let state: Mutex<State>

    init(hash: UInt64, generation: UInt64, maxFps: Int?, peer: Data?, dedicated: Bool,
         shmCapable: Bool = false, logsDirectory: URL? = nil) {
        self.peer = peer
        self.dedicated = dedicated
        self.shmCapable = shmCapable
        self.hash = hash
        self.logsDirectory = logsDirectory
        state = Mutex(State(generation: generation))
        self.maxFps = maxFps
        interval = faber_stream_interval_v1(Int64(maxFps ?? 0))
    }

    func replacement(generation: UInt64) -> Subscriber {
        let minimum = state.withLock { max($0.generation, generation) }
        return Subscriber(hash: hash, generation: minimum, maxFps: maxFps, peer: peer,
                          dedicated: dedicated, shmCapable: shmCapable, logsDirectory: logsDirectory)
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

    @discardableResult
    func enqueue(_ frame: MediaFrame) -> Bool {
        state.withLock { state in
            switch faber_stream_buffer_v1(frame.header.generation, state.generation, state.ring.count) {
            case 1: break
            case 2: state.ring.removeFirst()
            case 3:
                state.generation = frame.header.generation
                state.ring.removeAll()
            default: return false
            }
            state.ring.append(frame)
            scheduleIfNeeded(&state)
            return true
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
        guard faber_stream_write_v1(state.writing, state.socket != nil, !state.ring.isEmpty) else { return }
        state.writing = true
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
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
