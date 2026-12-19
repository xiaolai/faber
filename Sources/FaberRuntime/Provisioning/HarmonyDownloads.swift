import FaberRust
import CoreServices
import Foundation

enum HarmonyDownloads {
    static let portal = "https://developer.huawei.com/consumer/en/deveco-studio/"

    enum Kind: Equatable { case studio, tools, image }
    static func kind(_ url: URL) -> Kind? {
        switch faber_provision_harmony_kind_v1(url.lastPathComponent) {
        case 1: .studio
        case 2: .tools
        case 3: .image
        default: nil
        }
    }

    static func scan(_ directory: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let items = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys),
                                                                 options: [.skipsHiddenFiles])
        return (items ?? []).filter { url in
            guard kind(url) != nil, let v = try? url.resourceValues(forKeys: keys) else { return false }
            return faber_provision_regular_v1(v.isRegularFile == true, v.isSymbolicLink == false, v.fileSize ?? 0, false)
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
    }

    /// Do not consume an image while its independently supplied digest is
    /// still arriving. Every scan uses new URL values to avoid cached sizes.
    static func hasChecksum(_ image: URL) -> Bool {
        let file = URL(fileURLWithPath: image.path + ".sha256")
        let metadata = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        return faber_provision_regular_v1(metadata?.isRegularFile == true, metadata?.isSymbolicLink == false,
                                          metadata?.fileSize ?? 0, true)
    }

    private struct Download: Equatable {
        let file: URL
        let size: Int
        let modified: Date
    }

    private static func snapshot(_ directory: URL, imageOnly: Bool) -> [Download] {
        scan(directory).compactMap { file in
            guard faber_provision_vm_watcher_v1(imageOnly, kind(file) == .image, imageOnly && hasChecksum(file)),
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
        FSEventStreamSetDispatchQueue(stream, DispatchQueue(label: "review.faber.downloads"))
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
