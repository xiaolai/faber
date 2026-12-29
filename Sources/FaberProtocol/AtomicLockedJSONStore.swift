import Darwin
import Foundation

/// Errors thrown by `AtomicLockedJSONStore` on symlink, non-regular-file, decode, or I/O failures.
public enum AtomicStoreError: Error, LocalizedError, Equatable, Sendable {
    case symlinkDisallowed(String)
    case notRegularFile(String)
    case unsafePath(String)
    case corruptState(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .symlinkDisallowed(let path):
            return "Symbolic link disallowed at '\(path)'"
        case .notRegularFile(let path):
            return "Path '\(path)' is not a regular file"
        case .unsafePath(let path):
            return "Unsafe path '\(path)'"
        case .corruptState(let detail):
            return "Corrupt JSON state: \(detail)"
        case .ioFailed(let detail):
            return "Atomic store I/O failed: \(detail)"
        }
    }
}

/// Process-local registry of daemon writer lease lock paths currently held by this process.
/// Allows `faberd` to distinguish its own lease from a foreign process holding `writer.lock`
/// (macOS `flock` is per-open-file-description, so reopening the lock file inside the same
/// process returns `EWOULDBLOCK`).
public enum FaberProcessLeases {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var heldPaths: Set<String> = []

    public static func markHeld(_ lockURL: URL) {
        let key = canonicalKey(lockURL)
        lock.withLock { _ = heldPaths.insert(key) }
    }

    public static func markReleased(_ lockURL: URL) {
        let key = canonicalKey(lockURL)
        lock.withLock { _ = heldPaths.remove(key) }
    }

    public static func isHeldByCurrentProcess(_ lockURL: URL) -> Bool {
        let key = canonicalKey(lockURL)
        return lock.withLock { heldPaths.contains(key) }
    }

    /// Returns `true` when `lockURL` is held via `flock(LOCK_EX)` by any process (including current).
    public static func isLeaseHeld(at lockURL: URL) -> Bool {
        if isHeldByCurrentProcess(lockURL) { return true }
        let fd = open(lockURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK || errno == EAGAIN
    }

    /// Returns `true` when `lockURL` is held via `flock(LOCK_EX)` by a *different* process.
    public static func isLeaseHeldByOtherProcess(at lockURL: URL) -> Bool {
        if isHeldByCurrentProcess(lockURL) { return false }
        return isLeaseHeld(at: lockURL)
    }

    /// Resolves the canonical `state/faber.db.writer.lock` URL for a given Faber data directory root.
    public static func writerLockURL(forDataRoot root: URL) -> URL {
        root.appendingPathComponent("state/faber.db.writer.lock", isDirectory: false).standardizedFileURL
    }

    private static func canonicalKey(_ url: URL) -> String {
        let std = url.standardizedFileURL.path
        if let real = realpath(std, nil) {
            defer { free(real) }
            return String(cString: real)
        }
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        if let realParent = realpath(parent, nil) {
            defer { free(realParent) }
            return String(cString: realParent) + "/" + url.lastPathComponent
        }
        return std
    }
}

/// Single-writer atomic locked JSON store enforcing Wave-5 invariants by construction:
/// 1. `O_NOFOLLOW` lock file with `flock(LOCK_EX)` / `flock(LOCK_SH)` retrying on `EINTR`.
/// 2. Symlink and non-regular-file rejection on both target and lock file (plus optional dangling-ancestor guard).
/// 3. Unique staging temp file in same directory + full write + `fchmod(mode)` (`0o600`) + file `fsync`
///    + atomic `renameat` + parent directory `fsync`.
public struct AtomicLockedJSONStore<T: Codable>: Sendable {
    public let fileURL: URL
    public let lockURL: URL
    public let mode: mode_t
    public let directoryMode: mode_t
    public let withoutEscapingSlashes: Bool
    public let rejectDanglingAncestors: Bool

    public init(
        fileURL: URL,
        lockURL: URL? = nil,
        mode: mode_t = 0o600,
        directoryMode: mode_t = 0o700,
        withoutEscapingSlashes: Bool = true,
        rejectDanglingAncestors: Bool = false
    ) {
        self.fileURL = fileURL.standardizedFileURL
        self.lockURL = (lockURL ?? self.fileURL.appendingPathExtension("lock")).standardizedFileURL
        self.mode = mode
        self.directoryMode = directoryMode
        self.withoutEscapingSlashes = withoutEscapingSlashes
        self.rejectDanglingAncestors = rejectDanglingAncestors
    }

    public func loadIfPresent() throws -> T? {
        try withLock(exclusive: false) {
            try readUnlocked()
        }
    }

    public func save(_ value: T) throws {
        try withLock(exclusive: true) {
            try writeUnlocked(value)
        }
    }

    @discardableResult
    public func update(default initial: @autoclosure () -> T, _ mutate: (inout T) throws -> Void) throws -> T {
        try withLock(exclusive: true) {
            var current = try readUnlocked() ?? initial()
            try mutate(&current)
            try writeUnlocked(current)
            return current
        }
    }

    @discardableResult
    public func updateIfPresent(_ mutate: (inout T) throws -> Void) throws -> T? {
        try withLock(exclusive: true) {
            guard var current = try readUnlocked() else { return nil }
            try mutate(&current)
            try writeUnlocked(current)
            return current
        }
    }

    public func withLock<R>(exclusive: Bool = true, _ body: () throws -> R) throws -> R {
        let lockDir = lockURL.deletingLastPathComponent()
        if rejectDanglingAncestors {
            try Self.rejectDanglingAncestorSymlinks(of: lockDir)
        }
        if exclusive {
            try FileManager.default.createDirectory(
                at: lockDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: directoryMode]
            )
        } else if !FileManager.default.fileExists(atPath: lockDir.path) {
            return try body()
        }

        let fd: Int32
        if exclusive {
            fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode)
        } else {
            fd = open(lockURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            if fd < 0 && errno == ENOENT {
                return try body()
            }
        }
        if fd < 0 {
            let err = errno
            if err == ELOOP {
                throw AtomicStoreError.symlinkDisallowed(lockURL.path)
            }
            throw AtomicStoreError.ioFailed("Cannot open lock file '\(lockURL.path)': \(String(cString: strerror(err)))")
        }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw AtomicStoreError.notRegularFile(lockURL.path)
        }

        let op = exclusive ? LOCK_EX : LOCK_SH
        while flock(fd, op) != 0 {
            if errno == EINTR { continue }
            throw AtomicStoreError.ioFailed("flock failed for '\(lockURL.path)': \(String(cString: strerror(errno)))")
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    public func readUnlocked() throws -> T? {
        guard let data = try readDataUnlocked() else { return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw AtomicStoreError.corruptState(error.localizedDescription)
        }
    }

    public func readDataUnlocked(maxBytes: Int? = nil) throws -> Data? {
        let dir = fileURL.deletingLastPathComponent()
        if rejectDanglingAncestors {
            try Self.rejectDanglingAncestorSymlinks(of: dir)
        }
        let rawPath = fileURL.path
        guard !rawPath.isEmpty, !rawPath.utf8.contains(0) else {
            throw AtomicStoreError.unsafePath(rawPath)
        }
        var st = stat()
        if lstat(rawPath, &st) != 0 {
            let err = errno
            if err == ENOENT { return nil }
            throw AtomicStoreError.ioFailed("Cannot stat '\(rawPath)': \(String(cString: strerror(err)))")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw AtomicStoreError.symlinkDisallowed(rawPath)
        }
        if (st.st_mode & S_IFMT) != S_IFREG {
            throw AtomicStoreError.notRegularFile(rawPath)
        }

        guard let resolvedParent = realpath(dir.path, nil) else {
            throw AtomicStoreError.ioFailed("Cannot resolve parent directory '\(dir.path)'")
        }
        defer { free(resolvedParent) }
        let parentFD = open(String(cString: resolvedParent), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if parentFD < 0 {
            let err = errno
            if err == ELOOP {
                throw AtomicStoreError.symlinkDisallowed(String(cString: resolvedParent))
            }
            throw AtomicStoreError.ioFailed("Cannot open parent directory '\(dir.path)': \(String(cString: strerror(err)))")
        }
        defer { Darwin.close(parentFD) }

        let fileFD = openat(parentFD, fileURL.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fileFD < 0 {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw AtomicStoreError.symlinkDisallowed(rawPath) }
            throw AtomicStoreError.ioFailed("Cannot open '\(rawPath)': \(String(cString: strerror(err)))")
        }
        defer { Darwin.close(fileFD) }

        var fst = stat()
        guard fstat(fileFD, &fst) == 0, (fst.st_mode & S_IFMT) == S_IFREG else {
            throw AtomicStoreError.notRegularFile(rawPath)
        }
        if let maxBytes, fst.st_size > off_t(maxBytes) {
            throw AtomicStoreError.corruptState("File '\(rawPath)' exceeds \(maxBytes) byte limit")
        }

        var result = Data()
        var buf = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let n = read(fileFD, &buf, buf.count)
            if n > 0 {
                if let maxBytes, result.count + n > maxBytes {
                    throw AtomicStoreError.corruptState("File '\(rawPath)' exceeds \(maxBytes) byte limit")
                }
                result.append(contentsOf: buf[0..<n])
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw AtomicStoreError.ioFailed("Read failed for '\(rawPath)': \(String(cString: strerror(errno)))")
            }
        }
        return result
    }

    public func encode(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        var fmt: JSONEncoder.OutputFormatting = [.prettyPrinted, .sortedKeys]
        if withoutEscapingSlashes {
            fmt.insert(.withoutEscapingSlashes)
        }
        encoder.outputFormatting = fmt
        return try encoder.encode(value)
    }

    public func writeUnlocked(_ value: T) throws {
        try writeDataUnlocked(try encode(value))
    }

    public func writeDataUnlocked(_ data: Data) throws {
        let dir = fileURL.deletingLastPathComponent()
        if rejectDanglingAncestors {
            try Self.rejectDanglingAncestorSymlinks(of: dir)
        }
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: directoryMode]
        )
        let rawPath = fileURL.path
        let leafName = fileURL.lastPathComponent
        guard !rawPath.isEmpty, !rawPath.utf8.contains(0),
              !leafName.isEmpty, leafName != ".", leafName != "..", !leafName.contains("/") else {
            throw AtomicStoreError.unsafePath(rawPath)
        }

        guard let resolvedParent = realpath(dir.path, nil) else {
            throw AtomicStoreError.ioFailed("Cannot resolve parent directory '\(dir.path)': \(String(cString: strerror(errno)))")
        }
        defer { free(resolvedParent) }

        let parentFD = open(String(cString: resolvedParent), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if parentFD < 0 {
            let err = errno
            if err == ELOOP {
                throw AtomicStoreError.symlinkDisallowed(String(cString: resolvedParent))
            }
            throw AtomicStoreError.ioFailed("Cannot open parent directory '\(dir.path)': \(String(cString: strerror(err)))")
        }
        defer { Darwin.close(parentFD) }

        var targetSt = stat()
        if fstatat(parentFD, leafName, &targetSt, AT_SYMLINK_NOFOLLOW) == 0 {
            if (targetSt.st_mode & S_IFMT) == S_IFLNK {
                throw AtomicStoreError.symlinkDisallowed(rawPath)
            }
            if (targetSt.st_mode & S_IFMT) != S_IFREG {
                throw AtomicStoreError.notRegularFile(rawPath)
            }
        } else if errno != ENOENT {
            throw AtomicStoreError.ioFailed("Cannot stat target '\(rawPath)': \(String(cString: strerror(errno)))")
        }

        let tmpName = ".faber-tmp-\(UUID().uuidString)"
        let outFD = openat(parentFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        if outFD < 0 {
            throw AtomicStoreError.ioFailed("Cannot create staging file for '\(rawPath)': \(String(cString: strerror(errno)))")
        }

        var cleanupTmp = true
        defer {
            if cleanupTmp {
                _ = unlinkat(parentFD, tmpName, 0)
            }
        }

        do {
            try data.withUnsafeBytes { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                var remaining = rawBuf.count
                var offset = 0
                while remaining > 0 {
                    let written = write(outFD, base.advanced(by: offset), remaining)
                    if written > 0 {
                        remaining -= written
                        offset += written
                    } else if written < 0 && errno == EINTR {
                        continue
                    } else {
                        throw AtomicStoreError.ioFailed("Write failed for '\(rawPath)': \(String(cString: strerror(errno)))")
                    }
                }
            }
        } catch {
            _ = Darwin.close(outFD)
            throw error
        }

        if fchmod(outFD, mode) != 0 {
            let err = errno
            _ = Darwin.close(outFD)
            throw AtomicStoreError.ioFailed("fchmod failed for '\(rawPath)': \(String(cString: strerror(err)))")
        }
        if fsync(outFD) != 0 {
            let err = errno
            _ = Darwin.close(outFD)
            throw AtomicStoreError.ioFailed("fsync failed for '\(rawPath)': \(String(cString: strerror(err)))")
        }
        if Darwin.close(outFD) != 0 {
            throw AtomicStoreError.ioFailed("close failed for '\(rawPath)': \(String(cString: strerror(errno)))")
        }
        if renameat(parentFD, tmpName, parentFD, leafName) != 0 {
            throw AtomicStoreError.ioFailed("Atomic rename failed for '\(rawPath)': \(String(cString: strerror(errno)))")
        }
        cleanupTmp = false
        _ = fsync(parentFD)
    }

    public static func rejectDanglingAncestorSymlinks(of directory: URL) throws {
        var current = directory.standardizedFileURL
        while true {
            var linkInfo = stat()
            if lstat(current.path, &linkInfo) == 0, (linkInfo.st_mode & S_IFMT) == S_IFLNK {
                var targetInfo = stat()
                if stat(current.path, &targetInfo) != 0 || (targetInfo.st_mode & S_IFMT) != S_IFDIR {
                    throw AtomicStoreError.unsafePath(current.lastPathComponent)
                }
            }
            if current.path == "/" || current.path.isEmpty { break }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
    }
}
