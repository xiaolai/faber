import Darwin
import FaberProtocol
import Foundation

// MARK: - Optional LAN Golden Cache Pull Over SSH

public struct LANGoldenCacheSource: Codable, Equatable, Sendable {
    public let host: String
    public let remotePath: String
    public let expectedSHA256: String
    public let port: Int?
    public let proxyJump: String?

    public init(
        host: String,
        remotePath: String,
        expectedSHA256: String,
        port: Int? = nil,
        proxyJump: String? = nil
    ) {
        self.host = host
        self.remotePath = remotePath
        self.expectedSHA256 = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.port = port
        self.proxyJump = proxyJump
    }
}

public struct LANGoldenCachePullReceipt: Codable, Equatable, Sendable {
    public let ok: Bool
    public let host: String
    public let remotePath: String
    public let destinationPath: String
    public let sha256: String?
    public let cacheHit: Bool
    public let dryRun: Bool
    public let command: String?
    public let detail: String

    public init(
        ok: Bool,
        host: String,
        remotePath: String,
        destinationPath: String,
        sha256: String? = nil,
        cacheHit: Bool = false,
        dryRun: Bool = false,
        command: String? = nil,
        detail: String
    ) {
        self.ok = ok
        self.host = host
        self.remotePath = remotePath
        self.destinationPath = destinationPath
        self.sha256 = sha256
        self.cacheHit = cacheHit
        self.dryRun = dryRun
        self.command = command
        self.detail = detail
    }
}

/// Pulls a SHA-256-verified golden VM image from a paired LAN SSH peer into local VM cache.
/// Never overwrites a valid matching cache, never accepts symlinks, and rejects bad SHA-256 fail-closed.
public struct LANGoldenCachePuller: Sendable {
    public let executor: any RuntimeCommandExecutor

    public init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor()) {
        self.executor = executor
    }

    public func pull(
        source: LANGoldenCacheSource,
        to destinationURL: URL,
        dryRun: Bool = false
    ) throws -> LANGoldenCachePullReceipt {
        let conn = try SSHConnectionSpec.parse(source.host, explicitPort: source.port, explicitProxyJump: source.proxyJump)
        let safeRemotePath = try RuntimeInputSanitizer.validateArtifactPath(source.remotePath)
        guard source.expectedSHA256.count == 64, source.expectedSHA256.allSatisfy(\.isHexDigit) else {
            throw DownloadError.invalidSHA256(source.expectedSHA256)
        }
        let destination = destinationURL.standardizedFileURL
        guard !Self.isSymlink(destination) else {
            throw DownloadError.symlinkRefused(destination.path)
        }

        // Detect-before-pull: skip SSH transfer when local copy already matches verified SHA-256.
        if FileManager.default.fileExists(atPath: destination.path),
           let digest = try? TargetProvisioner.sha256File(destination),
           digest == source.expectedSHA256 {
            return LANGoldenCachePullReceipt(
                ok: true,
                host: conn.canonicalHostString,
                remotePath: safeRemotePath,
                destinationPath: destination.path,
                sha256: digest,
                cacheHit: true,
                dryRun: dryRun,
                detail: "Local golden cache already matches expected SHA-256; skipped LAN pull."
            )
        }

        let partURL = destination.deletingLastPathComponent()
            .appendingPathComponent(".downloads", isDirectory: true)
            .appendingPathComponent("\(destination.lastPathComponent).part", isDirectory: false)
        guard !Self.isSymlink(partURL) else {
            throw DownloadError.symlinkRefused(partURL.path)
        }
        let scpSpec = Self.buildSCPCommand(target: conn, remotePath: safeRemotePath, localPartPath: partURL.path)

        if dryRun {
            return LANGoldenCachePullReceipt(
                ok: true,
                host: conn.canonicalHostString,
                remotePath: safeRemotePath,
                destinationPath: destination.path,
                sha256: source.expectedSHA256,
                cacheHit: false,
                dryRun: true,
                command: scpSpec.displayString,
                detail: "Planned BatchMode SSH golden cache pull with SHA-256 verification."
            )
        }

        let fm = FileManager.default
        try fm.createDirectory(at: partURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        let out = try executor.execute(scpSpec)
        guard out.exitCode == 0 else {
            try? fm.removeItem(at: partURL)
            let stderr = SecretRedactor().logField(
                out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines),
                maxBytes: 256
            )
            return LANGoldenCachePullReceipt(
                ok: false,
                host: conn.canonicalHostString,
                remotePath: safeRemotePath,
                destinationPath: destination.path,
                command: scpSpec.displayString,
                detail: stderr.isEmpty ? "LAN golden pull failed (exit \(out.exitCode))." : "LAN golden pull failed: \(stderr)"
            )
        }

        guard fm.fileExists(atPath: partURL.path), !Self.isSymlink(partURL) else {
            return LANGoldenCachePullReceipt(
                ok: false,
                host: conn.canonicalHostString,
                remotePath: safeRemotePath,
                destinationPath: destination.path,
                command: scpSpec.displayString,
                detail: "LAN golden pull reported success, but staged .part file is missing."
            )
        }

        let actualSHA = try TargetProvisioner.sha256File(partURL)
        guard actualSHA == source.expectedSHA256 else {
            try? fm.removeItem(at: partURL)
            throw DownloadError.checksumMismatch(expected: source.expectedSHA256, actual: actualSHA)
        }

        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: partURL)
        } else {
            try fm.moveItem(at: partURL, to: destination)
        }
        _ = chmod(destination.path, 0o644)
        let sidecar = URL(fileURLWithPath: destination.path + ".sha256")
        try Data("\(actualSHA)  \(destination.lastPathComponent)\n".utf8).write(to: sidecar, options: .atomic)
        _ = chmod(sidecar.path, 0o644)

        return LANGoldenCachePullReceipt(
            ok: true,
            host: conn.canonicalHostString,
            remotePath: safeRemotePath,
            destinationPath: destination.path,
            sha256: actualSHA,
            cacheHit: false,
            dryRun: false,
            command: scpSpec.displayString,
            detail: "Pulled and SHA-256-verified golden cache from '\(conn.canonicalHostString)'."
        )
    }

    /// Read-only BatchMode SSH probe returning verified `*.qcow2.zst` files that have `.sha256` sidecars.
    public func listRemoteGoldenImages(
        host: String,
        remoteDirectory: String = "~/.faber/vms/windows",
        port: Int? = nil,
        proxyJump: String? = nil
    ) -> [LANGoldenCacheSource] {
        guard let conn = try? SSHConnectionSpec.parse(host, explicitPort: port, explicitProxyJump: proxyJump) else {
            return []
        }
        let trimmedDir = remoteDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDir.isEmpty,
              !trimmedDir.unicodeScalars.contains(where: { $0.value == 0 || $0.value == 10 || $0.value == 13 }),
              !trimmedDir.split(separator: "/").contains("..") else {
            return []
        }
        let dirExpr: String
        if trimmedDir == "~" {
            dirExpr = "\"$HOME\""
        } else if trimmedDir.hasPrefix("~/") {
            let rel = String(trimmedDir.dropFirst(2))
            dirExpr = "\"$HOME\"/" + SSHCommandBuilder.shellQuote(rel)
        } else {
            dirExpr = SSHCommandBuilder.shellQuote(trimmedDir)
        }
        let script = """
        dir=\(dirExpr)
        [ -d "$dir" ] || exit 0
        for f in "$dir"/*.qcow2.zst; do
          [ -f "$f" ] && [ ! -L "$f" ] && [ -f "$f.sha256" ] || continue
          sum=$(awk '{print $1}' "$f.sha256")
          echo "$f|$sum"
        done
        """
        let spec = SSHCommandBuilder.wrapRawCommand(script, target: conn)
        guard let out = try? executor.execute(spec), out.exitCode == 0 else {
            return []
        }
        return out.stdoutString
            .split(whereSeparator: \.isNewline)
            .compactMap { line -> LANGoldenCacheSource? in
                let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return nil }
                let path = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let sha = parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard sha.count == 64, sha.allSatisfy(\.isHexDigit),
                      (try? RuntimeInputSanitizer.validateArtifactPath(path)) != nil else {
                    return nil
                }
                return LANGoldenCacheSource(host: conn.canonicalHostString, remotePath: path, expectedSHA256: sha, port: port, proxyJump: proxyJump)
            }
    }

    public static func buildSCPCommand(
        target: SSHConnectionSpec,
        remotePath: String,
        localPartPath: String
    ) -> RuntimeCommandSpec {
        var args: [String] = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ControlMaster=auto",
            "-o", "ControlPersist=\(SSHCommandBuilder.controlPersistDuration)",
            "-o", "ControlPath=\(SSHCommandBuilder.controlPathTemplate)",
        ]
        if let port = target.port {
            args += ["-P", "\(port)"]
        }
        if let jump = target.proxyJump {
            args += ["-J", jump]
        }
        args += ["--", "\(target.host):\(remotePath)", localPartPath]
        return RuntimeCommandSpec(executable: "/usr/bin/scp", arguments: args)
    }

    private static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }
}
