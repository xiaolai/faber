import CoreGraphics
import Darwin
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation
import ImageIO

/// Validated external real-machine VNC/RFB TCP endpoint (direct or SSH-tunneled).
/// Deliberately holds ONLY host and port — never credentials.
public struct RealMachineRFBEndpoint: Equatable, Hashable, Codable, Sendable {
    public let host: String
    public let port: Int

    public init(host: String, port: Int) throws {
        guard let canonical = Self.canonicalHost(host), (1...65535).contains(port) else {
            throw RealMachineRFBError.invalidInput("Enter a valid VNC host and port (1–65535) without credentials or URL schemes.")
        }
        self.host = canonical
        self.port = port
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let host = try container.decode(String.self, forKey: .host)
        let port = try container.decode(Int.self, forKey: .port)
        try self.init(host: host, port: port)
    }

    public var displayAddress: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    /// Returns true when the endpoint targets the local host via loopback or unspecified address
    /// (`localhost`, `*.localhost`, `127.0.0.0/8`, `0.0.0.0`, `::1`, `::`, or IPv4-mapped loopback).
    public var isLoopback: Bool {
        var lower = host.lowercased()
        while lower.hasSuffix(".") {
            lower.removeLast()
        }
        if lower == "localhost" || lower.hasSuffix(".localhost") {
            return true
        }
        var v4 = in_addr()
        if host.withCString({ inet_pton(AF_INET, $0, &v4) == 1 }) {
            let addr = UInt32(bigEndian: v4.s_addr)
            return (addr & 0xff00_0000) == 0x7f00_0000 || addr == 0
        }
        let zoneStripped = host.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? host
        var v6 = in6_addr()
        if zoneStripped.withCString({ inet_pton(AF_INET6, $0, &v6) == 1 }) {
            let bytes = withUnsafeBytes(of: &v6) { Array($0) }
            guard bytes.count == 16 else { return false }
            let isAllZeroPrefix10 = bytes[0..<10].allSatisfy { $0 == 0 }
            // :: or ::1
            if isAllZeroPrefix10 && bytes[10] == 0 && bytes[11] == 0 && bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && (bytes[15] == 0 || bytes[15] == 1) {
                return true
            }
            // ::ffff:127.x.x.x or ::ffff:0.0.0.0
            if isAllZeroPrefix10 && bytes[10] == 0xff && bytes[11] == 0xff && (bytes[12] == 127 || (bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 0)) {
                return true
            }
        }
        return false
    }

    public static func canonicalHost(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 253,
              !trimmed.contains("://"), !trimmed.contains("@"), !trimmed.contains("/"),
              !trimmed.contains("?"), !trimmed.contains("#"),
              !trimmed.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7f }) else {
            return nil
        }
        if trimmed.hasPrefix("[") || trimmed.hasSuffix("]") {
            guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return nil }
            let inner = String(trimmed.dropFirst().dropLast())
            guard !inner.isEmpty, !inner.contains("["), !inner.contains("]"),
                  Self.isValidIPv6Literal(inner) else {
                return nil
            }
            return inner
        }
        if trimmed.contains("[") || trimmed.contains("]") {
            return nil
        }
        if trimmed.contains(":") {
            return Self.isValidIPv6Literal(trimmed) ? trimmed : nil
        }
        return trimmed
    }

    private static func isValidIPv6Literal(_ candidate: String) -> Bool {
        let addressPart = candidate.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? candidate
        var addr = in6_addr()
        return addressPart.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }
}

/// Structured errors for external real-machine VNC/RFB sessions.
/// Never includes passwords or raw auth material in any error description.
public enum RealMachineRFBError: Error, LocalizedError, Equatable, Sendable {
    case authRequired(host: String, port: Int)
    case authFailed(host: String, port: Int)
    case unsupportedAuthAppleDH(host: String, port: Int)
    case unsupportedAuthVeNCrypt(host: String, port: Int)
    case unsupportedAuthOther(code: UInt8, host: String, port: Int)
    case ioFailed(String)
    case protocolError(String)
    case invalidInput(String)

    public var suggestScreenSharingFallback: Bool {
        switch self {
        case .unsupportedAuthAppleDH:
            return true
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .authRequired(let host, let port):
            return "VNC server \(host):\(port) requires a password (VncAuth). Enter a password or save it in Keychain."
        case .authFailed(let host, let port):
            return "VNC authentication failed for \(host):\(port). Verify the password in Keychain."
        case .unsupportedAuthAppleDH(let host, let port):
            return "VNC server \(host):\(port) requires Apple Screen Sharing auth (AppleDH/ARD). Enable VNC password auth or use Open in Screen Sharing."
        case .unsupportedAuthVeNCrypt(let host, let port):
            return "VNC server \(host):\(port) requires VeNCrypt/TLS authentication. macOS Screen Sharing often rejects TLS-only VeNCrypt on Linux (gnome-remote-desktop, wayvnc, x11vnc); enable VncAuth over an SSH tunnel or connect via RDP (Windows App)."
        case .unsupportedAuthOther(let code, let host, let port):
            return "VNC server \(host):\(port) offered unsupported security type (\(code)). Enable VncAuth over an SSH tunnel or use a compatible viewer."
        case .ioFailed(let detail):
            return detail
        case .protocolError(let detail):
            return detail
        case .invalidInput(let detail):
            return detail
        }
    }
}

/// Process-local, in-memory-only ephemeral secret store for one-shot RFB sessions
/// where the user did not opt into macOS Keychain persistence.
/// Zeroized on overwrite and on session stop; never persisted to disk or logged.
public final class RealMachineRFBEphemeralSecrets: @unchecked Sendable {
    public static let shared = RealMachineRFBEphemeralSecrets()
    private let lock = NSLock()
    private var secrets: [String: [UInt8]] = [:]

    public init() {}

    public func store(_ password: String, for sessionId: String) {
        guard !sessionId.isEmpty, !password.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if var previous = secrets.removeValue(forKey: sessionId) {
            VNCKeychainStore.zeroize(&previous)
        }
        secrets[sessionId] = Array(password.utf8)
    }

    public func load(for sessionId: String) -> [UInt8]? {
        guard !sessionId.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return secrets[sessionId]
    }

    public func clear(for sessionId: String) {
        guard !sessionId.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if var previous = secrets.removeValue(forKey: sessionId) {
            VNCKeychainStore.zeroize(&previous)
        }
    }
}

/// Process-local daemon registry tracking active daemon-owned SSH tunnels and explicit
/// per-session loopback RFB authorizations. Never persisted to disk or trusted from metadata.
public final class RealMachineRFBTunnelRegistry: @unchecked Sendable {
    public static let shared = RealMachineRFBTunnelRegistry()

    private struct Entry {
        let host: String
        let port: Int
        let tunnel: SSHPortTunnelLease?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var shuttingDown = false

    public init() {}

    /// Re-opens the registry when a daemon instance starts.
    public func resetForStart() {
        lock.withLock { shuttingDown = false }
    }

    /// Marks the registry shutting down so any in-flight connect handler closes its lease immediately.
    /// Returns all session IDs previously owned by the registry so shutdown can retire their ledger rows.
    @discardableResult
    public func beginShutdown() -> [String] {
        let (sessionIds, leases): ([String], [SSHPortTunnelLease]) = lock.withLock {
            shuttingDown = true
            let ids = Array(entries.keys)
            let all = entries.values.compactMap(\.tunnel)
            entries.removeAll()
            return (ids, all)
        }
        for lease in leases {
            lease.close()
        }
        return sessionIds
    }

    @discardableResult
    public func registerTunnel(_ lease: SSHPortTunnelLease, forSession sessionId: String, endpoint: RealMachineRFBEndpoint) -> Bool {
        let result: (accepted: Bool, toClose: SSHPortTunnelLease?) = lock.withLock {
            if shuttingDown {
                return (false, lease)
            }
            let old = entries.removeValue(forKey: sessionId)?.tunnel
            entries[sessionId] = Entry(host: endpoint.host.lowercased(), port: endpoint.port, tunnel: lease)
            return (true, old)
        }
        result.toClose?.close()
        return result.accepted
    }

    @discardableResult
    public func authorizeLoopback(forSession sessionId: String, endpoint: RealMachineRFBEndpoint) -> Bool {
        let result: (accepted: Bool, toClose: SSHPortTunnelLease?) = lock.withLock {
            if shuttingDown {
                return (false, nil)
            }
            let old = entries.removeValue(forKey: sessionId)?.tunnel
            entries[sessionId] = Entry(host: endpoint.host.lowercased(), port: endpoint.port, tunnel: nil)
            return (true, old)
        }
        result.toClose?.close()
        return result.accepted
    }

    public func isLoopbackAuthorized(sessionId: String?, endpoint: RealMachineRFBEndpoint) -> Bool {
        guard let sessionId, !sessionId.isEmpty else { return false }
        return lock.withLock {
            guard !shuttingDown,
                  let entry = entries[sessionId],
                  entry.host == endpoint.host.lowercased(),
                  entry.port == endpoint.port else {
                return false
            }
            if let tunnel = entry.tunnel {
                return tunnel.isActive
            }
            return true
        }
    }

    public func closeAndRemove(forSession sessionId: String) {
        let lease: SSHPortTunnelLease? = lock.withLock {
            entries.removeValue(forKey: sessionId)?.tunnel
        }
        lease?.close()
    }

    @discardableResult
    public func closeAll() -> [String] {
        let (sessionIds, leases): ([String], [SSHPortTunnelLease]) = lock.withLock {
            let ids = Array(entries.keys)
            let all = entries.values.compactMap(\.tunnel)
            entries.removeAll()
            return (ids, all)
        }
        for lease in leases {
            lease.close()
        }
        return sessionIds
    }
}

/// External real-machine VNC/RFB client bridging Rust `faber_rfb_tcp_exchange_v2`,
/// macOS Keychain credentials, PNG encoding, and `MediaHub` live frame publishing.
public struct RealMachineRFBClient: Sendable {
    public static let transportTag = "tcp-rfb"
    private static let forbiddenCredentialKeys: Set<String> = [
        "password", "pass", "passwd", "secret", "vncpassword", "rfbpassword",
        "credential", "credentials", "token", "auth", "authorization",
    ]

    public let keychain: VNCKeychainStore
    public let tunnelRegistry: RealMachineRFBTunnelRegistry

    public init(
        keychain: VNCKeychainStore = VNCKeychainStore(),
        tunnelRegistry: RealMachineRFBTunnelRegistry = RealMachineRFBTunnelRegistry()
    ) {
        self.keychain = keychain
        self.tunnelRegistry = tunnelRegistry
    }

    /// Canonical Workbench target ID for an external real-machine RFB endpoint.
    public static func targetId(for endpoint: RealMachineRFBEndpoint) -> String {
        let safeHost = endpoint.host.map { ch -> Character in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == ".") ? ch : "-"
        }
        return "real-machine-\(String(safeHost))-\(endpoint.port)"
    }

    /// Strips any credential-like metadata keys before a session is persisted or serialized.
    public static func sanitizeSessionMetadata(_ metadata: [String: String]) -> [String: String] {
        metadata.filter { key, _ in
            let lower = key.lowercased()
            return !forbiddenCredentialKeys.contains(lower)
                && !lower.contains("password")
                && !lower.contains("secret")
                && !lower.contains("credential")
        }
    }

    /// Constructs a real-machine external RFB `LiveSession` with zero credential persistence.
    /// Remote endpoints strictly stamp `transport = "tcp-rfb"` and never inherit `mode = "local-window"` or sticky `allowHostWindow = "1"`.
    public static func makeExternalSession(
        endpoint: RealMachineRFBEndpoint,
        platform: LivePlatform = .macos,
        targetId: String = "real-machine",
        sessionId: String = "rfb-\(UUID().uuidString.lowercased())",
        allowHostWindow: Bool = false,
        extraMetadata: [String: String] = [:]
    ) -> LiveSession {
        var meta = sanitizeSessionMetadata(extraMetadata)
        meta.removeValue(forKey: "mode")
        meta.removeValue(forKey: "allowHostWindow")
        meta["transport"] = transportTag
        meta["rfbHost"] = endpoint.host
        meta["rfbPort"] = String(endpoint.port)
        meta["targetId"] = targetId
        if endpoint.isLoopback && allowHostWindow {
            meta["rfbLoopback"] = "1"
        }
        return LiveSession(
            sessionId: sessionId,
            platform: platform,
            device: endpoint.displayAddress,
            posture: .desktop,
            host: endpoint.displayAddress,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: meta
        )
    }

    public static func endpoint(from live: LiveSession) throws -> RealMachineRFBEndpoint {
        guard live.metadata["transport"] == transportTag,
              let host = live.metadata["rfbHost"],
              let portString = live.metadata["rfbPort"],
              let port = Int(portString) else {
            throw RealMachineRFBError.invalidInput("Missing external RFB endpoint binding.")
        }
        return try RealMachineRFBEndpoint(host: host, port: port)
    }

    /// Performs one bounded RFB transaction (frame capture and/or direct input) against an external TCP endpoint.
    /// Ephemeral password bytes are zeroized before returning and are never logged.
    public func exchange(
        endpoint: RealMachineRFBEndpoint,
        ephemeralPassword: String? = nil,
        sessionId: String? = nil,
        width: Int = 0,
        height: Int = 0,
        action: LiveInputAction? = nil,
        wheel: ActRequest.Action? = nil,
        allowLoopback: Bool = false,
        keychainHost: String? = nil,
        keychainPort: Int? = nil
    ) throws -> (frame: NativeFrame, result: FaberRFBResult) {
        var command = FaberRFBAction()
        guard let w = UInt32(exactly: width), let h = UInt32(exactly: height) else {
            throw RealMachineRFBError.invalidInput("Invalid RFB console dimensions.")
        }
        command.width = w
        command.height = h
        var text = ""
        switch action {
        case nil:
            if let wheel {
                guard wheel.op == .scroll, let point = wheel.norm, point.count == 2,
                      let delta = wheel.delta, delta.count == 2 else {
                    throw RealMachineRFBError.invalidInput("Invalid RFB scroll event.")
                }
                command.op = 5
                command.x = point[0]
                command.y = point[1]
                command.endX = delta[0]
                command.endY = delta[1]
            }
        case let .tap(x?, y?, nil):
            command.op = 1
            command.x = x
            command.y = y
        case let .swipe(x, y, ex, ey, duration):
            command.op = 2
            command.x = x
            command.y = y
            command.endX = ex
            command.endY = ey
            command.duration = UInt32(clamping: duration ?? 250)
        case let .type(value, nil):
            command.op = 3
            text = value
        case let .key(key):
            command.op = 4
            text = key
        default:
            throw RealMachineRFBError.invalidInput("Unsupported real-machine RFB input action.")
        }

        // Load password ephemerally (explicit one-shot parameter -> in-memory session secret -> Keychain)
        // and guarantee volatile zeroization on all exit paths.
        var secretBytes: [UInt8]
        if let ephemeralPassword, !ephemeralPassword.isEmpty {
            secretBytes = Array(ephemeralPassword.utf8)
        } else if let sessionId, let cached = RealMachineRFBEphemeralSecrets.shared.load(for: sessionId), !cached.isEmpty {
            secretBytes = cached
        } else {
            let lookupHost = keychainHost?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveHost = (lookupHost?.isEmpty == false) ? lookupHost! : endpoint.host
            let effectivePort = keychainPort ?? endpoint.port
            secretBytes = (try? keychain.loadPasswordBytes(host: effectiveHost, port: effectivePort)) ?? []
        }
        defer { VNCKeychainStore.zeroize(&secretBytes) }

        let permittedLoopback = allowLoopback || tunnelRegistry.isLoopbackAuthorized(
            sessionId: sessionId,
            endpoint: endpoint
        )
        let hostBytes = Array(endpoint.host.utf8)
        let encoder = RFBFrameEncoder()
        let rfbResult: FaberRFBResult = hostBytes.withUnsafeBufferPointer { hostPtr in
            secretBytes.withUnsafeBufferPointer { passPtr in
                Array(text.utf8).withUnsafeBufferPointer { textPtr in
                    command.text = textPtr.baseAddress
                    command.length = textPtr.count
                    return faber_rfb_tcp_exchange_v2(
                        hostPtr.baseAddress,
                        hostPtr.count,
                        UInt16(endpoint.port),
                        passPtr.baseAddress,
                        passPtr.count,
                        permittedLoopback,
                        command,
                        Unmanaged.passUnretained(encoder).toOpaque()
                    ) { context, pxW, pxH, pixels in
                        guard let context, let pixels else { return false }
                        return Unmanaged<RFBFrameEncoder>.fromOpaque(context)
                            .takeUnretainedValue()
                            .encode(Int(pxW), Int(pxH), pixels)
                    }
                }
            }
        }

        switch rfbResult.status {
        case 0:
            guard let png = encoder.png else {
                throw RealMachineRFBError.ioFailed("Failed to encode real-machine RFB frame as PNG.")
            }
            return (NativeFrame(png: png, scale: 1, captureKind: .sampledPreview), rfbResult)
        case 2:
            throw RealMachineRFBError.authRequired(host: endpoint.host, port: endpoint.port)
        case 3:
            throw RealMachineRFBError.authFailed(host: endpoint.host, port: endpoint.port)
        case 4:
            throw RealMachineRFBError.unsupportedAuthAppleDH(host: endpoint.host, port: endpoint.port)
        case 5:
            throw RealMachineRFBError.unsupportedAuthVeNCrypt(host: endpoint.host, port: endpoint.port)
        case 6:
            throw RealMachineRFBError.unsupportedAuthOther(code: rfbResult.negotiated_auth, host: endpoint.host, port: endpoint.port)
        case 8:
            throw RealMachineRFBError.protocolError("VNC protocol handshake error with \(endpoint.displayAddress).")
        case 9:
            throw RealMachineRFBError.invalidInput("Invalid RFB request for \(endpoint.displayAddress).")
        default:
            throw RealMachineRFBError.ioFailed("Unable to connect or read frame from VNC server \(endpoint.displayAddress).")
        }
    }

    /// Publishes a decoded real-machine RFB frame into `MediaHub` with the exact same
    /// `MediaFrameHeader` and epoch/generation fence as managed VMs, enabling native
    /// `ConsoleSurface` rendering and `⇧⌘A` freeze/annotate mutex.
    func publishFrame(
        to media: MediaHub,
        session: Session,
        seq: UInt64,
        frame: NativeFrame,
        width: UInt32,
        height: UInt32
    ) throws {
        guard let w = UInt16(exactly: width), let h = UInt16(exactly: height) else {
            throw RealMachineRFBError.invalidInput("RFB frame dimensions exceed MediaFrameHeader bounds.")
        }
        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: frame.captureKind,
            flags: .keyframe,
            sessionHash: MediaFrameHeader.sessionHash(session.session),
            generation: session.epoch,
            seq: seq,
            ptsNs: DispatchTime.now().uptimeNanoseconds,
            width: w,
            height: h,
            payloadLen: UInt32(frame.png.count)
        )
        try media.publish(MediaFrame(header: header, payload: frame.png))
    }

    /// Captures a live frame from an external RFB endpoint and publishes it into `MediaHub`.
    @discardableResult
    func streamFrame(
        endpoint: RealMachineRFBEndpoint,
        ephemeralPassword: String? = nil,
        to media: MediaHub,
        session: Session,
        seq: UInt64,
        allowLoopback: Bool = false
    ) throws -> (frame: NativeFrame, result: FaberRFBResult) {
        let output = try exchange(endpoint: endpoint, ephemeralPassword: ephemeralPassword, allowLoopback: allowLoopback)
        try publishFrame(
            to: media,
            session: session,
            seq: seq,
            frame: output.frame,
            width: output.result.width,
            height: output.result.height
        )
        return output
    }
}

private final class RFBFrameEncoder {
    var png: Data?

    func encode(_ width: Int, _ height: Int, _ pixels: UnsafePointer<UInt8>) -> Bool {
        let bytes = Data(bytes: pixels, count: width * height * 4)
        let output = NSMutableData()
        guard let source = CGDataProvider(data: bytes as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: source,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ),
              let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        png = output as Data
        return true
    }
}
