import AppKit
import CoreGraphics
#if DirectStudio && !FABER_APP_STORE
import FaberDaemonCore
#endif
import FaberProtocol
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

#if DirectStudio && !FABER_APP_STORE
actor MediaStreamHub {
    private struct ActivePump {
        let id: UUID
        let stream: MediaStream
        let reconnect: @Sendable () throws -> MediaStream
        let disconnected: @MainActor @Sendable (String) -> Void
        var isReading: Bool = false
    }

    private let continuation: AsyncStream<MediaFrame>.Continuation
    private var activeStreams: [String: ActivePump] = [:]
    private var isListening = false

    init(continuation: AsyncStream<MediaFrame>.Continuation) {
        self.continuation = continuation
    }

    func attach(session: String, stream: MediaStream, reconnect: @escaping @Sendable () throws -> MediaStream,
                disconnected: @escaping @MainActor @Sendable (String) -> Void) {
        let old = activeStreams[session]
        let pump = ActivePump(id: UUID(), stream: stream, reconnect: reconnect,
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
                                            disconnected: pump.disconnected, isReading: true)
        return true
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
        Task.detached(priority: .userInitiated) { [weak self] in
            var stream = pump.stream
            var retries: UInt64 = 0
            var generation = stream.generation
            defer { stream.close() }
            while let self, await self.shouldContinue(session: session, id: pump.id) {
                do {
                    let frame = try stream.readFrame()
                    guard await self.shouldContinue(session: session, id: pump.id) else { return }
                    generation = max(generation, frame.header.generation)
                    continuation.yield(frame)
                } catch {
                    let previous = stream
                    stream.close()
                    var reason = error.localizedDescription
                    // Only a transport outage permits a new ticket. A retired reader
                    // must never reclaim a target that was stopped or reattached.
                    while let delay = LiveWallPolicy.backoff(error, attempt: retries) {
                        retries += 1
                        try? await Task.sleep(for: .milliseconds(delay))
                        guard await self.shouldContinue(session: session, id: pump.id) else { return }
                        do {
                            let next = try pump.reconnect()
                            guard next.generation >= generation else {
                                next.close()
                                reason = "The replacement media stream has an older generation."
                                break
                            }
                            guard await self.replace(session: session, pump: pump, with: next) else {
                                next.close()
                                return
                            }
                            stream = next
                            generation = next.generation
                            break
                        } catch {
                            reason = error.localizedDescription
                            if LiveWallPolicy.backoff(error, attempt: retries) == nil { break }
                        }
                    }
                    if stream === previous {
                        await self.finish(session: session, id: pump.id, reason: "Media socket disconnected: " + reason)
                        return
                    }
                }
            }
        }
    }
}
#endif
