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
