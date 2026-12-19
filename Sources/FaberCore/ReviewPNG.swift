import FaberRust
import CryptoKit
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One stable read of the selected output. Never reopen the path to get the
/// image after computing its digest, since editors commonly replace the inode.
public struct ReviewPNG: Sendable {
    public let data: Data
    public let digest: String
    public let width: Int
    public let height: Int

    public enum Failure: LocalizedError {
        case unavailable, changed, invalid, tooLarge

        public var errorDescription: String? {
            switch self {
            case .unavailable: "Select an accessible regular PNG file."
            case .changed: "The file changed while being read. Waiting for a stable copy."
            case .invalid: "Waiting for a complete, single-frame PNG."
            case .tooLarge: "Choose a PNG up to 8 MiB and 32 megapixels."
            }
        }
    }

    public static let byteLimit = faber_history_png_limit_v1()

    public static func read(_ url: URL, expectedParent: String? = nil) throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "png", !url.path.contains("\0") else {
            throw Failure.unavailable
        }
        // Foundation may abbreviate the system's /private/var and /private/tmp
        // prefixes. Normalize those two aliases without resolving arbitrary links.
        let path = url.path
        let file = path.hasPrefix("/var/") || path.hasPrefix("/tmp/") ? "/private" + path : path
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
        let fd: Int32
        if let expectedParent {
            let directory = open((file as NSString).deletingLastPathComponent, flags | O_DIRECTORY)
            guard directory >= 0 else { throw Failure.unavailable }
            defer { close(directory) }
            var root = stat()
            guard fstat(directory, &root) == 0, "\(root.st_dev):\(root.st_ino)" == expectedParent else {
                throw Failure.unavailable
            }
            fd = openat(directory, url.lastPathComponent, flags)
        } else {
            // A sandbox selection may grant only the file, without its directory.
            fd = open(file, flags)
        }
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw Failure.unavailable }
        guard before.st_size <= byteLimit else { throw Failure.tooLarge }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try handle.read(upToCount: Int(before.st_size) + 1),
              data.count == before.st_size else { throw Failure.changed }
        let result = try decode(data)
        var after = stat()
        guard lstat(file, &after) == 0,
              before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw Failure.changed }
        return result
    }

    static func decode(_ data: Data) throws -> Self {
        try decodeImage(data).png
    }

    static func decodeImage(_ data: Data) throws -> (png: Self, image: CGImage) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw Failure.invalid }
        let result = data.withUnsafeBytes { raw in
            faber_history_png_v1(raw.bindMemory(to: UInt8.self).baseAddress, raw.count,
                                 CGImageSourceGetCount(source), Int64(width), Int64(height))
        }
        switch result {
        case 1: break
        case 2: throw Failure.tooLarge
        default: throw Failure.invalid
        }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, options),
              image.width == width, image.height == height,
              CGImageSourceGetStatus(source) == .statusComplete,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw Failure.invalid }
        return (Self(data: data, digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                    width: width, height: height), image)
    }
}
