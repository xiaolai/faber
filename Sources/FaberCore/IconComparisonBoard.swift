import AppKit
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
        items.filter(\.isPinned) + items.filter { !$0.isPinned }
    }
}

/// Shared CLI-first engine for managing and persisting unlimited multi-icon comparison boards.
public enum IconComparisonBoard {
    public static var defaultStateURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".faber", isDirectory: true)
            .appendingPathComponent("icon-compare-state.json")
    }

    /// Loads board state fail-closed: returns an empty board only when the file does not exist;
    /// throws on I/O or JSON decoding errors so corrupt state is never silently overwritten.
    public static func loadState(from url: URL = defaultStateURL) throws -> IconCompareBoardState {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return IconCompareBoardState()
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(IconCompareBoardState.self, from: data)
    }

    public static func saveState(_ state: IconCompareBoardState, to url: URL = defaultStateURL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        try data.write(to: url, options: .atomic)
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
    public static func decodeImage(from url: URL) -> CGImage? {
        let standardized = url.standardizedFileURL
        let scoped = standardized.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                standardized.stopAccessingSecurityScopedResource()
            }
        }

        // Native Apple `.icon` bundle directory
        if standardized.pathExtension.lowercased() == "icon" {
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
                if let bestImage {
                    return bestImage
                }
            }
        }

        if let nsImage = NSImage(contentsOf: standardized) {
            var proposedRect = CGRect(origin: .zero, size: nsImage.size)
            if let cgImage = nsImage.cgImage(forProposedRect: &proposedRect, context: nil, hints: nil) {
                return cgImage
            }
        }
        return nil
    }

    /// Adds file URLs to a board state (skipping duplicate paths), returning newly added records and images.
    @discardableResult
    public static func addFiles(_ urls: [URL], to state: inout IconCompareBoardState) -> [(IconCompareRecord, CGImage)] {
        var existingPaths = Set(state.items.compactMap(\.sourcePath))
        var added: [(IconCompareRecord, CGImage)] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            let path = standardized.path
            guard !existingPaths.contains(path) else { continue }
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
            state.items.append(record)
            existingPaths.insert(path)
            added.append((record, image))
        }
        return added
    }

    @discardableResult
    public static func select(id: UUID?, in state: inout IconCompareBoardState) -> Bool {
        if let id {
            guard state.items.contains(where: { $0.id == id }) else { return false }
        }
        state.selectedItemID = id
        return true
    }

    @discardableResult
    public static func togglePin(id: UUID, in state: inout IconCompareBoardState) -> Bool {
        guard let index = state.items.firstIndex(where: { $0.id == id }) else { return false }
        state.items[index].isPinned.toggle()
        return true
    }

    @discardableResult
    public static func remove(id: UUID, from state: inout IconCompareBoardState) -> Bool {
        guard let index = state.items.firstIndex(where: { $0.id == id }) else { return false }
        if state.items[index].kind == .liveStudio && state.items.count == 1 {
            return false
        }
        state.items.remove(at: index)
        if state.selectedItemID == id {
            state.selectedItemID = nil
        }
        return true
    }

    public static func clearUnpinned(in state: inout IconCompareBoardState) {
        state.items.removeAll { !$0.isPinned }
        if let selected = state.selectedItemID,
           !state.items.contains(where: { $0.id == selected }) {
            state.selectedItemID = nil
        }
    }
}
