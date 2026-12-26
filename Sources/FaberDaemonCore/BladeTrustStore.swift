import CryptoKit
import Darwin
import FaberProtocol
import Foundation

/// Pin verification status for a discovered blade relative to `trusted-blades.json`.
public enum BladePinStatus: String, Codable, Equatable, Sendable {
    case pinned
    case unpinned
    case drifted
    case legacy
}

/// Errors produced when computing Merkle directory digests or managing blade trust pins.
public enum BladeTrustError: Error, LocalizedError, Equatable, Sendable {
    case invalidBladeID(String)
    case directoryMissing(String)
    case symlinkEscape(String)
    case unsupportedEntry(String)
    case fileLimitExceeded(maxFiles: Int)
    case byteLimitExceeded(maxBytes: UInt64)
    case legacyPin(bladeId: String)
    case readFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBladeID(let id):
            return "Invalid blade identifier '\(id)'."
        case .directoryMissing(let path):
            return "Blade directory not found or not a directory: '\(path)'."
        case .symlinkEscape(let path):
            return "Symlink escapes blade directory root: '\(path)'."
        case .unsupportedEntry(let path):
            return "Unsupported special file (FIFO/socket/device) in blade directory: '\(path)'."
        case .fileLimitExceeded(let maxFiles):
            return "Blade directory exceeds max file count (\(maxFiles))."
        case .byteLimitExceeded(let maxBytes):
            return "Blade directory exceeds max total size (\(maxBytes) bytes)."
        case .legacyPin(let id):
            return "Blade '\(id)' uses a legacy single-file SHA-256 pin. Re-pin with faber plugin trust \(id)."
        case .readFailed(let detail):
            return "Failed to read blade entry: \(detail)"
        }
    }
}

/// Deterministic Merkle directory SHA-256 digest (`merkle-v1:<hex64>`).
///
/// Walks the entire blade directory recursively, skips only `__pycache__` and `.DS_Store`,
/// rejects any symlink whose resolved target escapes the directory root, rejects
/// FIFOs/sockets/devices, enforces bounded file and byte caps, sorts entries strictly
/// by POSIX UTF-8 relative path, and hashes:
///   leaf = SHA256("F:" + relPath + "\0" + fileSize + "\0" + fileBytes)
///   root = SHA256("faber-blade-merkle-v1\n" + join(relPath + ":" + leafHex + "\n"))
public enum BladeMerkleDigest {
    public static let prefix = "merkle-v1:"
    public static let defaultMaxFiles = 1_024
    public static let defaultMaxBytes: UInt64 = 64 * 1_024 * 1_024
    public static let skippedNames: Set<String> = ["__pycache__", ".DS_Store"]

    public static func isCanonicalPin(_ value: String) -> Bool {
        guard value.hasPrefix(prefix) else { return false }
        let hex = value.dropFirst(prefix.count)
        return isHex64(hex)
    }

    public static func isLegacyPin(_ value: String) -> Bool {
        isHex64(value[...])
    }

    private static func isHex64(_ slice: Substring) -> Bool {
        guard slice.count == 64 else { return false }
        return slice.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39)
                || (byte >= 0x61 && byte <= 0x66)
                || (byte >= 0x41 && byte <= 0x46)
        }
    }

    public static func isValidBladeID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64, !id.contains(".."), !id.contains("/"), !id.contains("\\"), !id.utf8.contains(0) else {
            return false
        }
        let utf8 = Array(id.utf8)
        guard let first = utf8.first, first >= 0x61 && first <= 0x7A else {
            return false
        }
        return utf8.allSatisfy { b in
            (b >= 0x61 && b <= 0x7A)
                || (b >= 0x30 && b <= 0x39)
                || b == 0x2E // '.'
                || b == 0x5F // '_'
                || b == 0x2D // '-'
        }
    }

    public static func computeDirectoryDigest(
        directory: URL,
        maxFiles: Int = defaultMaxFiles,
        maxBytes: UInt64 = defaultMaxBytes
    ) throws -> String {
        guard let rootReal = realPath(of: directory.path) else {
            throw BladeTrustError.directoryMissing(directory.path)
        }
        var rootStat = stat()
        guard lstat(rootReal, &rootStat) == 0, (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            throw BladeTrustError.directoryMissing(directory.path)
        }
        let rootPrefix = rootReal.hasSuffix("/") ? rootReal : rootReal + "/"

        var entries: [(relPath: String, leafHex: String)] = []
        var totalFiles = 0
        var totalBytes: UInt64 = 0
        var visitedDirs: Set<String> = [rootReal]

        func walk(currentDirPath: String, relPrefix: String) throws {
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: currentDirPath)
            } catch {
                throw BladeTrustError.readFailed("Unable to list '\(currentDirPath)': \(error.localizedDescription)")
            }
            for name in names.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
                if skippedNames.contains(name) { continue }
                let fullPath = currentDirPath == "/" ? "/\(name)" : "\(currentDirPath)/\(name)"
                let relPath = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"

                var lst = stat()
                guard lstat(fullPath, &lst) == 0 else {
                    throw BladeTrustError.readFailed("lstat failed for '\(relPath)' (errno=\(errno)).")
                }
                let fileType = lst.st_mode & S_IFMT
                var targetPath = fullPath
                var effectiveStat = lst

                if fileType == S_IFLNK {
                    guard let resolved = realPath(of: fullPath) else {
                        throw BladeTrustError.symlinkEscape(relPath)
                    }
                    guard resolved == rootReal || resolved.hasPrefix(rootPrefix) else {
                        throw BladeTrustError.symlinkEscape(relPath)
                    }
                    guard stat(resolved, &effectiveStat) == 0 else {
                        throw BladeTrustError.readFailed("stat failed for symlink target '\(relPath)' (errno=\(errno)).")
                    }
                    targetPath = resolved
                }

                let effType = effectiveStat.st_mode & S_IFMT
                switch effType {
                case S_IFDIR:
                    if fileType == S_IFLNK {
                        guard visitedDirs.insert(targetPath).inserted else { continue }
                    }
                    try walk(currentDirPath: targetPath, relPrefix: relPath)
                case S_IFREG:
                    totalFiles += 1
                    if totalFiles > maxFiles {
                        throw BladeTrustError.fileLimitExceeded(maxFiles: maxFiles)
                    }
                    let remaining = maxBytes >= totalBytes ? maxBytes - totalBytes : 0
                    let bytes = try readRegularFile(path: targetPath, relPath: relPath, expectedMax: remaining)
                    let actualSize = UInt64(bytes.count)
                    if actualSize > remaining {
                        throw BladeTrustError.byteLimitExceeded(maxBytes: maxBytes)
                    }
                    totalBytes += actualSize
                    let leafHex = hashLeaf(relPath: relPath, size: bytes.count, bytes: bytes)
                    entries.append((relPath: relPath, leafHex: leafHex))
                default:
                    throw BladeTrustError.unsupportedEntry(relPath)
                }
            }
        }

        try walk(currentDirPath: rootReal, relPrefix: "")
        entries.sort { $0.relPath.utf8.lexicographicallyPrecedes($1.relPath.utf8) }

        var rootHasher = SHA256()
        rootHasher.update(data: Data("faber-blade-merkle-v1\n".utf8))
        for entry in entries {
            rootHasher.update(data: Data("\(entry.relPath):\(entry.leafHex)\n".utf8))
        }
        let hex = rootHasher.finalize().map { String(format: "%02x", $0) }.joined()
        return "\(prefix)\(hex)"
    }

    private static func hashLeaf(relPath: String, size: Int, bytes: Data) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("F:".utf8))
        hasher.update(data: Data(relPath.utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: Data(String(size).utf8))
        hasher.update(data: Data([0]))
        hasher.update(data: bytes)
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func readRegularFile(path: String, relPath: String, expectedMax: UInt64) throws -> Data {
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            throw BladeTrustError.readFailed("open failed for '\(relPath)' (errno=\(errno)).")
        }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw BladeTrustError.unsupportedEntry(relPath)
        }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = buf.withUnsafeMutableBytes { ptr in
                Darwin.read(fd, ptr.baseAddress, ptr.count)
            }
            if n > 0 {
                let nextSize = UInt64(data.count) + UInt64(n)
                guard nextSize <= expectedMax else {
                    throw BladeTrustError.byteLimitExceeded(maxBytes: expectedMax)
                }
                data.append(contentsOf: buf[0..<n])
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw BladeTrustError.readFailed("read failed for '\(relPath)' (errno=\(errno)).")
            }
        }
        return data
    }

    public static func realPath(of path: String) -> String? {
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        guard let raw = realpath(path, nil) else { return nil }
        defer { free(raw) }
        return String(cString: raw)
    }

    public static func evaluatePinStatus(origin: String, digest: String?, pinned: String?) -> BladePinStatus {
        if origin == "builtin" {
            return digest != nil ? .pinned : .drifted
        }
        guard let pinned, !pinned.isEmpty else {
            return .unpinned
        }
        if isLegacyPin(pinned) {
            return .legacy
        }
        guard isCanonicalPin(pinned), let digest else {
            return .drifted
        }
        return pinned == digest ? .pinned : .drifted
    }
}

/// Atomic, locked trust store (`0o600` file, `0o700` dir) over `trusted-blades.json`.
public struct BladeTrustStore: Sendable {
    public let fileURL: URL
    private let store: AtomicLockedJSONStore<[String: String]>

    public init(fileURL: URL = FaberEnvironment.current.trustedBladesURL) {
        self.fileURL = fileURL.standardizedFileURL
        self.store = AtomicLockedJSONStore<[String: String]>(
            fileURL: self.fileURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
    }

    public func loadPins() -> [String: String] {
        (try? store.loadIfPresent()) ?? [:]
    }

    public func loadPinsStrict() throws -> [String: String] {
        try store.loadIfPresent() ?? [:]
    }

    public func pin(for bladeId: String) -> String? {
        loadPins()[bladeId]
    }

    @discardableResult
    public func trust(bladeId: String, directory: URL) throws -> String {
        guard BladeMerkleDigest.isValidBladeID(bladeId) else {
            throw BladeTrustError.invalidBladeID(bladeId)
        }
        let digest = try BladeMerkleDigest.computeDirectoryDigest(directory: directory)
        try store.update(default: [:]) { pins in
            pins[bladeId] = digest
        }
        return digest
    }

    @discardableResult
    public func untrust(bladeId: String) throws -> Bool {
        var removed = false
        try store.update(default: [:]) { pins in
            removed = pins.removeValue(forKey: bladeId) != nil
        }
        return removed
    }
}
