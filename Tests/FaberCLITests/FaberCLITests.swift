#if !FABER_APP_STORE
import CoreGraphics
import Foundation
import FaberCore
import Testing

@Suite("Faber Headless CLI End-to-End Tests")
struct FaberCLITests {
    // MARK: - Helpers

    private struct CLIResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private func cliExecutableURL() throws -> URL {
        // Locate the compiled `faber` executable in SwiftPM's build products directory.
        let fm = FileManager.default
        var candidates: [URL] = []

        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            let dir = bundle.bundleURL.deletingLastPathComponent()
            candidates.append(dir.appendingPathComponent("faber"))
        }

        // Package root derived from `#filePath` (`.../Tests/FaberCLITests/FaberCLITests.swift`).
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        candidates.append(packageRoot.appendingPathComponent(".build/debug/faber"))
        candidates.append(packageRoot.appendingPathComponent(".build/arm64-apple-macosx/debug/faber"))
        candidates.append(packageRoot.appendingPathComponent(".build/x86_64-apple-macosx/debug/faber"))
        candidates.append(packageRoot.appendingPathComponent(".build/release/faber"))

        for candidate in candidates {
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }

        struct MissingBinaryError: Error, CustomStringConvertible {
            let searched: [String]
            var description: String {
                "Could not locate built faber executable. Searched: \(searched.joined(separator: ", "))"
            }
        }
        throw MissingBinaryError(searched: candidates.map(\.path))
    }

    private func runCLI(_ arguments: [String]) throws -> CLIResult {
        let executable = try cliExecutableURL()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        final class DataBox: @unchecked Sendable {
            var data = Data()
        }
        let stdoutBox = DataBox()
        let stderrBox = DataBox()
        let group = DispatchGroup()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stdoutBox.data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            stderrBox.data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        process.waitUntilExit()

        return CLIResult(
            exitCode: process.terminationStatus,
            stdout: String(data: stdoutBox.data, encoding: .utf8) ?? "",
            stderr: String(data: stderrBox.data, encoding: .utf8) ?? ""
        )
    }

    private func makeTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Generates an opaque studio image (colored circle centered on a uniform warm backdrop)
    /// suitable for testing both `import-foreground` and `sample-background`.
    private func writeStudioReferenceImage(to url: URL, size: Int = 512) throws {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        // Warm cream perimeter backdrop
        ctx.setFillColor(red: 0.96, green: 0.94, blue: 0.89, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        // High-contrast crimson emblem centered in the middle 44%
        let inset = CGFloat(size) * 0.28
        ctx.setFillColor(red: 0.82, green: 0.16, blue: 0.18, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2))

        let image = ctx.makeImage()!
        let pngData = try LayerNormalizer.pngData(from: image)
        try pngData.write(to: url, options: .atomic)
    }

    private func readAlpha(_ image: CGImage, x: Int, y: Int) -> UInt8 {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixels[y * bytesPerRow + x * 4 + 3]
    }

    // MARK: - Global Flags & Help

    @Test("--help, --version, and targets succeed with expected output")
    func helpVersionAndTargets() throws {
        let helpRes = try runCLI(["--help"])
        #expect(helpRes.exitCode == 0)
        #expect(helpRes.stdout.contains("faber"))
        #expect(helpRes.stdout.contains("import-foreground"))
        #expect(helpRes.stdout.contains("sample-background"))
        #expect(helpRes.stdout.contains("validate"))
        #expect(helpRes.stdout.contains("build"))

        let versionRes = try runCLI(["--version"])
        #expect(versionRes.exitCode == 0)
        #expect(versionRes.stdout.contains("faber"))

        let targetsRes = try runCLI(["targets", "--json"])
        #expect(targetsRes.exitCode == 0)
        let targets = try JSONDecoder().decode([String].self, from: Data(targetsRes.stdout.utf8))
        #expect(targets == ["apple", "android", "windows", "linux", "harmony", "web"])

        let unknownRes = try runCLI(["nonexistent-cmd"])
        #expect(unknownRes.exitCode == 2)
        #expect(unknownRes.stderr.contains("Unknown command"))
    }

    // MARK: - init

    @Test("init creates faber.json and starter foreground/background PNGs for each material")
    func initProjectCommand() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-init")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let projectDir = tmp.appendingPathComponent("StarterApp", isDirectory: true)
        let res = try runCLI([
            "init", projectDir.path,
            "--name", "Starter App",
            "--material", "obsidian",
            "--json",
        ])
        #expect(res.exitCode == 0, "stderr: \(res.stderr)")

        let json = try JSONSerialization.jsonObject(with: Data(res.stdout.utf8)) as? [String: Any]
        #expect(json?["appName"] as? String == "Starter App")
        #expect(json?["material"] as? String == "obsidian")

        let fm = FileManager.default
        let projectJSON = projectDir.appendingPathComponent("faber.json")
        let fgPNG = projectDir.appendingPathComponent("Assets/fg_mark.png")
        let bgPNG = projectDir.appendingPathComponent("Assets/bg_obsidian.png")

        #expect(fm.fileExists(atPath: projectJSON.path))
        #expect(fm.fileExists(atPath: fgPNG.path))
        #expect(fm.fileExists(atPath: bgPNG.path))

        let fgDims = LayerNormalizer.rasterDimensions(from: try Data(contentsOf: fgPNG))
        let bgDims = LayerNormalizer.rasterDimensions(from: try Data(contentsOf: bgPNG))
        #expect(fgDims == CGSize(width: 1024, height: 1024))
        #expect(bgDims == CGSize(width: 1024, height: 1024))
    }

    // MARK: - import-foreground & sample-background

    @Test("import-foreground produces edge-to-edge 1024x1024 transparent PNG and sample-background produces opaque 1024x1024 PNG")
    func importForegroundAndSampleBackground() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-vision")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let refImage = tmp.appendingPathComponent("reference.png")
        try writeStudioReferenceImage(to: refImage, size: 512)

        // 1. import-foreground
        let fgOut = tmp.appendingPathComponent("out/fg_clean.png")
        let fgRes = try runCLI([
            "import-foreground", refImage.path,
            "--out", fgOut.path,
            "--no-vision",
            "--json",
        ])
        #expect(fgRes.exitCode == 0, "stderr: \(fgRes.stderr)")
        #expect(FileManager.default.fileExists(atPath: fgOut.path))

        let fgReceipt = try JSONSerialization.jsonObject(with: Data(fgRes.stdout.utf8)) as? [String: Any]
        #expect(fgReceipt?["width"] as? Int == 1024)
        #expect(fgReceipt?["height"] as? Int == 1024)
        #expect((fgReceipt?["bytes"] as? Int ?? 0) > 0)

        let fgImage = try LayerNormalizer.cgImage(from: Data(contentsOf: fgOut))
        #expect(fgImage.width == 1024)
        #expect(fgImage.height == 1024)
        // Corner should be transparent and center should be opaque.
        #expect(readAlpha(fgImage, x: 0, y: 0) == 0)
        #expect(readAlpha(fgImage, x: 512, y: 512) == 255)

        // 2. sample-background
        let bgOut = tmp.appendingPathComponent("out/bg_clean.png")
        let bgRes = try runCLI([
            "sample-background", refImage.path,
            "--out", bgOut.path,
            "--json",
        ])
        #expect(bgRes.exitCode == 0, "stderr: \(bgRes.stderr)")
        #expect(FileManager.default.fileExists(atPath: bgOut.path))

        let bgReceipt = try JSONSerialization.jsonObject(with: Data(bgRes.stdout.utf8)) as? [String: Any]
        #expect(bgReceipt?["width"] as? Int == 1024)
        #expect(bgReceipt?["height"] as? Int == 1024)

        let bgImage = try LayerNormalizer.cgImage(from: Data(contentsOf: bgOut))
        #expect(bgImage.width == 1024)
        #expect(bgImage.height == 1024)
        #expect(readAlpha(bgImage, x: 0, y: 0) == 255)
        #expect(readAlpha(bgImage, x: 512, y: 512) == 255)
    }

    // MARK: - validate

    @Test("validate passes valid projects and rejects path traversal, invalid scale, and missing assets")
    func validateProjectAndErrors() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-validate")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let projectDir = tmp.appendingPathComponent("ValidApp", isDirectory: true)
        let initRes = try runCLI(["init", projectDir.path, "--material", "editorial"])
        #expect(initRes.exitCode == 0)

        let projectJSON = projectDir.appendingPathComponent("faber.json")
        let validRes = try runCLI(["validate", projectJSON.path, "--json"])
        #expect(validRes.exitCode == 0, "stderr: \(validRes.stderr)")
        let validObj = try JSONSerialization.jsonObject(with: Data(validRes.stdout.utf8)) as? [String: Any]
        #expect(validObj?["valid"] as? Bool == true)
        #expect(validObj?["warnings"] is [String])
        #expect(validObj?["opticalCraft"] is [String: Any])

        // A valid project with a tiny low-contrast foreground surfaces non-breaking optical craft warnings.
        let tinyDir = tmp.appendingPathComponent("TinyCraftApp", isDirectory: true)
        let tinyInit = try runCLI(["init", tinyDir.path, "--material", "crisp-white"])
        #expect(tinyInit.exitCode == 0)
        let tinyJSONURL = tinyDir.appendingPathComponent("faber.json")
        var tinyProject = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: tinyJSONURL))
        tinyProject.foregroundLayers[0].scale = 0.20
        try JSONEncoder().encode(tinyProject).write(to: tinyJSONURL, options: .atomic)

        let tinyValJSON = try runCLI(["validate", tinyJSONURL.path, "--json"])
        #expect(tinyValJSON.exitCode == 0, "Optical warnings must remain non-breaking")
        let tinyObj = try JSONSerialization.jsonObject(with: Data(tinyValJSON.stdout.utf8)) as? [String: Any]
        #expect(tinyObj?["valid"] as? Bool == true)
        let tinyWarnings = tinyObj?["warnings"] as? [String] ?? []
        #expect(tinyWarnings.contains { $0.contains("tiny-size-too-small") })

        let tinyValText = try runCLI(["validate", tinyJSONURL.path])
        #expect(tinyValText.exitCode == 0)
        #expect(tinyValText.stdout.contains("VALID:"))
        #expect(tinyValText.stdout.contains("warning [tiny-size-too-small]:"))

        // Create an invalid project with path traversal + out-of-bounds scale.
        let badProject = IconProject(
            name: "BadApp",
            background: .proceduralMaterial(.crispWhite),
            foregroundLayers: [
                ForegroundLayer(name: "Traversal", assetPath: "../secret.png", scale: 3.5)
            ]
        )
        let badURL = tmp.appendingPathComponent("bad-project.json")
        try JSONEncoder().encode(badProject).write(to: badURL, options: .atomic)

        let invalidRes = try runCLI(["validate", badURL.path, "--json"])
        #expect(invalidRes.exitCode == 1)
        let invalidObj = try JSONSerialization.jsonObject(with: Data(invalidRes.stdout.utf8)) as? [String: Any]
        #expect(invalidObj?["valid"] as? Bool == false)
        let issues = invalidObj?["issues"] as? [String] ?? []
        #expect(issues.count >= 2)
        #expect(issues.contains { $0.contains("path traversal") })
        #expect(issues.contains { $0.contains("scale") })

        // Missing asset file in an otherwise valid schema.
        let missingAssetProject = IconProject(
            name: "MissingAssetApp",
            background: .proceduralMaterial(.emeraldGlow),
            foregroundLayers: [
                ForegroundLayer(name: "Missing", assetPath: "does_not_exist.png", scale: 0.75)
            ]
        )
        let missingURL = tmp.appendingPathComponent("missing-asset.json")
        try JSONEncoder().encode(missingAssetProject).write(to: missingURL, options: .atomic)

        let missingRes = try runCLI(["validate", missingURL.path])
        #expect(missingRes.exitCode == 1)
        #expect(missingRes.stderr.contains("does_not_exist.png"))
    }

    // MARK: - build (all 6 platforms + .icon round-trip)

    @Test("build compiles all 6 platforms (apple,android,windows,linux,harmony,web) with --json receipt and validates emitted .icon bundle")
    func buildAllPlatformsEndToEnd() throws {
        let tmp = try makeTempDirectory(prefix: "faber-cli-build")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let projectDir = tmp.appendingPathComponent("UniversalApp", isDirectory: true)
        let initRes = try runCLI([
            "init", projectDir.path,
            "--name", "Universal App",
            "--material", "glass",
        ])
        #expect(initRes.exitCode == 0, "stderr: \(initRes.stderr)")

        let outDir = tmp.appendingPathComponent("dist", isDirectory: true)
        let buildRes = try runCLI([
            "build", projectDir.appendingPathComponent("faber.json").path,
            "--targets", "apple,android,windows,linux,harmony,web",
            "--out", outDir.path,
            "--app-id", "com.lixiaolai.faber.universal",
            "--json",
        ])
        #expect(buildRes.exitCode == 0, "stderr: \(buildRes.stderr)")

        let receipt = try JSONSerialization.jsonObject(with: Data(buildRes.stdout.utf8)) as? [String: Any]
        #expect(receipt?["appName"] as? String == "Universal App")
        #expect(receipt?["appId"] as? String == "com.lixiaolai.faber.universal")
        let targetSummaries = receipt?["targets"] as? [[String: Any]] ?? []
        #expect(targetSummaries.count == 6)

        let builtTargets = Set(targetSummaries.compactMap { $0["target"] as? String })
        #expect(builtTargets == Set(["apple", "android", "windows", "linux", "harmony", "web"]))

        let fm = FileManager.default
        // Apple artifacts
        let appleIconBundle = outDir.appendingPathComponent("apple/AppIcon.icon")
        #expect(fm.fileExists(atPath: appleIconBundle.appendingPathComponent("icon.json").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("apple/Assets.car").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("apple/AppIcon.appiconset/Contents.json").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("apple/AppIcon.icns").path))

        // Cross-platform spot checks (including Wave 2 notification, badge, unplated, attention, and maskable assets)
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("android/res/mipmap-anydpi-v26/ic_launcher.xml").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("android/res/drawable-xxxhdpi/ic_stat_notify.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("windows/app.ico").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("windows/tray-light.ico").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("windows/tray-dark.ico").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("windows/BadgeLogo.scale-200.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("windows/Square44x44Logo.targetsize-48_altform-unplated.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("linux/hicolor/512x512/apps/com.lixiaolai.faber.universal.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("linux/hicolor/24x24/status/com.lixiaolai.faber.universal-attention-symbolic.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("harmony/layered_image.json").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("harmony/foreground.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("harmony/background.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("harmony/ic_notification.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("web/site.webmanifest").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("web/icon-maskable-192.png").path))
        #expect(fm.fileExists(atPath: outDir.appendingPathComponent("web/favicon-32x32.png").path))

        // Validate & rebuild directly from the emitted native Apple .icon bundle!
        let validateBundleRes = try runCLI(["validate", appleIconBundle.path, "--json"])
        #expect(validateBundleRes.exitCode == 0, "stderr: \(validateBundleRes.stderr)")

        let bundleOutDir = tmp.appendingPathComponent("dist-from-bundle", isDirectory: true)
        let buildBundleRes = try runCLI([
            "build", appleIconBundle.path,
            "--targets", "web,windows",
            "--out", bundleOutDir.path,
            "--app-id", "com.lixiaolai.faber.bundle",
            "--json",
        ])
        #expect(buildBundleRes.exitCode == 0, "stderr: \(buildBundleRes.stderr)")
        #expect(fm.fileExists(atPath: bundleOutDir.appendingPathComponent("web/site.webmanifest").path))
        #expect(fm.fileExists(atPath: bundleOutDir.appendingPathComponent("windows/app.ico").path))
    }

    @Test("Security & CLI hardening: missing option values, init no-overwrite, symlink escape, invalid SVG, oversized canvas")
    func securityAndCLIHardening() throws {
        let tmp = try makeTempDirectory(prefix: "hardening")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fm = FileManager.default

        // 1. Missing option value before another flag returns usage error (exit 2) with JSON envelope when --json is set.
        let missingVal = try runCLI(["build", "nonexistent.json", "--out", "--json"])
        #expect(missingVal.exitCode == 2)
        let missingValJSON = try JSONSerialization.jsonObject(with: Data(missingVal.stdout.utf8)) as? [String: Any]
        #expect(missingValJSON?["ok"] as? Bool == false)
        #expect((missingValJSON?["exitCode"] as? Int) == 2)

        // 2. Running init twice refuses to overwrite without --force; emits structured JSON error with --json; succeeds with --force.
        let projDir = tmp.appendingPathComponent("proj", isDirectory: true)
        let init1 = try runCLI(["init", projDir.path, "--name", "SafeApp", "--json"])
        #expect(init1.exitCode == 0)

        let init2 = try runCLI(["init", projDir.path, "--name", "SafeApp", "--json"])
        #expect(init2.exitCode != 0)
        let init2JSON = try JSONSerialization.jsonObject(with: Data(init2.stdout.utf8)) as? [String: Any]
        #expect(init2JSON?["ok"] as? Bool == false)
        let init2Error = init2JSON?["error"] as? [String: Any]
        #expect((init2Error?["message"] as? String)?.contains("--force") == true)

        let initForce = try runCLI(["init", projDir.path, "--name", "SafeApp", "--force", "--json"])
        #expect(initForce.exitCode == 0)

        // 3. Symlinked asset inside Assets/ is rejected by validate.
        let outsideFile = tmp.appendingPathComponent("outside.png")
        try Data(contentsOf: projDir.appendingPathComponent("Assets/fg_mark.png")).write(to: outsideFile)
        let symAsset = projDir.appendingPathComponent("Assets/fg_mark.png")
        try fm.removeItem(at: symAsset)
        try fm.createSymbolicLink(at: symAsset, withDestinationURL: outsideFile)

        let symVal = try runCLI(["validate", projDir.appendingPathComponent("faber.json").path, "--json"])
        #expect(symVal.exitCode == 1)

        // 4. Invalid SVG payload is rejected by validate.
        let badSVGDir = tmp.appendingPathComponent("badsvg", isDirectory: true)
        let initSvg = try runCLI(["init", badSVGDir.path, "--name", "BadSVG"])
        #expect(initSvg.exitCode == 0)
        try Data("<svg broken".utf8).write(to: badSVGDir.appendingPathComponent("Assets/bad.svg"))
        let jsonURL = badSVGDir.appendingPathComponent("faber.json")
        let rawJSON = try String(contentsOf: jsonURL, encoding: .utf8)
            .replacingOccurrences(of: "fg_mark.png", with: "bad.svg")
        try rawJSON.write(to: jsonURL, atomically: true, encoding: .utf8)
        let svgVal = try runCLI(["validate", jsonURL.path, "--json"])
        #expect(svgVal.exitCode == 1)

        // 5. Oversized --size is rejected with usage error (exit 2).
        let bigSize = try runCLI(["import-foreground", outsideFile.path, "--out", tmp.appendingPathComponent("out.png").path, "--size", "999999999"])
        #expect(bigSize.exitCode == 2)
    }
}
#endif
