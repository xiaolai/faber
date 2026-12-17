import CoreServices
import Foundation

enum HarmonyDownloads {
    static let portal = "https://developer.huawei.com/consumer/en/deveco-studio/"

    enum Kind: Equatable { case studio, tools, image }
    static func kind(_ url: URL) -> Kind? {
        let name = url.lastPathComponent.lowercased()
        guard !["x64", "amd64", "x86", "intel", "windows", "linux"].contains(where: name.contains) else { return nil }
        if name.hasPrefix("devecostudio-") || name.hasPrefix("deveco-studio-") {
            return name.hasSuffix(".dmg") || name.hasSuffix(".zip") ? .studio : nil
        }
        if name.hasPrefix("commandline-tools-"), name.hasSuffix(".zip") { return .tools }
        if name.hasPrefix("system-image-"), name.hasSuffix(".zip") { return .image }
        return nil
    }

    static func scan(_ directory: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                                 options: [.skipsHiddenFiles])
        return (items ?? []).filter { url in
            guard kind(url) != nil, let v = try? url.resourceValues(forKeys: keys) else { return false }
            return v.isRegularFile == true && v.isSymbolicLink == false && (v.fileSize ?? 0) > 0
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }

    /// Do not consume an image while its independently supplied digest is
    /// still arriving. Every scan uses new URL values to avoid cached sizes.
    static func hasChecksum(_ image: URL) -> Bool {
        let file = URL(fileURLWithPath: image.path + ".sha256")
        guard let metadata = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              metadata.isRegularFile == true, metadata.isSymbolicLink == false,
              let size = metadata.fileSize, (1...4096).contains(size) else { return false }
        return true
    }

    private struct Download: Equatable {
        let file: URL
        let size: Int
        let modified: Date
    }

    private static func snapshot(_ directory: URL, imageOnly: Bool) -> [Download] {
        scan(directory).compactMap { file in
            guard imageOnly ? (kind(file) == .image && hasChecksum(file)) : kind(file) != .image,
                  let info = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = info.fileSize, let date = info.contentModificationDate else { return nil }
            return Download(file: file, size: size, modified: date)
        }
    }

    /// The callback signals a rescan. No event pathname or claimed type is
    /// trusted. Subscribe *before* checking the directory to avoid a lost wakeup.
    static func wait(_ directory: URL, seconds: TimeInterval, imageOnly: Bool = false) throws -> [URL] {
        let signal = DispatchSemaphore(value: 0)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(signal).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<DispatchSemaphore>.fromOpaque(info).retain()
                return info
            }, release: { info in
                if let info { Unmanaged<DispatchSemaphore>.fromOpaque(info).release() }
            }, copyDescription: nil)
        guard let stream = FSEventStreamCreate(nil, { _, context, _, _, _, _ in
            if let context { Unmanaged<DispatchSemaphore>.fromOpaque(context).takeUnretainedValue().signal() }
        }, &context, [directory.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5, FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)) else {
            throw POSIXError(.EIO)
        }
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "com.lixiaolai.faber.downloads"))
        defer { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        guard FSEventStreamStart(stream) else { throw POSIXError(.EIO) }
        defer { FSEventStreamStop(stream) }
        let deadline = DispatchTime.now() + seconds
        repeat {
            let candidates = snapshot(directory, imageOnly: imageOnly)
            if !candidates.isEmpty {
                let stableAt = DispatchTime.now() + 1
                guard stableAt <= deadline else { break }
                if signal.wait(timeout: stableAt) == .timedOut,
                   candidates == snapshot(directory, imageOnly: imageOnly) {
                    return candidates.map(\.file)
                }
            } else if signal.wait(timeout: deadline) == .timedOut { break }
        } while DispatchTime.now() < deadline
        return []
    }
}
