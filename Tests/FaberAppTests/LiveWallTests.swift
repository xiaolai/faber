import AppKit
import CoreGraphics
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

@Suite("Faber Live Surface Coordinate & Frame Tests")
struct LiveWallTests {
    @Test("LiveSurfaceCoordinateMapper maps aspect-fit clicks to native pixels, ignores letterbox margins, and reads true DPI-independent PNG pixels")
    func coordinateMappingAndDPIAwarePixelSize() throws {
        // 1. Portrait image (1080x2400) inside wide container (600x400) -> fitted width=180, height=400, originX=210
        let container = CGSize(width: 600, height: 400)
        let portraitPixels = CGSize(width: 1080, height: 2400)
        let fitted = LiveSurfaceCoordinateMapper.aspectFitRect(containerSize: container, imageSize: portraitPixels)
        #expect(abs(fitted.origin.x - 210) < 0.01)
        #expect(abs(fitted.origin.y - 0) < 0.01)
        #expect(abs(fitted.size.width - 180) < 0.01)
        #expect(abs(fitted.size.height - 400) < 0.01)

        // Left & right letterbox margins must return nil (no misfire)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 50, y: 200), containerSize: container, imagePixelSize: portraitPixels) == nil)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 500, y: 200), containerSize: container, imagePixelSize: portraitPixels) == nil)

        // Center of fitted rect maps to (540, 1200)
        let centerTap = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 300, y: 200), containerSize: container, imagePixelSize: portraitPixels)
        )
        #expect(centerTap.pixelX == 540)
        #expect(centerTap.pixelY == 1200)

        // Top-left & bottom-right inside fitted rect clamp cleanly to [0, width-1] x [0, height-1]
        let topLeft = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 210, y: 0), containerSize: container, imagePixelSize: portraitPixels)
        )
        #expect(topLeft.pixelX == 0)
        #expect(topLeft.pixelY == 0)

        let bottomRight = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 389.9, y: 399.9), containerSize: container, imagePixelSize: portraitPixels)
        )
        #expect(bottomRight.pixelX == 1079)
        #expect(bottomRight.pixelY == 2399)

        // 2. Landscape image (2560x1600) inside tall container (400x600) -> top/bottom letterbox margins ignored
        let tallContainer = CGSize(width: 400, height: 600)
        let landscapePixels = CGSize(width: 2560, height: 1600)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 200, y: 10), containerSize: tallContainer, imagePixelSize: landscapePixels) == nil)
        #expect(LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 200, y: 590), containerSize: tallContainer, imagePixelSize: landscapePixels) == nil)
        let landscapeCenter = try #require(
            LiveSurfaceCoordinateMapper.mapTap(point: CGPoint(x: 200, y: 300), containerSize: tallContainer, imagePixelSize: landscapePixels)
        )
        #expect(landscapeCenter.pixelX == 1280)
        #expect(landscapeCenter.pixelY == 800)

        // 3. DPI-scaled NSImage (size=500x1000 points, native backing=1000x2000 pixels) must return 1000x2000
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 1000,
                pixelsHigh: 2000,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        rep.size = NSSize(width: 500, height: 1000)
        let hiDPIImage = NSImage(size: NSSize(width: 500, height: 1000))
        hiDPIImage.addRepresentation(rep)
        let detectedPixels = try #require(LiveSurfaceCoordinateMapper.nativePixelSize(of: hiDPIImage))
        #expect(Int(detectedPixels.width) == 1000)
        #expect(Int(detectedPixels.height) == 2000)
    }

    @Test("LiveSurface renders FBM1 frames through MediaSocketFrameView with zero WKWebView or polling")
    @MainActor
    func mediaSocketFrameViewReplacesWKWebViewAndPolling() throws {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 8,
                pixelsHigh: 8,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let header = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: [.keyframe],
            sessionHash: MediaFrameHeader.sessionHash("s-harm-1"),
            generation: 2,
            seq: 7,
            ptsNs: 700,
            width: 8,
            height: 8,
            payloadLen: UInt32(png.count)
        )
        let frame = MediaFrame(header: header, payload: png)
        let decoded = try #require(DecodedMediaFrame.decode(from: frame, sessionId: "s-harm-1"))
        #expect(decoded.header.captureKind == .sampledPreview)
        #expect(decoded.header.generation == 2)
        #expect(decoded.header.seq == 7)

        let liveView = MediaSocketFrameView(
            platform: .web,
            frame: decoded,
            statusWord: .sampled,
            scaleMode: .fit,
            overlayMode: .off,
            isApplying: false,
            isAsleep: false,
            isHeld: false,
            isPinModeEnabled: false,
            observation: nil,
            hoveredNode: nil,
            pins: []
        )
        _ = liveView.body

        let asleepView = MediaSocketFrameView(
            platform: .macos,
            frame: decoded,
            statusWord: .asleep,
            scaleMode: .oneToOne,
            overlayMode: .hitTargets,
            isApplying: true,
            isAsleep: true,
            isHeld: true,
            isPinModeEnabled: true,
            observation: nil,
            hoveredNode: nil,
            pins: []
        )
        _ = asleepView.body

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let liveWallDir = repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/LiveWall", isDirectory: true)
        let enumerator = try #require(FileManager.default.enumerator(at: liveWallDir, includingPropertiesForKeys: nil))
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let text = try String(contentsOf: fileURL, encoding: .utf8)
            let codeOnly = text
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            #expect(!codeOnly.contains("WKWebView"))
            #expect(!codeOnly.contains("LiveWebSurfaceView"))
            #expect(!codeOnly.contains("runLiveSyncLoop"))
            #expect(!codeOnly.contains("Runtime Not Provisioned"))
        }
    }
}
