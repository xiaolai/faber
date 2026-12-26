import Darwin
import FaberStageCore
import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

public struct StageRenderArtifact: Codable, Equatable, Sendable {
    public let variantID: String
    public let theme: String
    public let locale: String
    public let outputPath: String
    public let width: Int
    public let height: Int
    public let mode: String
}

/// Pure SwiftUI offscreen `ImageRenderer` host for headless PNG generation.
/// Never opens a window or hijacks the active desktop.
public enum FaberStageRendererHost {
    /// Resolves a batch PNG output URL strictly inside the canonicalized `directory`,
    /// rejecting unsafe identifiers, path traversal (`..`, `/`, `\`, NUL), and symlink escapes.
    public static func safeBatchOutputURL(
        directory: URL,
        documentID: String,
        variantID: String,
        theme: StageTheme,
        locale: StageLocale
    ) throws -> URL {
        guard StageDocumentLoader.isSafeIdentifier(documentID) else {
            throw StageDocumentError.validationFailed(["Unsafe document id '\(documentID)' for PNG output path."])
        }
        guard StageDocumentLoader.isSafeIdentifier(variantID) else {
            throw StageDocumentError.validationFailed(["Unsafe variant id '\(variantID)' for PNG output path."])
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let resolvedDirPtr = realpath(directory.path, nil) else {
            throw StageDocumentError.validationFailed(["Failed to canonicalize output directory '\(directory.path)'."])
        }
        defer { free(resolvedDirPtr) }
        var canonicalDir = String(cString: resolvedDirPtr)
        while canonicalDir.count > 1 && canonicalDir.hasSuffix("/") {
            canonicalDir.removeLast()
        }

        let filename = "\(documentID)-\(variantID.lowercased())-\(theme.rawValue)-\(locale.rawValue).png"
        let canonicalDirURL = URL(fileURLWithPath: canonicalDir, isDirectory: true)
        let candidate = canonicalDirURL.appendingPathComponent(filename, isDirectory: false).standardizedFileURL
        let expectedPrefix = canonicalDir == "/" ? "/" : canonicalDir + "/"
        guard candidate.deletingLastPathComponent().path == canonicalDir,
              candidate.path.hasPrefix(expectedPrefix),
              candidate.lastPathComponent == filename else {
            throw StageDocumentError.validationFailed(["Resolved PNG output path '\(candidate.path)' escapes output directory '\(canonicalDir)'."])
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: candidate.path),
           let fileType = attrs[.type] as? FileAttributeType,
           fileType == .typeSymbolicLink {
            throw StageDocumentError.validationFailed(["Refusing to overwrite symbolic link at '\(candidate.path)'."])
        }
        return candidate
    }

    @MainActor
    public static func renderHeadlessPNG(
        document: StageMockDocument,
        variant: StageVariant,
        theme: StageTheme,
        locale: StageLocale,
        outputURL: URL
    ) throws -> StageRenderArtifact {
        let width = CGFloat(document.window.width)
        let height = CGFloat(document.window.height)
        let scale = CGFloat(document.window.scale)

        let rootView = FaberStageSwiftUIRenderer(
            document: document,
            variant: variant,
            theme: theme,
            locale: locale,
            liveControls: false
        )
        .frame(width: width, height: height)

        let renderer = ImageRenderer(content: rootView)
        renderer.scale = scale

        guard let cgImage = renderer.cgImage else {
            throw StageDocumentError.validationFailed(["SwiftUI ImageRenderer returned nil image for variant '\(variant.id)'."])
        }

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
           let fileType = attrs[.type] as? FileAttributeType,
           fileType == .typeSymbolicLink {
            throw StageDocumentError.validationFailed(["Refusing to write PNG through symbolic link '\(outputURL.path)'."])
        }
        guard let dest = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw StageDocumentError.validationFailed(["Failed to create PNG destination at '\(outputURL.path)'."])
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw StageDocumentError.validationFailed(["Failed to finalize PNG at '\(outputURL.path)'."])
        }

        return StageRenderArtifact(
            variantID: variant.id,
            theme: theme.rawValue,
            locale: locale.rawValue,
            outputPath: outputURL.path,
            width: cgImage.width,
            height: cgImage.height,
            mode: "headless"
        )
    }
}
