import Foundation
import Testing
@testable import FaberSpecEngine
@testable import FaberSpecRegistry

@Suite("FaberSpecRegistry Tests")
struct FaberSpecRegistryTests {
    private struct MockToolchainRunner: ToolchainCommandRunner {
        let handler: @Sendable (String, [String]) -> ToolchainCommandOutput

        func run(executablePath: String, arguments: [String]) -> ToolchainCommandOutput {
            handler(executablePath, arguments)
        }
    }

    @Test("Registry exposes all 7 platforms with versioned icon and UI specs")
    func exposesAllSevenPlatforms() {
        let registry = FaberSpecRegistry.shared
        #expect(registry.allPlatforms.count == 7)
        #expect(registry.allIconSpecs.count == 7)
        #expect(registry.allUISpecs.count == 7)

        for platform in PlatformID.allCases {
            let icon = registry.iconSpec(for: platform)
            let ui = registry.uiSpec(for: platform)
            #expect(icon.platform == platform)
            #expect(ui.platform == platform)
            #expect(icon.canvasSizePx > 0)
            #expect(!icon.requiredSizesPx.isEmpty)
            #expect(!icon.packagingFormats.isEmpty)
            #expect(ui.tokenEcosystem == platform.primaryTokenEcosystem)
            #expect(ui.tokenFileName == platform.primaryTokenEcosystem.fileName)
        }
    }

    @Test("Apple macOS and iOS specs encode exact r=0.2237 continuous squircle geometry")
    func appleContinuousSquircleGeometry() {
        let registry = FaberSpecRegistry.shared
        for platform in [PlatformID.macos, PlatformID.ios] {
            let mask = registry.maskGeometry(for: platform)
            #expect(mask.shape == .continuousSquircle)
            #expect(abs(mask.cornerRadiusRatio - 0.2237) < 0.00001)
            #expect(mask.superellipseExponent == 5.0)
            #expect(mask.requiresFullBleedCanvas == true)
            #expect(mask.forbidsBakedShadows == true)

            let icon = registry.iconSpec(for: platform)
            #expect(icon.canvasSizePx == 1024)
            #expect(icon.supportsLiquidGlass == true)
            #expect(icon.supportsLayeredIcon == true)
            #expect(icon.appearanceVariants.contains("clear"))
            #expect(icon.appearanceVariants.contains("tinted"))
        }
    }

    @Test("Android spec defines all 6 adaptive launcher masks with 18/108 bleed and 66/108 safe circle")
    func androidSixAdaptiveMasks() {
        let registry = FaberSpecRegistry.shared
        let masks = registry.allMaskGeometries(for: .android)
        #expect(masks.count == 6)

        let shapes = Set(masks.map(\.shape))
        let expected: Set<MaskShapeKind> = [
            .adaptiveCircle,
            .adaptiveSquircle,
            .adaptiveRoundedSquare,
            .adaptiveTeardrop,
            .adaptiveCylinder,
            .adaptivePebble,
        ]
        #expect(shapes == expected)

        for mask in masks {
            #expect(abs(mask.bleedTrimFraction - (18.0 / 108.0)) < 0.0001)
            #expect(abs((mask.safeZone.circularDiameterRatio ?? 0) - (66.0 / 108.0)) < 0.0001)
            #expect(mask.requiresFullBleedCanvas == true)
        }
    }

    @Test("Windows plated/unplated, Linux hicolor, HarmonyOS, and Web maskable 80% specs are accurate")
    func crossPlatformMaskSpecs() {
        let registry = FaberSpecRegistry.shared

        // Windows: unplated primary + plated alternate
        let winMasks = registry.allMaskGeometries(for: .windows)
        #expect(winMasks.count == 2)
        #expect(winMasks.contains { $0.shape == .unplatedTransparent })
        #expect(winMasks.contains { $0.shape == .platedSquare })

        // Linux: freeform hicolor
        let linuxMask = registry.maskGeometry(for: .linux)
        #expect(linuxMask.shape == .freeformHicolor)
        #expect(linuxMask.requiresFullBleedCanvas == false)

        // HarmonyOS NEXT: rounded square, layered 1024
        let harmonyIcon = registry.iconSpec(for: .harmonyos)
        #expect(harmonyIcon.canvasSizePx == 1024)
        #expect(harmonyIcon.supportsLayeredIcon == true)
        #expect(harmonyIcon.primaryMask.shape == .harmonyRoundedSquare)
        #expect(abs(harmonyIcon.primaryMask.cornerRadiusRatio - 0.22) < 0.001)

        // Web PWA: maskable 80% safe circle + any square
        let webMasks = registry.allMaskGeometries(for: .web)
        #expect(webMasks.count == 2)
        let maskable = registry.maskGeometry(for: .web)
        #expect(maskable.shape == .webMaskableCircle)
        #expect(abs((maskable.safeZone.circularDiameterRatio ?? 0) - 0.80) < 0.0001)
        #expect(maskable.requiresFullBleedCanvas == true)
    }

    @Test("Normalized mask contours remain bounded inside [0, 1] x [0, 1] for every mask")
    func maskContourSamplingBounds() {
        let registry = FaberSpecRegistry.shared
        for platform in PlatformID.allCases {
            for mask in registry.allMaskGeometries(for: platform) {
                let pts = mask.sampleNormalizedContour(pointCount: 64)
                #expect(pts.count >= 64)
                for pt in pts {
                    #expect(pt.x >= -0.0001 && pt.x <= 1.0001)
                    #expect(pt.y >= -0.0001 && pt.y <= 1.0001)
                }
            }
        }
    }

    @Test("Only macOS supports utility.menu-bar archetype")
    func menuBarArchetypeRestrictedToMacOS() {
        let registry = FaberSpecRegistry.shared
        for platform in PlatformID.allCases {
            let ui = registry.uiSpec(for: platform)
            if platform == .macos {
                #expect(platform.supportsMenuBarArchetype == true)
                #expect(ui.supportedArchetypes.contains("utility.menu-bar"))
            } else {
                #expect(platform.supportsMenuBarArchetype == false)
                #expect(!ui.supportedArchetypes.contains("utility.menu-bar"))
            }
        }
    }

    @Test("CartridgeLoader loads and validates all 7 repository stack manifests")
    func loadsAllSevenRepositoryCartridges() throws {
        // Resolve repository root relative to this test file: Tests/FaberSpecRegistryTests/FaberSpecRegistryTests.swift
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let stacksURL = repoRoot.appendingPathComponent("stacks", isDirectory: true)

        let loaded = try FaberSpecRegistry.shared.loadCartridges(from: stacksURL)
        #expect(loaded.count == 7)

        for platform in PlatformID.allCases {
            let bundle = try #require(loaded[platform])
            #expect(bundle.cartridge.platform == platform)
            #expect(bundle.pinsLock.platform == platform)
            #expect(bundle.sources.platform == platform)
            #expect(bundle.cartridge.tokenEcosystem == platform.primaryTokenEcosystem)
            #expect(bundle.cartridge.tokenFileName == platform.primaryTokenEcosystem.fileName)
            #expect(bundle.pinsLock.specDigestSHA256.count == 64)
            #expect(!bundle.sources.authoritativeSources.isEmpty)
        }
    }

    @Test("CartridgeLoader reports missing file error cleanly")
    func cartridgeLoaderMissingFileError() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-missing-stacks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let loader = CartridgeLoader()
        #expect(throws: CartridgeLoaderError.missingFile(platform: .macos, fileName: "cartridge.json")) {
            _ = try loader.load(platform: .macos, stacksRootURL: tmp)
        }
    }

    @Test("SpecFreshnessAuditor classifies fresh, stale, and unavailable toolchains accurately")
    func specFreshnessAuditorStates() {
        // 1. Fresh
        let freshRunner = MockToolchainRunner { _, args in
            if args == ["xcodebuild", "-version"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "Xcode 26.2\nBuild version 26C55", stderr: "")
            }
            if args == ["--sdk", "macosx", "--show-sdk-version"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "26.2\n", stderr: "")
            }
            if args == ["--sdk", "iphoneos", "--show-sdk-version"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "26.2\n", stderr: "")
            }
            if args == ["actool", "--version"] {
                return ToolchainCommandOutput(
                    exitCode: 0,
                    stdout: "<key>short-bundle-version</key><string>26.2</string>",
                    stderr: ""
                )
            }
            if args == ["--find", "ictool"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "/Applications/Xcode.app/Contents/Developer/usr/bin/ictool\n", stderr: "")
            }
            return ToolchainCommandOutput(exitCode: 1, stdout: "", stderr: "unexpected")
        }
        let freshReport = SpecFreshnessAuditor(runner: freshRunner).audit(expectedMinMacOSSDK: 26.0, timestamp: "2026-04-15T00:00:00Z")
        #expect(freshReport.status == .fresh)
        #expect(freshReport.macosSDKVersion == "26.2")
        #expect(freshReport.iosSDKVersion == "26.2")
        #expect(freshReport.warnings.isEmpty)

        let baselineOnly = MockToolchainRunner { _, args in
            if args == ["--sdk", "macosx", "--show-sdk-version"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "26.0", stderr: "")
            }
            return ToolchainCommandOutput(exitCode: args == ["actool", "--version"] ? 0 : 1, stdout: "", stderr: "")
        }
        let baseline = SpecFreshnessAuditor(runner: baselineOnly).audit(expectedMinMacOSSDK: 26.0)
        #expect(baseline.status == .fresh)
        #expect(baseline.warnings.count == 1 && baseline.warnings[0].contains("ictool"))

        // 2. Stale (older macOS SDK 15.4)
        let staleRunner = MockToolchainRunner { _, args in
            if args == ["--sdk", "macosx", "--show-sdk-version"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "15.4\n", stderr: "")
            }
            if args == ["actool", "--version"] {
                return ToolchainCommandOutput(exitCode: 0, stdout: "<key>short-bundle-version</key><string>16.3</string>", stderr: "")
            }
            return ToolchainCommandOutput(exitCode: 1, stdout: "", stderr: "not found")
        }
        let staleReport = SpecFreshnessAuditor(runner: staleRunner).audit(expectedMinMacOSSDK: 26.0, timestamp: "2026-04-15T00:00:00Z")
        #expect(staleReport.status == .stale)
        #expect(!staleReport.warnings.isEmpty)

        // 3. Unavailable (all tools missing -> safe fallback)
        let missingRunner = MockToolchainRunner { _, _ in
            ToolchainCommandOutput(exitCode: 127, stdout: "", stderr: "Executable not found")
        }
        let unavailableReport = SpecFreshnessAuditor(runner: missingRunner).audit(timestamp: "2026-04-15T00:00:00Z")
        #expect(unavailableReport.status == .unavailable)
        #expect(unavailableReport.probes.count == 5)
        #expect(!unavailableReport.warnings.isEmpty)
    }
}
