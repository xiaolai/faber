import AppKit
import CoreGraphics
import FaberCore
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Project Icon Auto-Discovery & Dock Invariance Tests")
struct ProjectIconDiscoveryTests {
    // MARK: - Helpers

    private func makeSolidPNG(
        size: Int,
        r: CGFloat,
        g: CGFloat,
        b: CGFloat,
        a: CGFloat = 1.0
    ) throws -> Data {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(
            CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )
        )
        ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
        ctx.setFillColor(red: r, green: g, blue: b, alpha: a)
        if a < 1.0 {
            // Draw centered opaque disc on transparent canvas for foreground glyphs
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
            let inset = CGFloat(size) * 0.2
            ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2))
        } else {
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        }
        let img = try #require(ctx.makeImage())
        return try LayerNormalizer.pngData(from: img)
    }

    private func writeFile(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private func makeMinimalSVGData(fillHex: String = "#E63946") -> Data {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128">
          <circle cx="64" cy="64" r="44" fill="\(fillHex)"/>
        </svg>
        """
        return Data(svg.utf8)
    }

    private func makeValidAppleIconBundle(at bundleURL: URL, layerName: String = "Fixture Emblem") throws {
        let fgPNG = try makeSolidPNG(size: 256, r: 0.90, g: 0.25, b: 0.30, a: 0.5)
        let bgPNG = try makeSolidPNG(size: 256, r: 0.12, g: 0.16, b: 0.24, a: 1.0)
        let manifest = AppleIconManifest(
            fill: AppleIconFill(color: SRGBColor(red: 0.12, green: 0.16, blue: 0.24, alpha: 1.0)),
            groups: [
                AppleIconGroup(
                    name: layerName,
                    layers: [
                        AppleIconLayer(
                            name: layerName,
                            imageName: "fg_fixture.png",
                            glass: true,
                            position: AppleIconPosition(scale: 0.80)
                        )
                    ],
                    specular: false,
                    shadow: AppleIconShadow(kind: .neutral, opacity: 0.25)
                ),
                AppleIconGroup(
                    name: "Background",
                    layers: [
                        AppleIconLayer(name: "Solid Background", imageName: "bg_fixture.png", glass: false)
                    ]
                ),
            ]
        )
        let bundle = AppleIconBundle(
            manifest: manifest,
            assets: ["fg_fixture.png": fgPNG, "bg_fixture.png": bgPNG]
        )
        try AppleIconBundleCodec.write(bundle, to: bundleURL)
    }

    // MARK: - 1. Fixture Repo Priority & Auto-Import

    @Test("Opening a fixture repo prioritizes .icon bundle, ignores build folders, and auto-imports real artwork instead of Faber sample")
    @MainActor
    func fixtureRepoWithAppleIconBundleAutoImportsRealIcon() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-icon-discovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: repo) }

        // 1. Valid Apple .icon bundle
        try makeValidAppleIconBundle(
            at: repo.appendingPathComponent("apple/Apps/Shared/FixtureApp.icon", isDirectory: true),
            layerName: "Fixture Mascot"
        )
        // 2. AppIcon.appiconset
        try writeFile(
            try makeSolidPNG(size: 512, r: 0.2, g: 0.6, b: 0.9),
            to: repo.appendingPathComponent("apple/Assets.xcassets/AppIcon.appiconset/icon_512.png")
        )
        // 3. Multi-platform icons + tray icon
        try writeFile(
            try makeSolidPNG(size: 192, r: 0.3, g: 0.8, b: 0.4),
            to: repo.appendingPathComponent("android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")
        )
        try writeFile(
            try makeSolidPNG(size: 150, r: 0.2, g: 0.5, b: 0.9),
            to: repo.appendingPathComponent("windows/Assets/Square150x150Logo.png")
        )
        try writeFile(
            try makeSolidPNG(size: 512, r: 0.8, g: 0.4, b: 0.2),
            to: repo.appendingPathComponent("harmony/AppScope/resources/base/media/app_icon_512.png")
        )
        try writeFile(
            makeMinimalSVGData(),
            to: repo.appendingPathComponent("web/public/brand/favicon.svg")
        )
        try writeFile(
            try makeSolidPNG(size: 64, r: 0.1, g: 0.1, b: 0.1, a: 0.5),
            to: repo.appendingPathComponent("apple/Resources/FixtureTrayIconTemplate@3x.png")
        )
        // 4. Ignored directories must NEVER be discovered
        try makeValidAppleIconBundle(
            at: repo.appendingPathComponent("node_modules/fake/AppIcon.icon", isDirectory: true),
            layerName: "Ignored NodeModules"
        )
        try writeFile(
            try makeSolidPNG(size: 1024, r: 1, g: 0, b: 0),
            to: repo.appendingPathComponent(".build/icon-1024.png")
        )
        try writeFile(
            try makeSolidPNG(size: 512, r: 1, g: 0, b: 0),
            to: repo.appendingPathComponent("web/.next/static/media/icon-512.png")
        )

        let studio = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        studio.syncFromWorkbenchProject(
            name: "FixtureApp",
            bundleIdentifier: "com.example.fixture",
            projectURL: repo
        )

        #expect(studio.isStandaloneIconMode == false)
        #expect(studio.project.name == "FixtureApp")
        #expect(studio.activeProjectIconID == "apple/Apps/Shared/FixtureApp.icon")
        #expect(studio.project.foregroundLayers.first?.name == "Fixture Mascot")
        #expect(studio.project.foregroundLayers.first?.assetPath != StarterArtwork.templateSVGAssetName)
        #expect(studio.activeTrayProjectIconID == "apple/Resources/FixtureTrayIconTemplate@3x.png")
        #expect(studio.customTrayAssetName == "FixtureTrayIconTemplate@3x")
        #expect(studio.studioPreviewImage != nil)
        #expect(studio.previewImage != nil)

        // Verify ignored directories were excluded
        let paths = studio.discoveredProjectIcons.map(\.relativePath)
        #expect(!paths.contains(where: { $0.contains("node_modules") || $0.contains(".build") || $0.contains(".next") }))

        // Verify multi-platform icons are listed for inspection/switching
        let platforms = Set(studio.discoveredProjectIcons.map(\.platform))
        #expect(platforms.contains(.apple))
        #expect(platforms.contains(.android))
        #expect(platforms.contains(.windows))
        #expect(platforms.contains(.harmony))
        #expect(platforms.contains(.web))
        #expect(platforms.contains(.tray))

        // Switching to another discovered icon updates the active icon cleanly
        let webIcon = try #require(studio.discoveredProjectIcons.first(where: { $0.platform == .web }))
        studio.selectDiscoveredProjectIcon(webIcon)
        #expect(studio.activeProjectIconID == webIcon.id)
        #expect(studio.project.foregroundLayers.first?.name == webIcon.displayName)
    }

    @Test("AppIcon.appiconset picks highest-resolution PNG when no .icon bundle is present")
    @MainActor
    func appIconSetPicksHighestResolutionPNG() throws {
        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-appiconset-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: repo) }

        try writeFile(
            try makeSolidPNG(size: 128, r: 0.2, g: 0.2, b: 0.8),
            to: repo.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset/icon_128.png")
        )
        try writeFile(
            try makeSolidPNG(size: 1024, r: 0.1, g: 0.7, b: 0.5),
            to: repo.appendingPathComponent("App/Assets.xcassets/AppIcon.appiconset/icon_1024.png")
        )
        try writeFile(
            makeMinimalSVGData(),
            to: repo.appendingPathComponent("assets/logo.svg")
        )

        let discovery = ProjectIconDiscovery.discover(in: repo)
        let primary = try #require(discovery.primaryAppIcon)
        #expect(primary.kind == .appIconSet)
        #expect(primary.pixelSize == 1024)
        #expect(primary.url.lastPathComponent == "icon_1024.png")

        let studio = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        studio.syncFromWorkbenchProject(name: "IconSetApp", bundleIdentifier: "com.example.iconset", projectURL: repo)
        #expect(studio.activeProjectIconID == primary.id)
        #expect(studio.project.foregroundLayers.count == 1)
        #expect(studio.project.foregroundLayers.first?.assetPath != StarterArtwork.templateSVGAssetName)
    }

    @Test("Zero-icon project and Standalone Icon mode use neutral blank canvas, never Faber sample icon")
    @MainActor
    func emptyRepoAndStandaloneModeNeverShowFaberSampleIcon() throws {
        let emptyRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-empty-repo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: emptyRepo) }
        try FileManager.default.createDirectory(at: emptyRepo, withIntermediateDirectories: true)

        let studio = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        studio.syncFromWorkbenchProject(name: "EmptyProj", bundleIdentifier: nil, projectURL: emptyRepo)

        #expect(studio.discoveredProjectIcons.isEmpty)
        #expect(studio.activeProjectIconID == nil)
        #expect(studio.project.foregroundLayers.isEmpty)
        #expect(studio.assets[StarterArtwork.templateSVGAssetName] == nil)

        // Now link a repo with an icon, detach to Standalone, then re-link
        let iconRepo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-svg-repo-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: iconRepo) }
        try writeFile(makeMinimalSVGData(), to: iconRepo.appendingPathComponent("assets/app-icon.svg"))

        studio.syncFromWorkbenchProject(name: "SVGProj", bundleIdentifier: "com.example.svg", projectURL: iconRepo)
        #expect(studio.project.foregroundLayers.count == 1)
        #expect(studio.activeProjectIconID == "assets/app-icon.svg")

        // Detach to Standalone Icon mode -> neutral blank canvas
        studio.enterStandaloneIconMode()
        #expect(studio.isStandaloneIconMode == true)
        #expect(studio.project.name == "Untitled Icon")
        #expect(studio.project.foregroundLayers.isEmpty)
        #expect(studio.discoveredProjectIcons.isEmpty)
        #expect(studio.assets[StarterArtwork.templateSVGAssetName] == nil)

        // Switch back from Standalone Icon to linked project -> re-imports project icon
        studio.syncFromWorkbenchProject(
            name: "SVGProj",
            bundleIdentifier: "com.example.svg",
            projectURL: iconRepo,
            forceReloadIcons: true
        )
        #expect(studio.isStandaloneIconMode == false)
        #expect(studio.project.name == "SVGProj")
        #expect(studio.activeProjectIconID == "assets/app-icon.svg")
        #expect(studio.project.foregroundLayers.count == 1)
    }

    // MARK: - 2. Real Mochie Clients Repo Discovery (Read-Only)

    @Test("Read-only discovery against mochie/clients finds Mochie.icon, tray icon, and multi-platform icons")
    @MainActor
    func realMochieClientsRepoDiscovery() throws {
        let mochieClientsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("github/xiaolai/myprojects/mochie/clients", isDirectory: true)
        guard FileManager.default.fileExists(atPath: mochieClientsURL.path) else {
            return
        }

        let discovery = ProjectIconDiscovery.discover(in: mochieClientsURL)
        let primary = try #require(discovery.primaryAppIcon)
        #expect(primary.kind == .appleIconBundle)
        #expect(primary.relativePath == "apple/Apps/Shared/Mochie.icon")

        let tray = try #require(discovery.primaryTrayIcon)
        #expect(tray.isTray == true)
        #expect(tray.relativePath.contains("MochieTrayIconTemplate"))

        let platforms = Set(discovery.discoveredIcons.map(\.platform))
        #expect(platforms.contains(.apple))
        #expect(platforms.contains(.android))
        #expect(platforms.contains(.windows))
        #expect(platforms.contains(.harmony))
        #expect(platforms.contains(.web))
        #expect(platforms.contains(.tray))

        // Auto-importing into StudioViewModel loads Mochie's real foreground layer, never Faber's sample
        let studio = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        studio.syncFromWorkbenchProject(
            name: "Mochie",
            bundleIdentifier: "im.mochie.app",
            projectURL: mochieClientsURL
        )
        #expect(studio.activeProjectIconID == "apple/Apps/Shared/Mochie.icon")
        #expect(studio.project.foregroundLayers.contains(where: { $0.name == "mochie-wink-foreground" }))
        #expect(!studio.project.foregroundLayers.contains(where: { $0.assetPath == StarterArtwork.templateSVGAssetName }))
        #expect(studio.studioPreviewImage != nil)
    }

    // MARK: - 3. Dock Icon Invariance + Update Badge Preservation

    @Test("StudioViewModel never overwrites NSApp.applicationIconImage while FaberUpdateController Dock badge still works")
    @MainActor
    func dockIconIsNeverOverwrittenWhileUpdateBadgeStillWorks() throws {
        let sentinelIcon = NSImage(size: NSSize(width: 64, height: 64))
        if let app = NSApp {
            app.applicationIconImage = sentinelIcon
        }

        let repo = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-dock-guard-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        try writeFile(makeMinimalSVGData(), to: repo.appendingPathComponent("assets/app-icon.svg"))

        let studio = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        studio.syncFromWorkbenchProject(name: "OtherApp", bundleIdentifier: "com.example.other", projectURL: repo)
        studio.selectedAppearance = .dark
        studio.selectPreset(.emeraldGlow)
        studio.enterStandaloneIconMode()

        if let app = NSApp {
            #expect(app.applicationIconImage === sentinelIcon)
        }

        var appliedBadges: [String?] = []
        let updateController = FaberUpdateController(
            checker: FaberUpdateChecker(
                feedURL: FaberUpdateChecker.defaultFeedURL,
                currentVersion: FaberVersionIdentity(version: "0.7.0", build: 1)
            ),
            dockBadgeApplier: { label in
                appliedBadges.append(label)
            }
        )
        let update = FaberAvailableUpdate(
            version: "0.8.0",
            notes: "Test",
            downloadURL: nil,
            releasePageURL: URL(string: "https://github.com/xiaolai/faber/releases/tag/v0.8.0")
        )
        updateController.setSimulatedAvailableUpdate(update)
        #expect(updateController.badgeState.showsBadge == true)
        #expect(appliedBadges.last == "●")
    }
}
