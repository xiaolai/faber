import Darwin
import Foundation

// MARK: - VirtioFS Mailbox Contracts

/// Structured host -> guest request persisted atomically inside the shared `virtio-fs` mailbox.
public struct MailboxRequest: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    public let action: String
    public let routeId: String?
    public let deepLink: String?
    public let fixture: String?
    public let theme: LiveTheme?
    public let payload: [String: String]
    public let timestamp: String

    public init(
        id: String = UUID().uuidString.lowercased(),
        action: String,
        routeId: String? = nil,
        deepLink: String? = nil,
        fixture: String? = nil,
        theme: LiveTheme? = nil,
        payload: [String: String] = [:],
        timestamp: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.id = id
        self.action = action
        self.routeId = routeId
        self.deepLink = deepLink
        self.fixture = fixture
        self.theme = theme
        self.payload = payload
        self.timestamp = timestamp
    }
}

/// Structured guest -> host response persisted inside `responses/<requestId>.json`.
public struct MailboxResponse: Codable, Equatable, Hashable, Sendable {
    public let requestId: String
    public let ok: Bool
    public let detail: String
    public let artifactRelativePath: String?
    public let metadata: [String: String]
    public let timestamp: String

    public init(
        requestId: String,
        ok: Bool,
        detail: String,
        artifactRelativePath: String? = nil,
        metadata: [String: String] = [:],
        timestamp: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.requestId = requestId
        self.ok = ok
        self.detail = detail
        self.artifactRelativePath = artifactRelativePath
        self.metadata = metadata
        self.timestamp = timestamp
    }
}

// MARK: - Symlink-Hardened VirtioFS File Mailbox

/// Symlink-hardened (`O_NOFOLLOW` + canonical `realpath` containment) request/response file mailbox
/// designed for host <-> guest communication over `VZVirtioFileSystemDeviceConfiguration`.
///
/// Security invariants:
/// - Rejects absolute paths, `..` traversal segments, NUL bytes, and control characters.
/// - Inspects every path component beneath `rootDirectory` with `lstat` to reject symlinks.
/// - Verifies canonical `realpath` containment strictly inside `rootDirectory`.
/// - Reads via `open(..., O_RDONLY | O_NOFOLLOW)` + `fstat` regular-file check.
/// - Writes atomically via `open(..., O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0600)` + `fsync` + `rename`.
public struct VirtioFSMailbox: Sendable {
    public static let defaultShareTag = "faber-mailbox"
    public static let defaultMaxReadBytes = 16 * 1024 * 1024

    public let rootDirectory: URL
    public let shareTag: String

    private static let identifierRegex = try! NSRegularExpression(pattern: "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")

    public init(rootDirectory: URL, shareTag: String = VirtioFSMailbox.defaultShareTag) throws {
        let trimmedTag = shareTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTag.isEmpty, trimmedTag.utf8.count <= 36 else {
            throw LiveRuntimeError.invalidInput(
                "Invalid virtio-fs share tag '\(shareTag)': must be 1...36 UTF-8 bytes."
            )
        }
        self.rootDirectory = rootDirectory.standardizedFileURL
        self.shareTag = trimmedTag
    }

    public var requestsDirectory: URL {
        rootDirectory.appendingPathComponent("requests", isDirectory: true)
    }

    public var responsesDirectory: URL {
        rootDirectory.appendingPathComponent("responses", isDirectory: true)
    }

    public var artifactsDirectory: URL {
        rootDirectory.appendingPathComponent("artifacts", isDirectory: true)
    }

    /// Creates `rootDirectory`, `requests/`, `responses/`, and `artifacts/`, rejecting symlinks.
    public func initializeDirectories() throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: rootDirectory.path) {
            try assertNotSymlink(atPath: rootDirectory.path)
        } else {
            do {
                try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
            } catch {
                throw LiveRuntimeError.ioFailed(
                    "Failed to create mailbox root '\(rootDirectory.path)': \(error.localizedDescription)"
                )
            }
        }
        try assertNotSymlink(atPath: rootDirectory.path)

        for subdir in ["requests", "responses", "artifacts"] {
            let subURL = try resolveSafeURL(relativePath: subdir)
            if fm.fileExists(atPath: subURL.path) {
                try assertNotSymlink(atPath: subURL.path)
            } else {
                do {
                    try fm.createDirectory(at: subURL, withIntermediateDirectories: false)
                } catch {
                    throw LiveRuntimeError.ioFailed(
                        "Failed to create mailbox directory '\(subURL.path)': \(error.localizedDescription)"
                    )
                }
            }
        }
    }

    /// Resolves a relative path strictly inside `rootDirectory`, rejecting path traversal and symlinks.
    public func resolveSafeURL(relativePath: String) throws -> URL {
        guard !relativePath.isEmpty else {
            throw LiveRuntimeError.invalidInput("Mailbox relative path must not be empty.")
        }
        if relativePath.hasPrefix("/") || relativePath.hasPrefix("~") {
            throw LiveRuntimeError.invalidInput("Mailbox path '\(relativePath)' must be relative, not absolute.")
        }
        if relativePath.contains("\\") {
            throw LiveRuntimeError.invalidInput("Mailbox path '\(relativePath)' must not contain backslashes.")
        }
        if relativePath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
            throw LiveRuntimeError.invalidInput("Mailbox path '\(relativePath)' contains NUL or control characters.")
        }

        let rawComponents = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        var cleanComponents: [String] = []
        for part in rawComponents {
            let segment = String(part)
            if segment.isEmpty || segment == "." || segment == ".." {
                throw LiveRuntimeError.invalidInput(
                    "Mailbox path '\(relativePath)' contains forbidden traversal or empty segment '\(segment)'."
                )
            }
            cleanComponents.append(segment)
        }

        try assertNotSymlink(atPath: rootDirectory.path)
        let canonicalRoot = try canonicalRealPath(rootDirectory.path)

        var cursor = URL(fileURLWithPath: canonicalRoot, isDirectory: true)
        for segment in cleanComponents {
            cursor.appendPathComponent(segment, isDirectory: false)
            // Check lstat on every existing component to block intermediate or leaf symlinks.
            var st = stat()
            if lstat(cursor.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw LiveRuntimeError.invalidInput(
                        "Mailbox security violation: symlink detected at '\(relativePath)'."
                    )
                }
                let canonicalCurrent = try canonicalRealPath(cursor.path)
                guard isPathContained(canonicalCurrent, withinRoot: canonicalRoot) else {
                    throw LiveRuntimeError.invalidInput(
                        "Mailbox security violation: '\(relativePath)' escaped root containment."
                    )
                }
            }
        }

        // Verify the parent directory realpath is contained if it exists.
        let parentPath = cursor.deletingLastPathComponent().path
        var parentStat = stat()
        if lstat(parentPath, &parentStat) == 0 {
            if (parentStat.st_mode & S_IFMT) == S_IFLNK {
                throw LiveRuntimeError.invalidInput(
                    "Mailbox security violation: parent directory of '\(relativePath)' is a symlink."
                )
            }
            let canonicalParent = try canonicalRealPath(parentPath)
            guard isPathContained(canonicalParent, withinRoot: canonicalRoot) else {
                throw LiveRuntimeError.invalidInput(
                    "Mailbox security violation: parent directory of '\(relativePath)' escaped root containment."
                )
            }
        }

        return cursor
    }

    /// Atomically writes `data` to `relativePath` using `O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW` + `rename`.
    public func writeFileAtomically(relativePath: String, data: Data) throws -> URL {
        let targetURL = try resolveSafeURL(relativePath: relativePath)
        let parentURL = targetURL.deletingLastPathComponent()
        try assertNotSymlink(atPath: parentURL.path)

        // Ensure target itself is not an existing symlink.
        var existingStat = stat()
        if lstat(targetURL.path, &existingStat) == 0 {
            if (existingStat.st_mode & S_IFMT) == S_IFLNK {
                throw LiveRuntimeError.invalidInput(
                    "Mailbox security violation: refusing to overwrite symlink at '\(relativePath)'."
                )
            }
        }

        let tempName = ".tmp-\(UUID().uuidString.lowercased())"
        let tempURL = parentURL.appendingPathComponent(tempName, isDirectory: false)

        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, mode_t(0o600))
        guard fd >= 0 else {
            let errStr = String(cString: strerror(errno))
            throw LiveRuntimeError.ioFailed("Failed to create temp mailbox file '\(tempURL.path)': \(errStr)")
        }

        var closed = false
        defer {
            if !closed {
                _ = close(fd)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress else { return }
            var totalWritten = 0
            while totalWritten < rawBuffer.count {
                let written = Darwin.write(fd, basePtr.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                if written < 0 {
                    if errno == EINTR { continue }
                    let errStr = String(cString: strerror(errno))
                    _ = unlink(tempURL.path)
                    throw LiveRuntimeError.ioFailed("Failed writing mailbox file '\(relativePath)': \(errStr)")
                }
                totalWritten += written
            }
        }

        _ = fsync(fd)
        _ = close(fd)
        closed = true

        // Re-verify target is still not a symlink right before atomic rename.
        var recheckStat = stat()
        if lstat(targetURL.path, &recheckStat) == 0, (recheckStat.st_mode & S_IFMT) == S_IFLNK {
            _ = unlink(tempURL.path)
            throw LiveRuntimeError.invalidInput(
                "Mailbox security violation: symlink appeared at '\(relativePath)' before rename."
            )
        }

        guard rename(tempURL.path, targetURL.path) == 0 else {
            let errStr = String(cString: strerror(errno))
            _ = unlink(tempURL.path)
            throw LiveRuntimeError.ioFailed("Failed to atomically commit mailbox file '\(relativePath)': \(errStr)")
        }

        return targetURL
    }

    /// Reads `relativePath` safely using `O_RDONLY | O_NOFOLLOW` and verifying `S_IFREG`.
    public func readFileSafely(relativePath: String, maxBytes: Int = VirtioFSMailbox.defaultMaxReadBytes) throws -> Data {
        let targetURL = try resolveSafeURL(relativePath: relativePath)
        let fd = open(targetURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP {
                throw LiveRuntimeError.invalidInput(
                    "Mailbox security violation: O_NOFOLLOW rejected symlink at '\(relativePath)'."
                )
            }
            let errStr = String(cString: strerror(errno))
            throw LiveRuntimeError.ioFailed("Failed to open mailbox file '\(relativePath)': \(errStr)")
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            let errStr = String(cString: strerror(errno))
            throw LiveRuntimeError.ioFailed("Failed to fstat mailbox file '\(relativePath)': \(errStr)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw LiveRuntimeError.invalidInput(
                "Mailbox security violation: '\(relativePath)' is not a regular file."
            )
        }
        if st.st_size > maxBytes {
            throw LiveRuntimeError.invalidInput(
                "Mailbox file '\(relativePath)' exceeds maximum allowed size (\(maxBytes) bytes)."
            )
        }

        var result = Data()
        let chunkSize = 65_536
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let bytesRead = Darwin.read(fd, &buffer, chunkSize)
            if bytesRead < 0 {
                if errno == EINTR { continue }
                let errStr = String(cString: strerror(errno))
                throw LiveRuntimeError.ioFailed("Failed reading mailbox file '\(relativePath)': \(errStr)")
            }
            if bytesRead == 0 { break }
            if result.count + bytesRead > maxBytes {
                throw LiveRuntimeError.invalidInput(
                    "Mailbox file '\(relativePath)' exceeded maximum read limit (\(maxBytes) bytes)."
                )
            }
            result.append(contentsOf: buffer[0..<bytesRead])
        }
        return result
    }

    // MARK: - High-Level Request / Response Helpers

    public func enqueueRequest(_ request: MailboxRequest) throws -> URL {
        try validateIdentifier(request.id, field: "request.id")
        try initializeDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(request)
        return try writeFileAtomically(relativePath: "requests/\(request.id).json", data: data)
    }

    public func writeResponse(_ response: MailboxResponse) throws -> URL {
        try validateIdentifier(response.requestId, field: "response.requestId")
        try initializeDirectories()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(response)
        return try writeFileAtomically(relativePath: "responses/\(response.requestId).json", data: data)
    }

    public func readResponse(requestId: String) throws -> MailboxResponse? {
        try validateIdentifier(requestId, field: "requestId")
        let rel = "responses/\(requestId).json"
        let url = try resolveSafeURL(relativePath: rel)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try readFileSafely(relativePath: rel)
        do {
            return try JSONDecoder().decode(MailboxResponse.self, from: data)
        } catch {
            throw LiveRuntimeError.invalidInput(
                "Malformed JSON in mailbox response '\(rel)': \(error.localizedDescription)"
            )
        }
    }

    public func waitForResponse(
        requestId: String,
        timeoutSeconds: TimeInterval = 5.0,
        pollIntervalSeconds: TimeInterval = 0.05
    ) throws -> MailboxResponse? {
        try validateIdentifier(requestId, field: "requestId")
        let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))
        let step = max(0.01, pollIntervalSeconds)
        while true {
            if let response = try readResponse(requestId: requestId) {
                return response
            }
            if Date() >= deadline {
                return nil
            }
            Thread.sleep(forTimeInterval: step)
        }
    }

    public func listPendingRequests() throws -> [MailboxRequest] {
        try initializeDirectories()
        let entries = try FileManager.default.contentsOfDirectory(atPath: requestsDirectory.path).sorted()
        var decoded: [MailboxRequest] = []
        let decoder = JSONDecoder()
        for entry in entries where entry.hasSuffix(".json") && !entry.hasPrefix(".") {
            let data = try readFileSafely(relativePath: "requests/\(entry)")
            if let req = try? decoder.decode(MailboxRequest.self, from: data) {
                decoded.append(req)
            }
        }
        return decoded
    }

    // MARK: - Private Security Helpers

    private func validateIdentifier(_ id: String, field: String) throws {
        let range = NSRange(id.startIndex..<id.endIndex, in: id)
        guard Self.identifierRegex.firstMatch(in: id, options: [], range: range) != nil else {
            throw LiveRuntimeError.invalidInput(
                "Invalid mailbox \(field) '\(id)': must match ^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$."
            )
        }
    }

    private func assertNotSymlink(atPath path: String) throws {
        var st = stat()
        if lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw LiveRuntimeError.invalidInput(
                "Mailbox security violation: '\(path)' is a symbolic link."
            )
        }
    }

    private func canonicalRealPath(_ path: String) throws -> String {
        guard let resolved = realpath(path, nil) else {
            let errStr = String(cString: strerror(errno))
            throw LiveRuntimeError.ioFailed("Failed to resolve canonical path for '\(path)': \(errStr)")
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func isPathContained(_ candidate: String, withinRoot root: String) -> Bool {
        if candidate == root {
            return true
        }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return candidate.hasPrefix(prefix)
    }
}

// MARK: - Optional gvproxy Network Configuration Model

/// Host-to-guest port forward rule for `gvproxy` (gvisor-tap-vsock).
public struct GVProxyPortForward: Codable, Equatable, Hashable, Sendable {
    public let hostAddress: String
    public let hostPort: Int
    public let guestPort: Int
    public let protocolKind: String

    public init(
        hostAddress: String = "127.0.0.1",
        hostPort: Int,
        guestPort: Int,
        protocolKind: String = "tcp"
    ) {
        self.hostAddress = hostAddress
        self.hostPort = hostPort
        self.guestPort = guestPort
        self.protocolKind = protocolKind
    }

    public func validate() throws {
        guard (1...65_535).contains(hostPort), (1...65_535).contains(guestPort) else {
            throw LiveRuntimeError.invalidInput(
                "Invalid gvproxy port forward (\(hostPort) -> \(guestPort)): ports must be in 1...65535."
            )
        }
        let proto = protocolKind.lowercased()
        guard proto == "tcp" || proto == "udp" else {
            throw LiveRuntimeError.invalidInput(
                "Invalid gvproxy protocol '\(protocolKind)': expected 'tcp' or 'udp'."
            )
        }
        let cleanAddr = hostAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAddr.isEmpty, cleanAddr.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw LiveRuntimeError.invalidInput("Invalid gvproxy host address '\(hostAddress)'.")
        }
    }
}

/// Optional `gvproxy` (gvisor-tap-vsock) userspace networking configuration for VZ Linux/macOS guests.
public struct GVProxyNetworkConfig: Codable, Equatable, Hashable, Sendable {
    public let socketPath: String
    public let subnetCIDR: String
    public let gatewayIP: String
    public let guestIP: String
    public let dnsSearchDomains: [String]
    public let forwards: [GVProxyPortForward]
    public let mtu: Int
    public let sshPort: Int?

    public init(
        socketPath: String,
        subnetCIDR: String = "198.18.127.0/24",
        gatewayIP: String = "198.18.127.1",
        guestIP: String = "198.18.127.2",
        dnsSearchDomains: [String] = [],
        forwards: [GVProxyPortForward] = [],
        mtu: Int = 1500,
        sshPort: Int? = 2222
    ) {
        self.socketPath = socketPath
        self.subnetCIDR = subnetCIDR
        self.gatewayIP = gatewayIP
        self.guestIP = guestIP
        self.dnsSearchDomains = dnsSearchDomains
        self.forwards = forwards
        self.mtu = mtu
        self.sshPort = sshPort
    }

    public func validate() throws {
        let trimmedSocket = socketPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSocket.isEmpty,
              !trimmedSocket.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw LiveRuntimeError.invalidInput("Invalid gvproxy socket path '\(socketPath)'.")
        }
        guard (576...9000).contains(mtu) else {
            throw LiveRuntimeError.invalidInput("Invalid gvproxy MTU \(mtu): expected 576...9000.")
        }
        if let sshPort, !(1...65_535).contains(sshPort) {
            throw LiveRuntimeError.invalidInput("Invalid gvproxy sshPort \(sshPort): expected 1...65535.")
        }
        for fwd in forwards {
            try fwd.validate()
        }
    }

    /// Builds a deterministic argv `RuntimeCommandSpec` for launching `gvproxy` (locally or over SSH).
    public func buildCommandSpec(
        gvproxyExecutable: String = "gvproxy",
        host: String? = nil
    ) throws -> RuntimeCommandSpec {
        try validate()
        var args: [String] = [
            "-listen-vfkit", "unixgram://\(socketPath)",
            "-mtu", "\(mtu)",
        ]
        if let sshPort {
            args.append(contentsOf: ["-ssh-port", "\(sshPort)"])
        }
        for fwd in forwards {
            args.append(contentsOf: [
                "-forward",
                "\(fwd.hostAddress):\(fwd.hostPort):\(guestIP):\(fwd.guestPort)",
            ])
        }
        let localSpec = RuntimeCommandSpec(executable: gvproxyExecutable, arguments: args)
        return try SSHCommandBuilder.wrap(localSpec, host: host)
    }
}
