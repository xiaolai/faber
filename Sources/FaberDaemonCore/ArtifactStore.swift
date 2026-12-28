import CryptoKit
import Darwin
import Foundation

/// Immutable, file-backed objects under ~/.faber/artifacts/sha256.
public struct ArtifactStore: Sendable {
    public enum Failure: Error, LocalizedError {
        case invalidDigest
        case corruptObject
        case objectTooLarge

        public var errorDescription: String? {
            switch self {
            case .invalidDigest:
                return "Artifact digest must be a 64-character lowercase SHA-256 hex string."
            case .corruptObject:
                return "Artifact object is missing or failed integrity verification."
            case .objectTooLarge:
                return "Artifact object exceeds the maximum allowed byte limit."
            }
        }
    }

    private let root: URL

    public init(root: URL) { self.root = root }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func shards(for digest: String) throws -> [String] {
        guard digest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { throw Failure.invalidDigest }
        return [String(digest.prefix(2)), String(digest.dropFirst(2).prefix(2))]
    }

    public func url(for digest: String) throws -> URL {
        try shards(for: digest).reduce(root) { $0.appendingPathComponent($1) }.appendingPathComponent(digest)
    }

    private var ioError: POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    // Keep the shard directory open through publication. Neither a symlink nor
    // a concurrent directory swap may redirect a staged object elsewhere.
    private func withDirectory<T>(for digest: String, create: Bool, body: (Int32) throws -> T) throws -> T {
        let components = try shards(for: digest)
        if create {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        var fd = open(root.path, flags)
        guard fd >= 0 else { throw ioError }
        defer { close(fd) }
        for shard in components {
            if create && mkdirat(fd, shard, 0o700) != 0 && errno != EEXIST { throw ioError }
            let next = openat(fd, shard, flags)
            guard next >= 0 else { throw ioError }
            close(fd)
            fd = next
        }
        return try body(fd)
    }

    public func exists(_ digest: String) -> Bool {
        guard let target = try? url(for: digest) else { return false }
        var info = stat()
        return lstat(target.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    @discardableResult
    public func put(_ data: Data) throws -> String {
        try put(data, knownDigest: Self.sha256(data))
    }

    /// Internal fast path storing `data` with a digest already computed from the same bytes.
    /// Always verifies integrity of any pre-existing object so corrupt files fail closed.
    @discardableResult
    func put(_ data: Data, knownDigest digest: String) throws -> String {
        assert(Self.sha256(data) == digest, "knownDigest mismatch in ArtifactStore.put")
        try withDirectory(for: digest, create: true) { directory in
            let staging = ".\(UUID().uuidString)"
            let fd = openat(directory, staging, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o400)
            guard fd >= 0 else { throw ioError }
            defer { unlinkat(directory, staging, 0) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try file.write(contentsOf: data)
            try file.close()
            // Atomically publish a complete inode, never replacing another writer's object.
            if linkat(directory, staging, directory, digest, 0) != 0 {
                guard errno == EEXIST else { throw ioError }
                _ = try read(digest, in: directory)
            }
        }
        return digest
    }

    public func read(_ digest: String, maxBytes: Int? = nil) throws -> Data {
        try withDirectory(for: digest, create: false) { try read(digest, in: $0, maxBytes: maxBytes) }
    }

    private func read(_ digest: String, in directory: Int32, maxBytes: Int? = nil) throws -> Data {
        let fd = openat(directory, digest, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ioError }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            throw Failure.corruptObject
        }
        if let maxBytes {
            guard maxBytes >= 0, info.st_size <= Int64(maxBytes) else {
                throw Failure.objectTooLarge
            }
        }
        let data = try Self.readAll(fd: fd, maxBytes: maxBytes)
        guard Self.sha256(data) == digest else { throw Failure.corruptObject }
        return data
    }

    /// Reads an already-opened regular-file descriptor in a bounded loop with `EINTR` retry.
    static func readAll(fd: Int32, maxBytes: Int? = nil) throws -> Data {
        if let maxBytes, maxBytes < 0 { throw Failure.objectTooLarge }
        var data = Data()
        let chunkSize = 65_536
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            let toRead: Int
            if let maxBytes {
                if data.count > maxBytes { throw Failure.objectTooLarge }
                let allowed = maxBytes - data.count
                toRead = min(chunkSize, allowed == Int.max ? chunkSize : allowed + 1)
            } else {
                toRead = chunkSize
            }
            let n = Darwin.read(fd, &buffer, toRead)
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if n == 0 { break }
            if let maxBytes, n > maxBytes - data.count {
                throw Failure.objectTooLarge
            }
            data.append(contentsOf: buffer[0..<n])
        }
        return data
    }

    /// Opens a mutable path safely (`O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC`), verifies `S_IFREG` via `fstat`,
    /// and reads at most `maxBytes` directly from the descriptor to eliminate path TOCTOU races.
    static func readRegularFile(at path: String, maxBytes: Int? = nil) throws -> (data: Data, stat: stat) {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else {
            throw Failure.corruptObject
        }
        if let maxBytes {
            guard maxBytes >= 0, info.st_size <= Int64(maxBytes) else {
                throw Failure.objectTooLarge
            }
        }
        return (try readAll(fd: fd, maxBytes: maxBytes), info)
    }

    /// Reads up to `maxBytes` prefix bytes from a regular file safely without following symlinks or blocking on FIFOs.
    static func readRegularFilePrefix(at path: String, maxBytes: Int) throws -> Data {
        guard maxBytes >= 0 else { throw Failure.objectTooLarge }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw Failure.corruptObject
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: min(max(maxBytes, 1), 65_536))
        while data.count < maxBytes {
            let n = Darwin.read(fd, &buffer, min(buffer.count, maxBytes - data.count))
            if n < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        return data
    }
}
