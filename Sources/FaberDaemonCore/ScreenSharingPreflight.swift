import Darwin
import FaberProtocol
import FaberRuntime
import Foundation

// MARK: - Honest RFB / Screen Sharing Preflight

public enum ScreenSharingPreflightStatus: String, Codable, Equatable, Sendable {
    case readyVncAuth = "ready_vnc_auth"
    case readyNone = "ready_none"
    case appleDHOnly = "apple_dh_only"
    case vencryptOnly = "vencrypt_only"
    case unsupportedAuth = "unsupported_auth"
    case rdpOnly = "rdp_only"
    case unreachable = "unreachable"
    case nonRFB = "non_rfb"
}

public struct ScreenSharingPreflightReport: Codable, Equatable, Sendable {
    public let host: String
    public let port: Int
    public let platform: String?
    public let viaSSHTunnel: Bool
    public let status: ScreenSharingPreflightStatus
    public let rfbBanner: String?
    public let securityTypes: [UInt8]
    public let rdpPortOpen: Bool
    public let rdpPort: Int?
    public let suggestScreenSharingFallback: Bool
    public let canOpenScreenSharing: Bool
    public let preferredProtocol: ScreenSharingProtocol?
    public let summary: String
    public let remediation: String?

    public var ok: Bool { canOpenScreenSharing || rdpPortOpen }

    public init(
        host: String,
        port: Int,
        platform: String?,
        viaSSHTunnel: Bool,
        status: ScreenSharingPreflightStatus,
        rfbBanner: String? = nil,
        securityTypes: [UInt8] = [],
        rdpPortOpen: Bool = false,
        rdpPort: Int? = nil,
        suggestScreenSharingFallback: Bool,
        canOpenScreenSharing: Bool,
        preferredProtocol: ScreenSharingProtocol? = nil,
        summary: String,
        remediation: String? = nil
    ) {
        self.host = host
        self.port = port
        self.platform = platform
        self.viaSSHTunnel = viaSSHTunnel
        self.status = status
        self.rfbBanner = rfbBanner
        self.securityTypes = securityTypes
        self.rdpPortOpen = rdpPortOpen
        self.rdpPort = rdpPort
        self.suggestScreenSharingFallback = suggestScreenSharingFallback
        self.canOpenScreenSharing = canOpenScreenSharing
        self.preferredProtocol = preferredProtocol
        self.summary = summary
        self.remediation = remediation
    }
}

public enum ScreenSharingPreflightError: Error, LocalizedError, Equatable, Sendable {
    case rejected(ScreenSharingPreflightReport)

    public var report: ScreenSharingPreflightReport {
        switch self {
        case .rejected(let report): report
        }
    }

    public var errorDescription: String? {
        switch self {
        case .rejected(let report):
            if let remediation = report.remediation, !remediation.isEmpty {
                return "\(report.summary) \(remediation)"
            }
            return report.summary
        }
    }
}

/// Fast, read-only TCP + RFB greeting preflight (never sends credentials).
/// Honestly separates Windows RDP-only hosts, Linux VeNCrypt/TLS servers, and AppleDH/ARD servers.
public enum ScreenSharingPreflight {
    public static let defaultRDPPort = 3389
    public static let defaultTimeoutSeconds: TimeInterval = 2.5

    /// Performs a read-only RFB banner and security-type check against `host:port`.
    public static func probe(
        host: String,
        port: Int,
        displayHost: String? = nil,
        displayPort: Int? = nil,
        platform: LivePlatform? = nil,
        viaSSHTunnel: Bool = false,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds,
        checkRDP: Bool? = nil,
        rdpPort: Int = defaultRDPPort,
        rdpProbe: (() -> Bool)? = nil
    ) -> ScreenSharingPreflightReport {
        let shownHost = displayHost ?? host
        let shownPort = displayPort ?? port
        let address = shownHost.contains(":") ? "[\(shownHost)]:\(shownPort)" : "\(shownHost):\(shownPort)"
        let platformLabel = platform?.rawValue
        let shouldCheckRDP = checkRDP ?? (platform == .windows || platform == .linux || (platform == nil && shownPort != rdpPort))

        guard (1...65535).contains(port) else {
            return ScreenSharingPreflightReport(
                host: shownHost,
                port: shownPort,
                platform: platformLabel,
                viaSSHTunnel: viaSSHTunnel,
                status: .unreachable,
                suggestScreenSharingFallback: false,
                canOpenScreenSharing: false,
                summary: "Invalid VNC port '\(shownPort)' for \(address).",
                remediation: "Enter a port between 1 and 65535."
            )
        }

        guard let fd = connectTCP(host: host, port: port, timeoutSeconds: timeoutSeconds) else {
            return makeUnreachableOrRDPReport(
                shownHost: shownHost,
                shownPort: shownPort,
                host: host,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel,
                timeoutSeconds: timeoutSeconds,
                shouldCheckRDP: shouldCheckRDP,
                rdpPort: rdpPort,
                rdpProbe: rdpProbe
            )
        }
        defer { Darwin.close(fd) }
        configureSocketTimeouts(fd: fd, timeoutSeconds: timeoutSeconds)

        let bannerRead = readBanner(fd: fd, count: 12)
        let bannerBytes: [UInt8]
        switch bannerRead {
        case .bytes(let data):
            bannerBytes = data
        case .eof where viaSSHTunnel:
            // Behind `ssh -L`, OpenSSH accepts local TCP first and immediately closes (0-byte EOF)
            // when the remote loopback port refuses the connection. Never mislabel that as non-RFB.
            return makeUnreachableOrRDPReport(
                shownHost: shownHost,
                shownPort: shownPort,
                host: host,
                platform: platform,
                viaSSHTunnel: true,
                timeoutSeconds: timeoutSeconds,
                shouldCheckRDP: shouldCheckRDP,
                rdpPort: rdpPort,
                rdpProbe: rdpProbe
            )
        case .eof, .failed:
            return ScreenSharingPreflightReport(
                host: shownHost,
                port: shownPort,
                platform: platformLabel,
                viaSSHTunnel: viaSSHTunnel,
                status: .nonRFB,
                suggestScreenSharingFallback: false,
                canOpenScreenSharing: false,
                summary: "Port \(address) accepted TCP but did not return an RFB greeting.",
                remediation: "Verify that port \(shownPort) is a VNC/RFB server (not SSH, HTTP, or RDP)."
            )
        }

        let rawBanner = String(decoding: bannerBytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let safeBanner = FaberLogRedactor().logField(rawBanner, maxBytes: 64)
        guard let minor = parseRFBMinor(bannerBytes) else {
            return ScreenSharingPreflightReport(
                host: shownHost,
                port: shownPort,
                platform: platformLabel,
                viaSSHTunnel: viaSSHTunnel,
                status: .nonRFB,
                rfbBanner: safeBanner,
                suggestScreenSharingFallback: false,
                canOpenScreenSharing: false,
                summary: "Port \(address) did not speak RFB/VNC (received '\(safeBanner)').",
                remediation: "Point Faber at a VNC/RFB port (commonly 5900)."
            )
        }

        let clientReply: [UInt8] = minor == 3 ? Array("RFB 003.003\n".utf8)
            : (minor == 7 ? Array("RFB 003.007\n".utf8) : Array("RFB 003.008\n".utf8))
        guard writeAll(fd: fd, bytes: clientReply) else {
            return ScreenSharingPreflightReport(
                host: shownHost,
                port: shownPort,
                platform: platformLabel,
                viaSSHTunnel: viaSSHTunnel,
                status: .nonRFB,
                rfbBanner: safeBanner,
                suggestScreenSharingFallback: false,
                canOpenScreenSharing: false,
                summary: "Connection to \(address) closed during RFB version negotiation.",
                remediation: "Verify the VNC server is healthy and retry."
            )
        }

        let securityTypes: [UInt8]
        if minor == 3 {
            guard let secWord = readExact(fd: fd, count: 4) else {
                return ScreenSharingPreflightReport(
                    host: shownHost,
                    port: shownPort,
                    platform: platformLabel,
                    viaSSHTunnel: viaSSHTunnel,
                    status: .nonRFB,
                    rfbBanner: safeBanner,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    summary: "VNC server \(address) closed before sending its RFB 3.3 security type.",
                    remediation: "Verify the VNC server configuration and retry."
                )
            }
            let code = secWord.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            if code == 0 {
                let reason = readBoundedReason(fd: fd)
                return ScreenSharingPreflightReport(
                    host: shownHost,
                    port: shownPort,
                    platform: platformLabel,
                    viaSSHTunnel: viaSSHTunnel,
                    status: .unreachable,
                    rfbBanner: safeBanner,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    summary: reason.map { "VNC server \(address) rejected the connection: \($0)" }
                        ?? "VNC server \(address) rejected the connection.",
                    remediation: "Verify VNC access controls and host allowlists on the remote machine."
                )
            }
            securityTypes = [UInt8(min(code, 255))]
        } else {
            guard let countByte = readExact(fd: fd, count: 1)?.first else {
                return ScreenSharingPreflightReport(
                    host: shownHost,
                    port: shownPort,
                    platform: platformLabel,
                    viaSSHTunnel: viaSSHTunnel,
                    status: .nonRFB,
                    rfbBanner: safeBanner,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    summary: "VNC server \(address) closed before listing security types.",
                    remediation: "Verify the VNC server configuration and retry."
                )
            }
            if countByte == 0 {
                let reason = readBoundedReason(fd: fd)
                return ScreenSharingPreflightReport(
                    host: shownHost,
                    port: shownPort,
                    platform: platformLabel,
                    viaSSHTunnel: viaSSHTunnel,
                    status: .unreachable,
                    rfbBanner: safeBanner,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    summary: reason.map { "VNC server \(address) offered no security types: \($0)" }
                        ?? "VNC server \(address) offered no security types.",
                    remediation: "Verify VNC authentication settings and host allowlists on the remote machine."
                )
            }
            guard let types = readExact(fd: fd, count: Int(countByte)) else {
                return ScreenSharingPreflightReport(
                    host: shownHost,
                    port: shownPort,
                    platform: platformLabel,
                    viaSSHTunnel: viaSSHTunnel,
                    status: .nonRFB,
                    rfbBanner: safeBanner,
                    suggestScreenSharingFallback: false,
                    canOpenScreenSharing: false,
                    summary: "VNC server \(address) truncated its security type list.",
                    remediation: "Retry or inspect the VNC server logs."
                )
            }
            securityTypes = types
        }

        return classify(
            host: shownHost,
            port: shownPort,
            platform: platformLabel,
            viaSSHTunnel: viaSSHTunnel,
            banner: safeBanner,
            securityTypes: securityTypes
        )
    }

    public static func classify(
        host: String,
        port: Int,
        platform: String?,
        viaSSHTunnel: Bool,
        banner: String,
        securityTypes: [UInt8]
    ) -> ScreenSharingPreflightReport {
        let address = host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
        if securityTypes.contains(2) {
            return ScreenSharingPreflightReport(
                host: host,
                port: port,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel,
                status: .readyVncAuth,
                rfbBanner: banner,
                securityTypes: securityTypes,
                suggestScreenSharingFallback: true,
                canOpenScreenSharing: true,
                preferredProtocol: .vnc,
                summary: "VNC server \(address) is ready (\(banner), VncAuth).",
                remediation: nil
            )
        }
        if securityTypes.contains(1) {
            return ScreenSharingPreflightReport(
                host: host,
                port: port,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel,
                status: .readyNone,
                rfbBanner: banner,
                securityTypes: securityTypes,
                suggestScreenSharingFallback: true,
                canOpenScreenSharing: true,
                preferredProtocol: .vnc,
                summary: "VNC server \(address) is ready (\(banner), no password auth).",
                remediation: viaSSHTunnel ? nil : "Consider Tunnel over SSH or VncAuth for unauthenticated VNC servers."
            )
        }
        let appleTypes: Set<UInt8> = [30, 33, 35, 36]
        if securityTypes.contains(where: appleTypes.contains) {
            return ScreenSharingPreflightReport(
                host: host,
                port: port,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel,
                status: .appleDHOnly,
                rfbBanner: banner,
                securityTypes: securityTypes,
                suggestScreenSharingFallback: true,
                canOpenScreenSharing: true,
                preferredProtocol: .vnc,
                summary: "VNC server \(address) requires Apple Screen Sharing auth (AppleDH/ARD).",
                remediation: "Open in macOS Screen Sharing for native login, or enable VNC password auth (VncAuth) for Workbench."
            )
        }
        let vencryptTypes: Set<UInt8> = [18, 19]
        if securityTypes.contains(where: vencryptTypes.contains) {
            let offered = securityTypes.map(String.init).joined(separator: ", ")
            return ScreenSharingPreflightReport(
                host: host,
                port: port,
                platform: platform,
                viaSSHTunnel: viaSSHTunnel,
                status: .vencryptOnly,
                rfbBanner: banner,
                securityTypes: securityTypes,
                suggestScreenSharingFallback: false,
                canOpenScreenSharing: false,
                preferredProtocol: nil,
                summary: "VNC server \(address) only offers VeNCrypt/TLS authentication (types: \(offered)).",
                remediation: "macOS Screen Sharing also frequently rejects TLS-only VeNCrypt on Linux (gnome-remote-desktop, wayvnc, x11vnc). Enable VncAuth bound to 127.0.0.1 over an SSH tunnel, or use RDP via Windows App (--protocol rdp)."
            )
        }
        let offered = securityTypes.map(String.init).joined(separator: ", ")
        return ScreenSharingPreflightReport(
            host: host,
            port: port,
            platform: platform,
            viaSSHTunnel: viaSSHTunnel,
            status: .unsupportedAuth,
            rfbBanner: banner,
            securityTypes: securityTypes,
            suggestScreenSharingFallback: false,
            canOpenScreenSharing: false,
            summary: "VNC server \(address) only offers unsupported security types (\(offered)).",
            remediation: "Enable VncAuth (type 2) bound to 127.0.0.1 and connect over an SSH tunnel."
        )
    }

    public static func tcpReachable(host: String, port: Int, timeoutSeconds: TimeInterval) throws -> Bool {
        guard let fd = connectTCP(host: host, port: port, timeoutSeconds: timeoutSeconds) else {
            return false
        }
        Darwin.close(fd)
        return true
    }

    /// Validates a TPKT v3 header and X.224 Connection Confirm payload (`0xD0`) per MS-RDPBCGR 2.2.1.2.
    static func isValidX224ConnectionConfirm(header: [UInt8], payload: [UInt8]) -> Bool {
        guard header.count == 4,
              header[0] == 0x03,
              header[1] == 0x00 else {
            return false
        }
        let tpktLength = (Int(header[2]) << 8) | Int(header[3])
        guard payload.count == tpktLength - 4,
              payload.count >= 7,
              payload[1] == 0xD0 else {
            return false
        }
        let lengthIndicator = Int(payload[0])
        // MS-RDPBCGR 2.2.1.2: 11-byte classic CC (LI=6, no trailing bytes) or
        // 19-byte CC (LI=14 with 8-byte RDP_NEG_RSP=0x02 or RDP_NEG_FAILURE=0x03).
        if tpktLength == 11 {
            return lengthIndicator == 6 && payload.count == 7
        }
        if tpktLength == 19 {
            return lengthIndicator == 14
                && payload.count == 15
                && (payload[7] == 0x02 || payload[7] == 0x03)
                && payload[9] == 0x08
                && payload[10] == 0x00
        }
        return false
    }

    /// Verifies that an RDP server genuinely answers on `host:port` by sending a credential-free
    /// 19-byte MS-RDPBCGR X.224 Connection Request (TPKT v3) and validating a complete TPKT +
    /// X.224 Connection Confirm (`0xD0`) response. Prevents false positives from EOF, truncated bytes,
    /// or echoed requests.
    public static func probeRDPOverTCP(host: String, port: Int, timeoutSeconds: TimeInterval = 2.0) -> Bool {
        guard let fd = connectTCP(host: host, port: port, timeoutSeconds: timeoutSeconds) else {
            return false
        }
        defer { Darwin.close(fd) }
        configureSocketTimeouts(fd: fd, timeoutSeconds: timeoutSeconds)
        let x224Request: [UInt8] = [
            0x03, 0x00, 0x00, 0x13, // TPKT header (v3, length 19)
            0x0e, 0xe0, 0x00, 0x00, 0x00, 0x00, 0x00, // X.224 Connection Request
            0x01, 0x00, 0x08, 0x00, 0x03, 0x00, 0x00, 0x00, // RDP_NEG_REQ (TLS/NLA)
        ]
        let budgetMs = Int(max(200, min(10_000, (timeoutSeconds * 1000).rounded())))
        let deadline = ContinuousClock.now + .milliseconds(budgetMs)
        guard writeAll(fd: fd, bytes: x224Request) else { return false }
        guard let header = readExactUntil(fd: fd, count: 4, deadline: deadline),
              header[0] == 0x03,
              header[1] == 0x00 else {
            return false
        }
        let tpktLength = (Int(header[2]) << 8) | Int(header[3])
        guard tpktLength == 11 || tpktLength == 19 else { return false }
        guard let payload = readExactUntil(fd: fd, count: tpktLength - 4, deadline: deadline) else { return false }
        return isValidX224ConnectionConfirm(header: header, payload: payload)
    }

    private static func readExactUntil(fd: Int32, count: Int, deadline: ContinuousClock.Instant) -> [UInt8]? {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        defer {
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags) }
        }
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let remaining = deadline - ContinuousClock.now
            let comps = remaining.components
            let remainingMsDouble = Double(comps.seconds) * 1000.0 + Double(comps.attoseconds) / 1e15
            if remainingMsDouble <= 0 {
                return nil
            }
            let waitMs = Int32(max(1, min(Double(Int32.max), remainingMsDouble.rounded(.up))))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP | POLLERR), revents: 0)
            let ready = Darwin.poll(&pfd, 1, waitMs)
            if ready == 0 {
                return nil
            }
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: received), count - received)
            }
            if n > 0 {
                received += n
                continue
            }
            if n == 0 {
                return nil
            }
            if errno == EINTR || errno == EAGAIN {
                continue
            }
            return nil
        }
        return buffer
    }

    private enum BannerReadResult {
        case bytes([UInt8])
        case eof
        case failed
    }

    private static func readBanner(fd: Int32, count: Int) -> BannerReadResult {
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: received), count - received)
            }
            if n == 0 {
                return received == 0 ? .eof : .failed
            }
            if n < 0 {
                if errno == EINTR { continue }
                return .failed
            }
            received += n
        }
        return .bytes(buffer)
    }

    private static func makeUnreachableOrRDPReport(
        shownHost: String,
        shownPort: Int,
        host: String,
        platform: LivePlatform?,
        viaSSHTunnel: Bool,
        timeoutSeconds: TimeInterval,
        shouldCheckRDP: Bool,
        rdpPort: Int,
        rdpProbe: (() -> Bool)?
    ) -> ScreenSharingPreflightReport {
        let address = shownHost.contains(":") ? "[\(shownHost)]:\(shownPort)" : "\(shownHost):\(shownPort)"
        let platformLabel = platform?.rawValue
        let rdpOpen: Bool
        if shouldCheckRDP {
            if let rdpProbe {
                rdpOpen = rdpProbe()
            } else {
                rdpOpen = probeRDPOverTCP(host: host, port: rdpPort, timeoutSeconds: min(timeoutSeconds, 1.5))
            }
        } else {
            rdpOpen = false
        }

        if rdpOpen {
            let rdpHostLabel = platform == .linux ? "RDP (GNOME Remote Desktop / KRdp / xrdp)" : "Windows Remote Desktop / RDP"
            return ScreenSharingPreflightReport(
                host: shownHost,
                port: shownPort,
                platform: platformLabel,
                viaSSHTunnel: viaSSHTunnel,
                status: .rdpOnly,
                rdpPortOpen: true,
                rdpPort: rdpPort,
                suggestScreenSharingFallback: false,
                canOpenScreenSharing: false,
                preferredProtocol: .rdp,
                summary: "No VNC server is listening on \(address) (\(rdpHostLabel) on :\(rdpPort) is not compatible with macOS Screen Sharing).",
                remediation: "Connect via Microsoft Windows App (RDP) with --protocol rdp, or enable QEMU's VNC display / install a VNC server (e.g. TightVNC) on the host."
            )
        }

        let hint: String
        switch platform {
        case .windows:
            hint = "Enable QEMU's VNC display or install a VNC server (e.g. TightVNC) on the Windows host, or enable Windows Remote Desktop (RDP :\(rdpPort)) for Windows App."
        case .linux:
            hint = viaSSHTunnel
                ? "Start a VNC server (e.g. x11vnc, wayvnc, or TigerVNC with VncAuth) or RDP (GNOME Remote Desktop / KRdp / xrdp) bound to 127.0.0.1 on the Linux host."
                : "Ensure a VNC server is listening on \(address), or enable Tunnel over SSH if VNC is bound to 127.0.0.1."
        default:
            hint = viaSSHTunnel
                ? "Confirm a VNC server is listening on 127.0.0.1:\(shownPort) on the remote host."
                : "Confirm Screen Sharing / VNC is enabled on \(address), or enable Tunnel over SSH for SSH-only hosts."
        }
        return ScreenSharingPreflightReport(
            host: shownHost,
            port: shownPort,
            platform: platformLabel,
            viaSSHTunnel: viaSSHTunnel,
            status: .unreachable,
            rdpPortOpen: false,
            rdpPort: shouldCheckRDP ? rdpPort : nil,
            suggestScreenSharingFallback: false,
            canOpenScreenSharing: false,
            summary: "No VNC server answered on \(address)\(viaSSHTunnel ? " via SSH tunnel" : "").",
            remediation: hint
        )
    }

    static func parseRFBMinor(_ bytes: [UInt8]) -> UInt8? {
        guard bytes.count == 12,
              bytes[0] == UInt8(ascii: "R"),
              bytes[1] == UInt8(ascii: "F"),
              bytes[2] == UInt8(ascii: "B"),
              bytes[3] == UInt8(ascii: " "),
              bytes[7] == UInt8(ascii: "."),
              bytes[11] == UInt8(ascii: "\n"),
              let major = Int(String(decoding: bytes[4..<7], as: UTF8.self)),
              let minor = Int(String(decoding: bytes[8..<11], as: UTF8.self)),
              major >= 3 else {
            return nil
        }
        if major > 3 { return 8 }
        if minor < 3 { return nil }
        if minor >= 8 { return 8 }
        if minor == 7 { return 7 }
        return 3
    }

    private static func connectTCP(host: String, port: Int, timeoutSeconds: TimeInterval) -> Int32? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !cleanHost.isEmpty, (1...65535).contains(port) else { return nil }

        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_family = AF_UNSPEC
        var result: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(cleanHost, String(port), &hints, &result)
        guard status == 0, let first = result else { return nil }
        defer { freeaddrinfo(result) }

        let timeoutMs = Int32(max(200, min(10_000, (timeoutSeconds * 1000).rounded())))
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            if fd >= 0 {
                let flags = fcntl(fd, F_GETFL, 0)
                if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
                let rc = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
                if rc == 0 {
                    if flags >= 0 { _ = fcntl(fd, F_SETFL, flags) }
                    return fd
                }
                if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    if Darwin.poll(&pfd, 1, timeoutMs) > 0, (pfd.revents & Int16(POLLOUT)) != 0 {
                        var soError: Int32 = 0
                        var len = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0, soError == 0 {
                            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags) }
                            return fd
                        }
                    }
                }
                Darwin.close(fd)
            }
            cursor = info.pointee.ai_next
        }
        return nil
    }

    private static func configureSocketTimeouts(fd: Int32, timeoutSeconds: TimeInterval) {
        let clamped = max(0.2, min(10.0, timeoutSeconds))
        let sec = Int(clamped)
        let usec = Int32((clamped - Double(sec)) * 1_000_000)
        var tv = timeval(tv_sec: sec, tv_usec: usec)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func readExact(fd: Int32, count: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: count)
        var received = 0
        while received < count {
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress!.advanced(by: received), count - received)
            }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            received += n
        }
        return buffer
    }

    private static func readBoundedReason(fd: Int32) -> String? {
        guard let lenBytes = readExact(fd: fd, count: 4) else { return nil }
        let len = Int(lenBytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        let bounded = min(len, 256)
        guard bounded > 0, let reasonBytes = readExact(fd: fd, count: bounded) else { return nil }
        let text = String(decoding: reasonBytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return FaberLogRedactor().logField(text, maxBytes: 256)
    }

    private static func writeAll(fd: Int32, bytes: [UInt8]) -> Bool {
        var sent = 0
        return bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            while sent < raw.count {
                let n = Darwin.write(fd, base.advanced(by: sent), raw.count - sent)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }
}
