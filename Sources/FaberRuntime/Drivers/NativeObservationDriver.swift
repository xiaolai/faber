import FaberProtocol
import Foundation

/// One decoded, unannotated frame. Tree bounds and input use logical units.
/// The producer must report what actually delivered this frame, including any
/// fallback from a consented stream to a sampled screenshot.
public struct NativeFrame: Sendable {
    public let png: Data
    public let scale: Double
    public let captureKind: CaptureKind

    public init(png: Data, scale: Double, captureKind: CaptureKind) {
        self.png = png
        self.scale = scale
        self.captureKind = captureKind
    }
}

/// The daemon brackets the semantic read, owns snapshot identity, and journals
/// input. Drivers must never retry a gesture after handing it to the guest.
public protocol NativeObservationDriver: Sendable {
    func frame(_ session: LiveSession) throws -> NativeFrame
    /// Evidence may require a lossless source distinct from live video.
    func inspectionFrame(_ session: LiveSession) throws -> NativeFrame
    func tree(_ session: LiveSession) throws -> [RawAccessibilityNode]
    func logs(_ session: LiveSession) throws -> [WebConsoleLine]
    func send(_ action: LiveInputAction, session: LiveSession) throws
    func observedEvidence(_ session: LiveSession) throws -> NativeObservationMetadata?
    func close(_ session: LiveSession)
}

public extension NativeObservationDriver {
    func inspectionFrame(_ session: LiveSession) throws -> NativeFrame { try frame(session) }
    func observedEvidence(_ session: LiveSession) throws -> NativeObservationMetadata? { nil }
    func close(_ session: LiveSession) {}
}
