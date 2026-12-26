import FaberCore
import FaberProtocol
import Darwin
import FaberCore
import FaberProtocol
import FaberRust
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Serializable record for one tile on the shared CLI + GUI multi-icon comparison board.
public struct IconCompareRecord: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case liveStudio
        case snapshot
        case projectIcon
        case importedFile
    }

    public let id: UUID
    public var title: String
    public var subtitle: String
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var kind: Kind
    public var sourcePath: String?
    public var isPinned: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        pixelWidth: Int,
        pixelHeight: Int,
        kind: Kind,
        sourcePath: String? = nil,
        isPinned: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.kind = kind
        self.sourcePath = sourcePath
        self.isPinned = isPinned
    }

    public var pixelDimensions: String {
        "\(pixelWidth)×\(pixelHeight)"
    }
}

/// Persistent JSON snapshot of the shared multi-icon comparison board (no 3-icon cap).
public struct IconCompareBoardState: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var items: [IconCompareRecord]
    public var selectedItemID: UUID?
    public var density: String
    public var backdrop: String

    public init(
        schemaVersion: Int = 1,
        items: [IconCompareRecord] = [],
        selectedItemID: UUID? = nil,
        density: String = "comfortable",
        backdrop: String = "checkerboard"
    ) {
        self.schemaVersion = schemaVersion
        self.items = items
        self.selectedItemID = selectedItemID
        self.density = density
        self.backdrop = backdrop
    }

    /// Items ordered with pinned entries anchored at the front while preserving relative order.
    public var orderedItems: [IconCompareRecord] {
        var view = self
        _ = view.apply(.order)
        return view.items
    }

    fileprivate enum Operation: UInt8 {
        case order, select, pin, remove, clear, append, snapshot, live, move, deselect
    }

    /// Rust returns source indices, the selected output slot, and an optional pin edit.
    @discardableResult
    fileprivate mutating func apply(_ op: Operation, id: UUID? = nil, candidate: IconCompareRecord? = nil,
                                    delta: Int = 0) -> Bool {
        let n = items.count
        let flags: [UInt8] = items.map { ($0.isPinned ? 1 : 0) | ($0.kind == .liveStudio ? 2 : 0) }
        let target = items.firstIndex { row in
            row.id == id || row.id == candidate?.id ||
                (row.sourcePath != nil && row.sourcePath == candidate?.sourcePath)
        } ?? n
        let selected = items.firstIndex { $0.id == selectedItemID } ?? n
        var order = [Int](repeating: 0, count: n + 1)
        let result = faber_icon_compare_v1(op.rawValue, flags, n, target, selected, Int64(delta), &order)
        guard result.ok, result.count <= order.count, result.selection <= result.count else { return false }
        var source = items
        if let candidate { source.append(candidate) }
        let indices = order.prefix(result.count)
        guard indices.allSatisfy(source.indices.contains) else { return false }
        if source.indices.contains(result.toggle) { source[result.toggle].isPinned.toggle() }
        items = indices.map { source[$0] }
        selectedItemID = result.selection < items.count ? items[result.selection].id : nil
        return true
    }
}

/// Shared CLI-first engine for managing and persisting unlimited multi-icon comparison boards.
public enum IconComparisonBoard {
    private final class FallbackImageDecoderBox: @unchecked Sendable {
        private let lock = NSLock()
        private var decoder: (@Sendable (URL) -> CGImage?)?
        func get() -> (@Sendable (URL) -> CGImage?)? { lock.withLock { decoder } }
        func set(_ value: (@Sendable (URL) -> CGImage?)?) { lock.withLock { decoder = value } }
    }

    private static let fallbackDecoderBox = FallbackImageDecoderBox()

    /// Optional AppKit fallback decoder registered by GUI hosts (`FaberPluginIconStudio`)
    /// so `FaberIconCore` stays strictly free of `AppKit` and `SwiftUI`.
    public static var fallbackImageDecoder: (@Sendable (URL) -> CGImage?)? {
        get { fallbackDecoderBox.get() }
        set { fallbackDecoderBox.set(newValue) }
    }

    public static var defaultStateURL: URL {
        FaberEnvironment.current.iconCompareStateURL
    }

    private static func rejectDanglingAncestorSymlinks(of directory: URL) throws {
        var current = directory.standardizedFileURL
        while true {
            var linkInfo = stat()
            if lstat(current.path, &linkInfo) == 0, (linkInfo.st_mode & S_IFMT) == S_IFLNK {
                var targetInfo = stat()
                if stat(current.path, &targetInfo) != 0 || (targetInfo.st_mode & S_IFMT) != S_IFDIR {
                    throw SafeFileIOError.unsafePath(current.lastPathComponent)
                }
            }
            if current.path == "/" || current.path.isEmpty { break }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { break }
            current = parent
        }
    }

    private static func atomicStore(for url: URL) -> AtomicLockedJSONStore<IconCompareBoardState> {
        AtomicLockedJSONStore<IconCompareBoardState>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: false,
            rejectDanglingAncestors: true
        )
    }

    private static func loadStateUnlocked(from url: URL) throws -> IconCompareBoardState {
        let resolvedURL = url.standardizedFileURL
        let store = atomicStore(for: resolvedURL)
        let state: IconCompareBoardState?
        do {
            state = try store.readUnlocked()
        } catch AtomicStoreError.unsafePath(let name) {
            throw SafeFileIOError.unsafePath(name)
        } catch AtomicStoreError.symlinkDisallowed(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        } catch AtomicStoreError.notRegularFile(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        } catch AtomicStoreError.corruptState {
            throw CocoaError(.fileReadCorruptFile)
        } catch AtomicStoreError.ioFailed {
            var info = stat()
            if lstat(resolvedURL.path, &info) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            throw CocoaError(.fileReadUnknown)
        }
        guard let state else {
            if resolvedURL == FaberEnvironment.current.iconCompareStateURL.standardizedFileURL,
               let legacy = FaberEnvironment.current.legacyIconCompareStateURL,
               FileManager.default.fileExists(atPath: legacy.path) {
                return try loadState(from: legacy)
            }
            return IconCompareBoardState()
        }
        guard state.schemaVersion == 1, Set(state.items.map(\.id)).count == state.items.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return state
    }

    /// Loads board state fail-closed: returns an empty board only when the file does not exist;
    /// throws on symlinks, I/O, or JSON decoding errors so corrupt state or symlinks are never silently overwritten.
    public static func loadState(from url: URL = defaultStateURL) throws -> IconCompareBoardState {
        let resolvedURL = url.standardizedFileURL
        let store = atomicStore(for: resolvedURL)
        do {
            return try store.withLock(exclusive: false) {
                try loadStateUnlocked(from: resolvedURL)
            }
        } catch AtomicStoreError.unsafePath(let name) {
            throw SafeFileIOError.unsafePath(name)
        } catch AtomicStoreError.symlinkDisallowed(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        } catch AtomicStoreError.notRegularFile(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        }
    }

    public static func saveState(_ state: IconCompareBoardState, to url: URL = defaultStateURL) throws {
        let store = atomicStore(for: url.standardizedFileURL)
        do {
            try store.save(state)
        } catch AtomicStoreError.unsafePath(let name) {
            throw SafeFileIOError.unsafePath(name)
        } catch AtomicStoreError.symlinkDisallowed(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        } catch AtomicStoreError.notRegularFile(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        }
    }

    /// Serialize CLI and Studio edits across processes. A nil URL is an in-memory preview.
    package static func update(at url: URL?, initial: IconCompareBoardState = .init(),
                               change: (inout IconCompareBoardState) throws -> Void) throws -> IconCompareBoardState {
        guard let url else {
            var state = initial
            try change(&state)
            return state
        }
        let resolvedURL = url.standardizedFileURL
        let store = atomicStore(for: resolvedURL)
        do {
            return try store.withLock(exclusive: true) {
                var state = try loadStateUnlocked(from: resolvedURL)
                let previous = state
                try change(&state)
                if previous != state {
                    try store.writeUnlocked(state)
                }
                return state
            }
        } catch AtomicStoreError.unsafePath(let name) {
            throw SafeFileIOError.unsafePath(name)
        } catch AtomicStoreError.symlinkDisallowed(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        } catch AtomicStoreError.notRegularFile(let path) {
            throw SafeFileIOError.notRegularFile(URL(fileURLWithPath: path).lastPathComponent)
        }
    }

    /// Persists a snapshot `CGImage` as PNG alongside the board state file so both CLI and GUI can inspect it.
    public static func writeSnapshotPNG(_ image: CGImage, id: UUID, relativeTo stateURL: URL) throws -> URL {
        let dir = stateURL.deletingLastPathComponent()
            .appendingPathComponent("compare-snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent("\(id.uuidString).png")
        guard let dest = CGImageDestinationCreateWithURL(
            fileURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return fileURL
    }

    /// Decodes a candidate icon URL (PNG/JPG/WEBP/TIFF, multi-resolution `.icns`, or `.icon` bundle)
    /// while properly acquiring and releasing security-scoped file access for sandboxed builds.
    public static func decodeImage(from url: URL, useFallbackDecoder: Bool = true) -> CGImage? {
        let standardized = url.standardizedFileURL
        let scoped = standardized.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                standardized.stopAccessingSecurityScopedResource()
            }
        }

        let ext = standardized.pathExtension.lowercased()

        // Native Apple `.icon` bundle directory
        if ext == "icon" {
            if let bundle = try? AppleIconBundleCodec.read(from: standardized) {
                let project = AppleIconBundleCodec.reconstructProject(
                    from: bundle,
                    name: standardized.deletingPathExtension().lastPathComponent
                )
                if let composite = try? IconCompositor.renderFullBleed(
                    project: project,
                    assets: bundle.assets,
                    appearance: .defaultLight,
                    canvasSize: 512
                ) {
                    return composite
                }
            }
        }

        // Multi-representation ImageIO decoding (picks highest-resolution frame for `.icns` / multi-image files)
        if let source = CGImageSourceCreateWithURL(standardized as CFURL, nil) {
            let count = CGImageSourceGetCount(source)
            if count > 0 {
                var bestImage: CGImage?
                var bestArea = -1
                for idx in 0..<count {
                    guard let candidate = CGImageSourceCreateImageAtIndex(source, idx, nil) else { continue }
                    let area = candidate.width * candidate.height
                    if area > bestArea {
                        bestArea = area
                        bestImage = candidate
                    }
                }
                if let bestImage, (ext != "svg" || hasVisiblePixels(bestImage)) {
                    return bestImage
                }
            }
        }

        // Prefer the host AppKit decoder when registered so SVG/PDF preserve full fidelity;
        // otherwise fall back to pure-CoreGraphics headless decoders (rejecting blank SVGs).
        if useFallbackDecoder,
           let fallback = fallbackImageDecoder?(standardized),
           (ext != "svg" || hasVisiblePixels(fallback)) {
            return fallback
        }

        if ext == "svg",
           let svgData = try? Data(contentsOf: standardized),
           let rasterized = try? SVGRasterizer.rasterize(data: svgData, canvasSize: 512),
           hasVisiblePixels(rasterized) {
            return rasterized
        }
        if ext == "pdf",
           let pdfImage = renderFirstPDFPage(from: standardized, targetSize: 512) {
            return pdfImage
        }
        return nil
    }

    private static func hasVisiblePixels(_ image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return false }
        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return false
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        for alphaIndex in stride(from: 3, to: buffer.count, by: 4) where buffer[alphaIndex] > 0 {
            return true
        }
        return false
    }

    private static func renderFirstPDFPage(from url: URL, targetSize: Int) -> CGImage? {
        guard let doc = CGPDFDocument(url as CFURL),
              let page = doc.page(at: 1) else {
            return nil
        }
        let mediaBox = page.getBoxRect(.mediaBox)
        guard mediaBox.width > 0, mediaBox.height > 0 else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: targetSize,
            height: targetSize,
            bitsPerComponent: 8,
            bytesPerRow: targetSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return nil
        }
        ctx.clear(CGRect(x: 0, y: 0, width: targetSize, height: targetSize))
        let targetRect = CGRect(x: 0, y: 0, width: targetSize, height: targetSize)
        // `getDrawingTransform` honors the page's `/Rotate` attribute (0/90/180/270).
        let transform = page.getDrawingTransform(.mediaBox, rect: targetRect, rotate: 0, preserveAspectRatio: true)
        ctx.concatenate(transform)
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    /// Adds file URLs to a board state (skipping duplicate paths), returning newly added records and images.
    @discardableResult
    public static func addFiles(_ urls: [URL], to state: inout IconCompareBoardState) -> [(IconCompareRecord, CGImage)] {
        var added: [(IconCompareRecord, CGImage)] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            let path = standardized.path
            guard let image = decodeImage(from: standardized) else { continue }
            let ext = standardized.pathExtension.uppercased()
            let record = IconCompareRecord(
                title: standardized.deletingPathExtension().lastPathComponent,
                subtitle: ext.isEmpty ? "Image" : ext,
                pixelWidth: image.width,
                pixelHeight: image.height,
                kind: .importedFile,
                sourcePath: path,
                isPinned: false
            )
            guard state.apply(.append, candidate: record) else { continue }
            added.append((record, image))
        }
        return added
    }

    @discardableResult
    public static func select(id: UUID?, in state: inout IconCompareBoardState) -> Bool {
        state.apply(id == nil ? .deselect : .select, id: id)
    }

    @discardableResult
    public static func togglePin(id: UUID, in state: inout IconCompareBoardState) -> Bool {
        state.apply(.pin, id: id)
    }

    @discardableResult
    public static func remove(id: UUID, from state: inout IconCompareBoardState) -> Bool {
        state.apply(.remove, id: id)
    }

    public static func clearUnpinned(in state: inout IconCompareBoardState) {
        state.apply(.clear)
    }

    package static func move(_ id: UUID, by delta: Int, in state: inout IconCompareBoardState) -> Bool {
        state.apply(.move, id: id, delta: delta)
    }

    package static func ensureLive(title: String, size: Int, in state: inout IconCompareBoardState) {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.isEmpty ? "Current Icon" : name
        let live = IconCompareRecord(title: label, subtitle: "Live Studio", pixelWidth: size,
                                     pixelHeight: size, kind: .liveStudio, isPinned: true)
        if !state.apply(.live, candidate: live), let i = state.items.firstIndex(where: { $0.kind == .liveStudio }) {
            state.items[i].title = label
            state.items[i].pixelWidth = size
            state.items[i].pixelHeight = size
        }
    }

    package static func append(_ record: IconCompareRecord, in state: inout IconCompareBoardState) -> Bool {
        state.apply(.append, candidate: record)
    }

    package static func snapshot(_ image: CGImage, title: String?, subtitle: String = "Snapshot", pinned: Bool = false,
                                 at url: URL?, in state: inout IconCompareBoardState) throws -> IconCompareRecord {
        let id = UUID()
        let path = try url.map { try writeSnapshotPNG(image, id: id, relativeTo: $0) }
        let label = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix = "Snapshot #"
        let existingNumbers: [UInt64] = state.items.compactMap { row in
            guard row.kind == .snapshot, row.title.hasPrefix(prefix) else { return nil }
            return UInt64(row.title.dropFirst(prefix.count))
        }
        let nextNumber = existingNumbers.withUnsafeBufferPointer { buf in
            faber_icon_compare_next_snapshot_number_v1(buf.baseAddress, buf.count)
        }
        let next = nextNumber == 0 ? id.uuidString : String(nextNumber)
        let record = IconCompareRecord(id: id, title: label.isEmpty ? prefix + next : label, subtitle: subtitle,
            pixelWidth: image.width, pixelHeight: image.height, kind: .snapshot, sourcePath: path?.path, isPinned: pinned)
        guard state.apply(.snapshot, candidate: record) else { throw CocoaError(.fileWriteUnknown) }
        return record
    }
}

package enum IconCompareLayoutDensity: String, CaseIterable, Identifiable, Sendable {
    case compact
    case comfortable
    case large

    package var id: String { rawValue }
}

package enum IconCompareBackdrop: String, CaseIterable, Identifiable, Sendable {
    case checkerboard
    case light
    case dark
    case wallpaper

    package var id: String { rawValue }
}
