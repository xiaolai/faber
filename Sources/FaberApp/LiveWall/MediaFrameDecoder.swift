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
        var isReading: Bool = false
    }

    private let continuation: AsyncStream<MediaFrame>.Continuation
    private var activeStreams: [String: ActivePump] = [:]
    private var isListening = false

    init(continuation: AsyncStream<MediaFrame>.Continuation) {
        self.continuation = continuation
    }

    func attach(session: String, stream: MediaStream) {
        let old = activeStreams[session]
        let pump = ActivePump(id: UUID(), stream: stream, isReading: isListening)
        activeStreams[session] = pump
        old?.stream.close()

        if isListening {
            spawnReader(session: session, id: pump.id, stream: stream)
        }
    }

    func start() {
        isListening = true
        for (session, var pump) in activeStreams where !pump.isReading {
            pump.isReading = true
            activeStreams[session] = pump
            spawnReader(session: session, id: pump.id, stream: pump.stream)
        }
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

    private func removeIfCurrent(session: String, id: UUID) {
        if activeStreams[session]?.id == id {
            activeStreams.removeValue(forKey: session)
        }
    }

    private func spawnReader(session: String, id: UUID, stream: MediaStream) {
        let continuation = self.continuation
        Task.detached(priority: .userInitiated) { [weak self] in
            defer {
                stream.close()
                Task { [weak self] in
                    await self?.removeIfCurrent(session: session, id: id)
                }
            }
            while true {
                guard let self, await self.shouldContinue(session: session, id: id) else { break }
                do {
                    let frame = try stream.readFrame()
                    continuation.yield(frame)
                } catch {
                    if await self.shouldContinue(session: session, id: id) {
                        FaberErrorLog.log(
                            level: .warn,
                            source: .app,
                            component: "media.socket",
                            sessionId: session,
                            message: "Media socket disconnected: \(error.localizedDescription)"
                        )
                    }
                    break
                }
            }
        }
    }
}
#endif
