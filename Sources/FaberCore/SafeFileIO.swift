import Darwin
import Foundation

public enum SafeFileIOError: Error, LocalizedError, Equatable, Sendable {
    case unsafePath(String)
    case symlinkDisallowed(String)
    case notRegularFile(String)
    case fileAlreadyExists(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsafePath(let path):
            return "Unsafe relative path '\(path)'"
        case .symlinkDisallowed(let path):
            return "Symbolic link disallowed at path '\(path)'"
        case .notRegularFile(let path):
            return "Path '\(path)' is not a regular file"
        case .fileAlreadyExists(let path):
            return "File already exists at '\(path)'"
        case .ioFailed(let message):
            return "Safe file I/O failed: \(message)"
        }
    }
}

/// Symlink-safe filesystem and payload helpers shared by FaberCore and FaberCLI.
public enum SafeFileIO {
    /// Splits and validates a relative path into safe non-empty path components.
    /// Rejects leading slashes, `.`, `..`, backslashes, and NUL bytes.
    public static func validatedRelativeComponents(_ relativePath: String) throws -> [String] {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"),
              !relativePath.contains("\0")
        else {
            throw SafeFileIOError.unsafePath(relativePath)
        }

        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty else {
            throw SafeFileIOError.unsafePath(relativePath)
        }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                throw SafeFileIOError.unsafePath(relativePath)
            }
        }
        return parts
    }

    /// Reads a regular file located at `relativePath` beneath `rootDirectory` without following
    /// any symbolic link along any component beneath `rootDirectory` (nor `rootDirectory` itself).
    public static func readRegularFile(relativePath: String, under rootDirectory: URL) throws -> Data {
        let components = try validatedRelativeComponents(relativePath)

        let rootFD = open(rootDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if rootFD < 0 {
            let err = errno
            if err == ELOOP {
                throw SafeFileIOError.symlinkDisallowed(rootDirectory.path)
            }
            throw SafeFileIOError.ioFailed("Cannot open root directory '\(rootDirectory.path)': \(String(cString: strerror(err)))")
        }

        var currentFD = rootFD
        defer {
            if currentFD >= 0 {
                close(currentFD)
            }
        }

        for index in 0..<(components.count - 1) {
            let segment = components[index]
            let nextFD = openat(currentFD, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if nextFD < 0 {
                let err = errno
                if err == ELOOP {
                    throw SafeFileIOError.symlinkDisallowed(relativePath)
                }
                throw SafeFileIOError.ioFailed("Cannot traverse directory '\(segment)' in '\(relativePath)': \(String(cString: strerror(err)))")
            }
            close(currentFD)
            currentFD = nextFD
        }

        let filename = components[components.count - 1]
        let fileFD = openat(currentFD, filename, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fileFD < 0 {
            let err = errno
            if err == ELOOP {
                throw SafeFileIOError.symlinkDisallowed(relativePath)
            }
            throw SafeFileIOError.ioFailed("Cannot open file '\(relativePath)': \(String(cString: strerror(err)))")
        }
        defer { close(fileFD) }

        var st = stat()
        guard fstat(fileFD, &st) == 0 else {
            throw SafeFileIOError.ioFailed("fstat failed for '\(relativePath)': \(String(cString: strerror(errno)))")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw SafeFileIOError.notRegularFile(relativePath)
        }

        var result = Data()
        if st.st_size > 0 {
            result.reserveCapacity(Int(min(st.st_size, Int64(64 * 1024 * 1024))))
        }
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(fileFD, &buffer, buffer.count)
            if n > 0 {
                result.append(contentsOf: buffer[0..<n])
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw SafeFileIOError.ioFailed("Read failed for '\(relativePath)': \(String(cString: strerror(errno)))")
            }
        }
        return result
    }

    /// Verifies that no existing component along `relativePath` beneath `rootDirectory` (nor `rootDirectory` itself) is a symlink.
    public static func assertNoSymlinkPath(relativePath: String, under rootDirectory: URL) throws {
        let components = try validatedRelativeComponents(relativePath)
        var st = stat()
        if lstat(rootDirectory.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
            throw SafeFileIOError.symlinkDisallowed(rootDirectory.path)
        }
        var current = rootDirectory
        for part in components {
            current.appendPathComponent(part, isDirectory: false)
            if lstat(current.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                throw SafeFileIOError.symlinkDisallowed(relativePath)
            }
        }
    }

    /// Writes `data` atomically to `relativePath` beneath `rootDirectory`, creating missing intermediate
    /// directories without following any symbolic link along any component beneath `rootDirectory`.
    /// When `overwrite` is `false`, uses atomic `RENAME_EXCL` and throws `.fileAlreadyExists` if present.
    @discardableResult
    public static func writeFile(
        _ data: Data,
        relativePath: String,
        under rootDirectory: URL,
        overwrite: Bool = true
    ) throws -> URL {
        let components = try validatedRelativeComponents(relativePath)

        // Ensure rootDirectory exists (creating it if absent) without following a symlink at root.
        var rootSt = stat()
        if lstat(rootDirectory.path, &rootSt) == 0 {
            if (rootSt.st_mode & S_IFMT) == S_IFLNK {
                throw SafeFileIOError.symlinkDisallowed(rootDirectory.path)
            }
            if (rootSt.st_mode & S_IFMT) != S_IFDIR {
                throw SafeFileIOError.ioFailed("Root path '\(rootDirectory.path)' is not a directory")
            }
        } else {
            try FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        }

        let rootFD = open(rootDirectory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        if rootFD < 0 {
            let err = errno
            if err == ELOOP {
                throw SafeFileIOError.symlinkDisallowed(rootDirectory.path)
            }
            throw SafeFileIOError.ioFailed("Cannot open root directory '\(rootDirectory.path)': \(String(cString: strerror(err)))")
        }

        var currentFD = rootFD
        defer {
            if currentFD >= 0 {
                close(currentFD)
            }
        }

        for index in 0..<(components.count - 1) {
            let segment = components[index]
            var nextFD = openat(currentFD, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if nextFD < 0 && errno == ENOENT {
                if mkdirat(currentFD, segment, 0o755) != 0 && errno != EEXIST {
                    throw SafeFileIOError.ioFailed("Cannot create directory '\(segment)' in '\(relativePath)': \(String(cString: strerror(errno)))")
                }
                nextFD = openat(currentFD, segment, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            }
            if nextFD < 0 {
                let err = errno
                if err == ELOOP {
                    throw SafeFileIOError.symlinkDisallowed(relativePath)
                }
                throw SafeFileIOError.ioFailed("Cannot open directory '\(segment)' in '\(relativePath)': \(String(cString: strerror(err)))")
            }
            close(currentFD)
            currentFD = nextFD
        }

        let filename = components[components.count - 1]
        // Reject pre-existing symlink or non-regular file at target filename.
        var targetSt = stat()
        if fstatat(currentFD, filename, &targetSt, AT_SYMLINK_NOFOLLOW) == 0 {
            if (targetSt.st_mode & S_IFMT) == S_IFLNK {
                throw SafeFileIOError.symlinkDisallowed(relativePath)
            }
            if (targetSt.st_mode & S_IFMT) != S_IFREG {
                throw SafeFileIOError.notRegularFile(relativePath)
            }
            if !overwrite {
                throw SafeFileIOError.fileAlreadyExists(relativePath)
            }
        }

        // Write to a unique temp file in the same verified directory, then publish atomically.
        let tmpName = ".faber-tmp-\(UUID().uuidString)"
        let outFD = openat(currentFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        if outFD < 0 {
            throw SafeFileIOError.ioFailed("Cannot create staging file for '\(relativePath)': \(String(cString: strerror(errno)))")
        }

        var cleanupTmp = true
        defer {
            if cleanupTmp {
                _ = unlinkat(currentFD, tmpName, 0)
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
                        throw SafeFileIOError.ioFailed("Write failed for '\(relativePath)': \(String(cString: strerror(errno)))")
                    }
                }
            }
        } catch {
            _ = close(outFD)
            throw error
        }

        if close(outFD) != 0 {
            throw SafeFileIOError.ioFailed("Close failed for '\(relativePath)': \(String(cString: strerror(errno)))")
        }

        let renameResult: Int32
        if overwrite {
            renameResult = renameat(currentFD, tmpName, currentFD, filename)
        } else {
            renameResult = renameatx_np(currentFD, tmpName, currentFD, filename, UInt32(RENAME_EXCL))
        }
        if renameResult != 0 {
            let err = errno
            if !overwrite && err == EEXIST {
                throw SafeFileIOError.fileAlreadyExists(relativePath)
            }
            throw SafeFileIOError.ioFailed("Atomic publish failed for '\(relativePath)': \(String(cString: strerror(err)))")
        }
        cleanupTmp = false

        var url = rootDirectory
        for part in components {
            url.appendPathComponent(part, isDirectory: false)
        }
        return url
    }

    /// Validates an SVG XML payload strictly with external entity resolution disabled.
    /// Returns `true` only when the payload parses as well-formed XML with `<svg>` root element,
    /// valid geometry if `viewBox` or `width`/`height` are specified, and non-empty child content.
    public static func isValidSVGData(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let options: XMLNode.Options = [.nodeLoadExternalEntitiesNever]
        guard let doc = try? XMLDocument(data: data, options: options),
              let root = doc.rootElement(),
              let rootName = root.localName?.lowercased() ?? root.name?.lowercased(),
              rootName == "svg"
        else {
            return false
        }

        if let vb = root.attribute(forName: "viewBox")?.stringValue {
            let tokens = vb.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" || $0 == "\n" || $0 == "\r" })
            guard tokens.count == 4 else { return false }
            let nums = tokens.compactMap { Double($0) }
            guard nums.count == 4, nums.allSatisfy(\.isFinite), nums[2] > 0, nums[3] > 0 else {
                return false
            }
        }

        let parseLen: (String) -> Double? = { s in
            let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "px", with: "")
                .replacingOccurrences(of: "pt", with: "")
            guard let v = Double(cleaned), v.isFinite, v > 0 else { return nil }
            return v
        }
        if let wAttr = root.attribute(forName: "width")?.stringValue, parseLen(wAttr) == nil {
            return false
        }
        if let hAttr = root.attribute(forName: "height")?.stringValue, parseLen(hAttr) == nil {
            return false
        }

        return root.childCount > 0
    }
}
