import CryptoKit
import Darwin
import Foundation

/// Immutable, file-backed objects under ~/.faber/artifacts/sha256.
public struct ArtifactStore: Sendable {
    public enum Failure: Error, LocalizedError {
        case invalidDigest
        case corruptObject

        public var errorDescription: String? {
            switch self {
            case .invalidDigest:
                return "Artifact digest must be a 64-character lowercase SHA-256 hex string."
            case .corruptObject:
                return "Artifact object is missing or failed integrity verification."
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

    public func read(_ digest: String) throws -> Data {
        try withDirectory(for: digest, create: false) { try read(digest, in: $0) }
    }

    private func read(_ digest: String, in directory: Int32) throws -> Data {
        let fd = openat(directory, digest, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ioError }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure.corruptObject }
        let data = try file.readToEnd() ?? Data()
        guard Self.sha256(data) == digest else { throw Failure.corruptObject }
        return data
    }
}
