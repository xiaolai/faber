import AppKit
import CoreGraphics
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import ImageIO

// MARK: - Decoded Binary FBM1 Media Frame

/// Decoded binary media frame delivered over `faberd`'s `media.sock` (`FBM1` 48-byte LE header + image payload).
struct DecodedMediaFrame: @unchecked Sendable {
    let header: MediaFrameHeader
    let sessionId: String?
    let image: NSImage
    let cgImage: CGImage
    let receivedAt: Date

    var pixelSize: CGSize {
        CGSize(width: cgImage.width, height: cgImage.height)
    }

    var declaredHeaderSize: CGSize {
        CGSize(width: Int(header.width), height: Int(header.height))
    }

    nonisolated static func decode(from frame: MediaFrame, sessionId: String? = nil) -> DecodedMediaFrame? {
        switch frame.header.codec {
        case .png, .jpeg:
            guard let source = CGImageSourceCreateWithData(frame.payload as CFData, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                return nil
            }
            let nsImage = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            return DecodedMediaFrame(
                header: frame.header,
                sessionId: sessionId,
                image: nsImage,
                cgImage: cgImage,
                receivedAt: Date()
            )
        case .h264AnnexB:
            return nil
        }
    }
}

// MARK: - Actor-Isolated Media Stream Hub (Zero NSLock / Zero @unchecked Sendable)

actor MediaStreamHub {
    private struct ActivePump {
        let id: UUID
        let stream: MediaStream
        let reconnect: @Sendable () throws -> MediaStream
        let reconnectInline: (@Sendable () throws -> MediaStream)?
        let disconnected: @MainActor @Sendable (String) -> Void
        var isReading: Bool = false
    }

    private let continuation: AsyncStream<MediaFrame>.Continuation
    private let shmConsumer: ReviewShmFrameConsumer?
    private var activeStreams: [String: ActivePump] = [:]
    private var isListening = false

    init(
        continuation: AsyncStream<MediaFrame>.Continuation,
        shmConsumer: ReviewShmFrameConsumer? = nil
    ) {
        self.continuation = continuation
        self.shmConsumer = shmConsumer
    }

    nonisolated func shmConsumerStats() -> ShmTelemetrySnapshot {
        shmConsumer?.stats ?? ShmTelemetrySnapshot()
    }

    func attach(session: String, stream: MediaStream, reconnect: @escaping @Sendable () throws -> MediaStream,
                reconnectInline: (@Sendable () throws -> MediaStream)? = nil,
                disconnected: @escaping @MainActor @Sendable (String) -> Void) {
        let old = activeStreams[session]
        let pump = ActivePump(id: UUID(), stream: stream, reconnect: reconnect,
                              reconnectInline: reconnectInline,
                              disconnected: disconnected, isReading: isListening)
        activeStreams[session] = pump
        old?.stream.close()

        if isListening {
            spawnReader(session: session, pump: pump)
        }
    }

    func start() {
        isListening = true
        for (session, var pump) in activeStreams where !pump.isReading {
            pump.isReading = true
            activeStreams[session] = pump
            spawnReader(session: session, pump: pump)
        }
    }

    func detach(session: String) {
        activeStreams.removeValue(forKey: session)?.stream.close()
    }

    func stop() {
        isListening = false
        let drained = Array(activeStreams.values)
        activeStreams.removeAll()
        for pump in drained {
            pump.stream.close()
        }
    }

    private func shouldContinue(session: String, id: UUID) -> Bool {
        isListening && activeStreams[session]?.id == id
    }

    private func replace(session: String, pump: ActivePump, with stream: MediaStream) -> Bool {
        guard shouldContinue(session: session, id: pump.id) else { return false }
        activeStreams[session] = ActivePump(id: pump.id, stream: stream, reconnect: pump.reconnect,
                                            reconnectInline: pump.reconnectInline,
                                            disconnected: pump.disconnected, isReading: true)
        return true
    }

    static func isCleanSessionEndedError(_ error: Error) -> Bool {
        if case DaemonClientError.rpcError(let code, let message, _) = error {
            return code == -32602 && isCleanSessionEndedMessage(message)
        }
        if let rpc = error as? JSONRPCError {
            return rpc.code == -32602 && isCleanSessionEndedMessage(rpc.message)
        }
        if let failure = error as? AgentFailure {
            return isCleanSessionEndedMessage(failure.message)
        }
        let desc = String(describing: error)
        return desc.contains("-32602") && isCleanSessionEndedMessage(desc)
    }

    private static func isCleanSessionEndedMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("unknown session") || lower.contains("session stopped")
    }

    private func retireCleanly(session: String, id: UUID) {
        guard shouldContinue(session: session, id: id) else { return }
        activeStreams.removeValue(forKey: session)?.stream.close()
    }

    private func finish(session: String, id: UUID, reason: String) async {
        guard shouldContinue(session: session, id: id),
              let pump = activeStreams.removeValue(forKey: session) else { return }
        FaberErrorLog.log(level: .error, source: .app, component: "media.socket",
                          sessionId: session, message: reason)
        await pump.disconnected(reason)
    }

    private func spawnReader(session: String, pump: ActivePump) {
        let continuation = self.continuation
        let consumer = self.shmConsumer
        Task.detached(priority: .userInitiated) { [weak self] in
            var stream = pump.stream
            var retries: UInt64 = 0
            var generation = stream.generation
            var forceInline = false
            defer { stream.close() }
            while let self, await self.shouldContinue(session: session, id: pump.id) {
                do {
                    let rawFrame = try stream.readFrame()
                    guard await self.shouldContinue(session: session, id: pump.id) else { return }
                    var resolvedFrame = rawFrame
                    if rawFrame.header.flags.contains(.shmRef) {
                        if forceInline {
                            // Server ignored `shmCapable: false`; surface failure cleanly rather than looping.
                            await self.finish(session: session, id: pump.id,
                                              reason: "Media socket disconnected: Inline fallback stream returned an SHM descriptor.")
                            return
                        }
                        let fallbackReason: String?
                        if let consumer {
                            let expectedEpoch = max(generation, rawFrame.header.generation)
                            switch consumer.resolve(rawFrame, liveViewEpoch: expectedEpoch) {
                            case .resolved(let full):
                                resolvedFrame = full
                                fallbackReason = nil
                            case .droppedStaleEpoch:
                                continue
                            case .requestInlineFallback(let reason):
                                fallbackReason = reason
                            }
                        } else {
                            fallbackReason = "Local SHM consumer unavailable."
                        }
                        if let fallbackReason {
                            // Release the current SHM slot first and switch to an inline-only replacement;
                            // retry transient POSIX errors via `LiveWallPolicy.recovery` and surface terminal failures.
                            forceInline = true
                            stream.close()
                            guard let inlineFactory = pump.reconnectInline else {
                                await self.finish(session: session, id: pump.id,
                                                  reason: "Media socket disconnected: \(fallbackReason)")
                                return
                            }
                            do {
                                let next = try inlineFactory()
                                guard LiveWallPolicy.replace(current: generation, next: next.generation) else {
                                    next.close()
                                    await self.finish(session: session, id: pump.id,
                                                      reason: "Media socket disconnected: The replacement media stream has an older generation.")
                                    return
                                }
                                guard await self.replace(session: session, pump: pump, with: next) else {
                                    next.close()
                                    return
                                }
                                stream = next
                                generation = next.generation
                                retries = 0
                                continue
                            } catch {
                                throw error
                            }
                        }
                    }
                    retries = 0
                    generation = LiveWallPolicy.advance(generation, incoming: resolvedFrame.header.generation)
                    continuation.yield(resolvedFrame)
                } catch {
                    stream.close()
                    var failure = error
                    reconnect: while true {
                        let active = await self.shouldContinue(session: session, id: pump.id)
                        if Self.isCleanSessionEndedError(failure) {
                            await self.retireCleanly(session: session, id: pump.id)
                            return
                        }
                        switch LiveWallPolicy.recovery(active: active, error: failure, retries: retries) {
                        case .retire: return
                        case .disconnect:
                            await self.finish(session: session, id: pump.id,
                                              reason: "Media socket disconnected: \(failure.localizedDescription)")
                            return
                        case .retry(let delay, let count):
                            retries = count
                            try? await Task.sleep(for: .milliseconds(delay))
                        }
                        guard await self.shouldContinue(session: session, id: pump.id) else { return }
                        do {
                            let next: MediaStream
                            if forceInline, let inlineFactory = pump.reconnectInline {
                                next = try inlineFactory()
                            } else {
                                next = try pump.reconnect()
                            }
                            guard LiveWallPolicy.replace(current: generation, next: next.generation) else {
                                next.close()
                                await self.finish(session: session, id: pump.id,
                                    reason: "Media socket disconnected: The replacement media stream has an older generation.")
                                return
                            }
                            guard await self.replace(session: session, pump: pump, with: next) else {
                                next.close()
                                return
                            }
                            stream = next
                            generation = next.generation
                            break reconnect
                        } catch {
                            failure = error
                        }
                    }
                }
            }
        }
    }
}
