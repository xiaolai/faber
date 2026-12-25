import Darwin
import FaberProtocol
import FaberRuntime
import Foundation

// MARK: - SSH VNC Tunnel Error

public enum SSHVNCTunnelError: Error, LocalizedError, Equatable, Sendable {
    case invalidHost(String)
    case invalidPort(Int)
    case portAllocationFailed
    case launchFailed(host: String, detail: String)
    case tunnelFailed(host: String, remotePort: Int, detail: String)
    case timedOut(host: String, remotePort: Int, timeoutSeconds: Double)

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "Invalid SSH host. Enter a host alias, hostname, or user@host without flags, passwords, or shell characters."
        case .invalidPort(let port):
            return "Invalid VNC port '\(port)'. Enter a port between 1 and 65535."
        case .portAllocationFailed:
            return "Could not allocate a free loopback TCP port on 127.0.0.1 for the SSH VNC tunnel."
        case .launchFailed(let host, let detail):
            return "Failed to start SSH tunnel to \(host): \(detail)"
        case .tunnelFailed(let host, let remotePort, let detail):
            if detail.isEmpty {
                return "SSH tunnel to \(host) (remote port \(remotePort)) exited before opening the local forward."
            }
            return "SSH tunnel to \(host) (remote port \(remotePort)) failed: \(detail)"
        case .timedOut(let host, let remotePort, let seconds):
            return "SSH tunnel to \(host) (remote port \(remotePort)) did not become ready within \(Int(seconds.rounded())) seconds."
        }
    }
}

// MARK: - Lifecycle-Safe SSH VNC Tunnel Lease

public enum ScreenSharingProtocol: String, Codable, Equatable, Sendable, CaseIterable {
    case auto
    case vnc
    case rdp
}

/// Lifecycle-safe alias for SSH loopback tunnels used by VNC/RFB and RDP viewers.
public typealias SSHVNCTunnelLease = SSHPortTunnelLease

/// Owns a single long-lived `ssh -N -L 127.0.0.1:<local>:127.0.0.1:<remote>` child process.
/// Guarantees strict host validation, zero shell injection, bounded redacted stderr capture,
/// TCP readiness verification, and deterministic `SIGTERM`/`SIGKILL` + reap on `close()` / `deinit`.
public final class SSHPortTunnelLease: @unchecked Sendable {
    public let remoteHost: String
    public let remotePort: Int
    public let sshPort: Int?
    public let proxyJump: String?
    public let localHost: String = "127.0.0.1"
    public let localPort: Int

    private let lock = NSLock()
    private var process: Process?
    private var stderrPipe: Pipe?
    private var closed = false
    private let stderrState = RedactedStderrTail(maxBytes: 4096)

    public var displayAddress: String { "\(localHost):\(localPort)" }

    public var pid: Int32 {
        lock.withLock { process?.processIdentifier ?? 0 }
    }

    public var isActive: Bool {
        lock.withLock {
            guard !closed, let process else { return false }
            return process.isRunning
        }
    }

    private init(
        remoteHost: String,
        remotePort: Int,
        sshPort: Int?,
        proxyJump: String?,
        localPort: Int,
        process: Process,
        stderrPipe: Pipe,
        stderrState: RedactedStderrTail
    ) {
        self.remoteHost = remoteHost
        self.remotePort = remotePort
        self.sshPort = sshPort
        self.proxyJump = proxyJump
        self.localPort = localPort
        self.process = process
        self.stderrPipe = stderrPipe
        self.stderrState.append(stderrState.snapshot())
    }

    deinit {
        close()
    }

    /// Opens an authenticated loopback SSH tunnel to `127.0.0.1:<remotePort>` on `host`.
    public static func open(
        host: String,
        remotePort: Int = 5900,
        sshPort: Int? = nil,
        proxyJump: String? = nil,
        startupTimeout: TimeInterval = 10.0
    ) throws -> SSHPortTunnelLease {
        try open(
            host: host,
            remotePort: remotePort,
            sshPort: sshPort,
            proxyJump: proxyJump,
            startupTimeout: startupTimeout,
            executablePath: "/usr/bin/ssh",
            environmentOverride: nil
        )
    }

    /// Internal testable entrypoint allowing a deterministic mock `ssh` executable.
    static func open(
        host: String,
        remotePort: Int = 5900,
        sshPort: Int? = nil,
        proxyJump: String? = nil,
        startupTimeout: TimeInterval = 10.0,
        executablePath: String,
        environmentOverride: [String: String]? = nil
    ) throws -> SSHPortTunnelLease {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else {
            throw SSHVNCTunnelError.invalidHost(host)
        }
        let spec: SSHConnectionSpec
        do {
            spec = try SSHConnectionSpec.parse(trimmedHost, explicitPort: sshPort, explicitProxyJump: proxyJump)
        } catch {
            throw SSHVNCTunnelError.invalidHost(host)
        }
        guard (1...65535).contains(remotePort) else {
            throw SSHVNCTunnelError.invalidPort(remotePort)
        }

        let maxAttempts = 2
        var lastError: SSHVNCTunnelError?
        for attempt in 0..<maxAttempts {
            let localPort = try allocateEphemeralLoopbackPort()
            let args = buildSSHArguments(spec: spec, localPort: localPort, remotePort: remotePort)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: executablePath)
            proc.arguments = args
            proc.standardInput = FileHandle.nullDevice
            proc.standardOutput = FileHandle.nullDevice
            let errPipe = Pipe()
            proc.standardError = errPipe
            proc.environment = sanitizedEnvironment(base: environmentOverride ?? ProcessInfo.processInfo.environment)

            let errTail = RedactedStderrTail(maxBytes: 4096)
            let readHandle = errPipe.fileHandleForReading
            readHandle.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty {
                    errTail.append(data)
                }
            }

            do {
                try proc.run()
            } catch {
                readHandle.readabilityHandler = nil
                try? readHandle.close()
                try? errPipe.fileHandleForWriting.close()
                throw SSHVNCTunnelError.launchFailed(
                    host: spec.canonicalHostString,
                    detail: FaberLogRedactor().logField(error.localizedDescription, maxBytes: 512)
                )
            }

            let deadline = ContinuousClock.now + .milliseconds(Int(max(200, startupTimeout * 1000)))
            while ContinuousClock.now < deadline {
                if !proc.isRunning {
                    readHandle.readabilityHandler = nil
                    let trailing = readHandle.readDataToEndOfFile()
                    if !trailing.isEmpty { errTail.append(trailing) }
                    _ = SafeSubprocess.terminateAndReap(proc, gracePeriod: 0.2)
                    try? readHandle.close()
                    try? errPipe.fileHandleForWriting.close()
                    let detail = errTail.redactedString()
                    let lower = detail.lowercased()
                    // Retry once if the ephemeral local port raced with another process before ssh bound it.
                    if attempt == 0 && (lower.contains("address already in use") || lower.contains("could not request local forwarding")) {
                        lastError = .tunnelFailed(host: spec.canonicalHostString, remotePort: remotePort, detail: detail)
                        break
                    }
                    throw SSHVNCTunnelError.tunnelFailed(
                        host: spec.canonicalHostString,
                        remotePort: remotePort,
                        detail: detail
                    )
                }
                if probeLoopbackTCP(port: localPort, timeoutMs: 120) {
                    return SSHPortTunnelLease(
                        remoteHost: spec.host,
                        remotePort: remotePort,
                        sshPort: spec.port,
                        proxyJump: spec.proxyJump,
                        localPort: localPort,
                        process: proc,
                        stderrPipe: errPipe,
                        stderrState: errTail
                    )
                }
                Thread.sleep(forTimeInterval: 0.05)
            }

            if proc.isRunning {
                readHandle.readabilityHandler = nil
                _ = SafeSubprocess.terminateAndReap(proc, gracePeriod: 0.3)
                try? readHandle.close()
                try? errPipe.fileHandleForWriting.close()
                throw SSHVNCTunnelError.timedOut(
                    host: spec.canonicalHostString,
                    remotePort: remotePort,
                    timeoutSeconds: startupTimeout
                )
            }
        }
        throw lastError ?? SSHVNCTunnelError.portAllocationFailed
    }

    public static func buildSSHArguments(spec: SSHConnectionSpec, localPort: Int, remotePort: Int) -> [String] {
        var args: [String] = [
            "-N",
            "-L", "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)",
            "-o", "BatchMode=yes",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "LogLevel=ERROR",
        ]
        if let port = spec.port {
            args += ["-p", String(port)]
        }
        if let jump = spec.proxyJump {
            args += ["-J", jump]
        }
        args += ["--", spec.host]
        return args
    }

    public func close() {
        let toTerminate: (Process?, Pipe?) = lock.withLock {
            if closed { return (nil, nil) }
            closed = true
            let p = process
            let e = stderrPipe
            process = nil
            stderrPipe = nil
            return (p, e)
        }
        if let errPipe = toTerminate.1 {
            errPipe.fileHandleForReading.readabilityHandler = nil
        }
        if let proc = toTerminate.0 {
            _ = SafeSubprocess.terminateAndReap(proc, gracePeriod: 0.3)
        }
        if let errPipe = toTerminate.1 {
            try? errPipe.fileHandleForReading.close()
            try? errPipe.fileHandleForWriting.close()
        }
    }

    static func allocateEphemeralLoopbackPort() throws -> Int {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SSHVNCTunnelError.portAllocationFailed }
        defer { Darwin.close(fd) }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw SSHVNCTunnelError.portAllocationFailed }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard named == 0 else { throw SSHVNCTunnelError.portAllocationFailed }
        let port = Int(UInt16(bigEndian: actual.sin_port))
        guard (1...65535).contains(port) else { throw SSHVNCTunnelError.portAllocationFailed }
        return port
    }

    static func probeLoopbackTCP(port: Int, timeoutMs: Int32) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = UInt16(port).bigEndian
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return true }
        guard errno == EINPROGRESS else { return false }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard Darwin.poll(&pfd, 1, timeoutMs) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
            return false
        }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0 else { return false }
        return soError == 0
    }

    private static func sanitizedEnvironment(base: [String: String]) -> [String: String] {
        var env = base
        let dropKeys = ["SSH_ASKPASS", "SSH_ASKPASS_REQUIRE", "DEEPSEEK_API_KEY", "ANTHROPIC_AUTH_TOKEN"]
        for key in dropKeys {
            env.removeValue(forKey: key)
        }
        for key in env.keys where key.hasPrefix("CLAUDE_DEEPSEEK_") {
            env.removeValue(forKey: key)
        }
        return env
    }
}

private final class RedactedStderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private let maxBytes: Int
    private var bytes = Data()

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.withLock {
            bytes.append(data)
            if bytes.count > maxBytes {
                bytes.removeFirst(bytes.count - maxBytes)
            }
        }
    }

    func snapshot() -> Data {
        lock.withLock { bytes }
    }

    func redactedString() -> String {
        let raw = lock.withLock { String(decoding: bytes, as: UTF8.self) }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        return FaberLogRedactor().logField(raw, maxBytes: 512)
    }
}

// MARK: - ~/.faber/machines.json Resolution Helper

public struct ScreenSharingMachineTarget: Equatable, Sendable {
    public let id: String
    public let name: String
    public let kind: MachineKind
    public let platform: LivePlatform
    public let host: String?
    public let vmName: String?
    public let vncPort: Int
    public let rdpPort: Int

    public init(
        id: String,
        name: String,
        kind: MachineKind,
        platform: LivePlatform,
        host: String?,
        vmName: String?,
        vncPort: Int,
        rdpPort: Int = ScreenSharingMachineResolver.defaultRDPPort
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.platform = platform
        self.host = host
        self.vmName = vmName
        self.vncPort = vncPort
        self.rdpPort = rdpPort
    }
}

public enum ScreenSharingMachineResolver {
    public static let defaultVNCPort = 5900
    public static let defaultRDPPort = 3389

    public static func resolve(
        identifier: String,
        configURL: URL = MachinesRegistry.defaultConfigURL
    ) throws -> ScreenSharingMachineTarget {
        let registry = try MachinesRegistry.load(from: configURL)
        return try resolve(identifier: identifier, in: registry.document)
    }

    public static func resolve(
        identifier: String,
        in document: MachinesConfigDocument
    ) throws -> ScreenSharingMachineTarget {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LiveRuntimeError.invalidInput("Machine identifier cannot be empty.")
        }

        let matched: MachineEntry?
        let explicitPlatform: FaberPlatform?
        if let exactID = document.machines.first(where: { $0.id == trimmed }) {
            matched = exactID
            explicitPlatform = exactID.platforms.first
        } else if let ciID = document.machines.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            matched = ciID
            explicitPlatform = ciID.platforms.first
        } else if let byHost = document.machines.first(where: { $0.kind == .lanSSH && $0.host == trimmed }) {
            matched = byHost
            explicitPlatform = byHost.platforms.first
        } else if let platform = FaberPlatform(rawValue: trimmed.lowercased()),
                  let selected = document.selectedMachine(for: platform) {
            matched = selected
            explicitPlatform = platform
        } else {
            matched = nil
            explicitPlatform = nil
        }

        guard let entry = matched else {
            throw LiveRuntimeError.invalidInput(
                "No machine or active platform matching '\(trimmed)' was found in ~/.faber/machines.json."
            )
        }
        guard entry.enabled else {
            throw LiveRuntimeError.invalidInput("Machine '\(entry.id)' is disabled in ~/.faber/machines.json.")
        }
        guard let faberPlatform = explicitPlatform ?? entry.platforms.first,
              let livePlatform = LivePlatform(rawValue: faberPlatform.rawValue) else {
            throw LiveRuntimeError.invalidInput("Machine '\(entry.id)' does not declare a supported platform.")
        }
        let port = entry.vncPort ?? defaultVNCPort
        guard (1...65535).contains(port) else {
            throw SSHVNCTunnelError.invalidPort(port)
        }
        let rdp = entry.rdpPort ?? defaultRDPPort
        guard (1...65535).contains(rdp) else {
            throw SSHVNCTunnelError.invalidPort(rdp)
        }
        return ScreenSharingMachineTarget(
            id: entry.id,
            name: entry.name,
            kind: entry.kind,
            platform: livePlatform,
            host: entry.host,
            vmName: entry.vmName,
            vncPort: port,
            rdpPort: rdp
        )
    }

    public static func savedLANMachines(from document: MachinesConfigDocument) -> [MachineEntry] {
        document.machines.filter { $0.kind == .lanSSH && $0.enabled && !($0.host ?? "").isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
