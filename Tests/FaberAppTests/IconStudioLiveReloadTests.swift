import CoreGraphics
import FaberCore
import FaberRust
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Icon Studio live file reload & race invariants", .serialized)
@MainActor
struct IconStudioLiveReloadTests {
    private func makeSolidPNG(r: UInt8, g: UInt8, b: UInt8, size: Int = 32) throws -> Data {
        var bytes = [UInt8](repeating: 255, count: size * size * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = r
            bytes[i + 1] = g
            bytes[i + 2] = b
            bytes[i + 3] = 255
        }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: &bytes, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        return try LayerNormalizer.pngData(from: ctx.makeImage()!)
    }

    private func seedSession(_ dir: URL, scale: Double = 0.74) throws -> (project: IconProject, assetName: String, layerID: UUID) {
        let assetName = "fg_live.png"
        let png = try makeSolidPNG(r: 220, g: 80, b: 40)
        let layer = ForegroundLayer(name: "Emblem", assetPath: assetName, scale: scale)
        let project = IconProject(name: "LiveIcon", foregroundLayers: [layer])
        try IconSession.save(project: project, assets: [assetName: png], hidden: [],
                             recovery: false, exporting: false, to: dir)
        return (project, assetName, layer.id)
    }

    private func writeScale(_ scale: Double, in dir: URL, project: IconProject) throws {
        var next = project
        next.foregroundLayers[0].scale = scale
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(next)
        try SafeFileIO.writeRegularFileAtomically(data, to: dir.appendingPathComponent("faber.json"))
    }

    private func waitUntil(timeoutMs: Int = 30_000, minPolls: Int = 20, _ condition: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        var polls = 0
        while Date() < deadline || polls < minPolls {
            if condition() { return true }
            polls += 1
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    @Test("Test #1: Self-echo never loops on own autosave")
    func selfEchoDoesNotLoop() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr1-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try seedSession(dir)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 0,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: true
        )
        vm.resumeStandaloneIconMode()
        defer { vm.stopLiveFileWatch() }
        let beforeReloads = vm.externalReloadCount

        vm.updateSelectedLayer { $0.scale = 0.62 }
        let saved = await waitUntil { vm.autosaveWriteCount >= 1 }
        #expect(saved)
        try await Task.sleep(for: .milliseconds(500))
        #expect(vm.externalReloadCount == beforeReloads)
        #expect(vm.autosaveWriteCount == 1)
    }

    @Test("Test #2: Appearance switch cannot clobber external CLI write")
    func appearanceSwitchAllowsExternalWrite() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 300_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: true
        )
        vm.resumeStandaloneIconMode()
        defer { vm.stopLiveFileWatch() }

        vm.selectedAppearance = .dark
        try await Task.sleep(for: .milliseconds(60))
        try writeScale(0.42, in: dir, project: seeded.project)

        let reloaded = await waitUntil { vm.project.foregroundLayers.first?.scale == 0.42 }
        #expect(reloaded)
        try await Task.sleep(for: .milliseconds(450))
        let onDisk = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: dir.appendingPathComponent("faber.json")))
        #expect(onDisk.foregroundLayers.first?.scale == 0.42)
        #expect(vm.project.foregroundLayers.first?.scale == 0.42)
        #expect(!vm.externalConflictPending)
    }

    @Test("Test #3: Genuine local dirty edit pauses safely on external write")
    func dirtyEditPausesSafelyOnConflict() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr3-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 400_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: false
        )
        vm.resumeStandaloneIconMode()

        vm.updateSelectedLayer { $0.scale = 0.60 }
        try writeScale(0.42, in: dir, project: seeded.project)
        vm.reloadFromDiskNow()

        #expect(vm.externalConflictPending)
        #expect(vm.project.foregroundLayers.first?.scale == 0.60)
        try await Task.sleep(for: .milliseconds(550))
        let onDisk = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: dir.appendingPathComponent("faber.json")))
        #expect(onDisk.foregroundLayers.first?.scale == 0.42)
    }

    @Test("Test #4: Mid-write edit keeps localDirty via Rust autosave outcome contract")
    func midWriteEditKeepsDirty() {
        let fail = faber_icon_autosave_outcome_v1(false, true, false)
        #expect(!fail.update_last_disk_digest && !fail.clear_local_dirty && !fail.record_self_digest)

        let conflict = faber_icon_autosave_outcome_v1(true, true, true)
        #expect(conflict.update_last_disk_digest && !conflict.clear_local_dirty && conflict.record_self_digest)

        let newerEdit = faber_icon_autosave_outcome_v1(true, false, false)
        #expect(newerEdit.update_last_disk_digest && !newerEdit.clear_local_dirty && newerEdit.record_self_digest)

        let clean = faber_icon_autosave_outcome_v1(true, true, false)
        #expect(clean.update_last_disk_digest && clean.clear_local_dirty && clean.record_self_digest)
    }

    @Test("Test #3b: Cancelled dirty autosave stays protected across subsequent external writes")
    func dirtyEditRemainsProtectedAfterPauseOrCorrupt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr3b-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 400_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: false
        )
        vm.resumeStandaloneIconMode()
        vm.updateSelectedLayer { $0.scale = 0.60 }

        // First external write pauses conflict and cancels pending autosave.
        try writeScale(0.42, in: dir, project: seeded.project)
        vm.reloadFromDiskNow()
        #expect(vm.externalConflictPending)
        #expect(vm.project.foregroundLayers.first?.scale == 0.60)

        // Second external write after pending autosave was cancelled must STILL protect 0.60!
        try writeScale(0.30, in: dir, project: seeded.project)
        vm.reloadFromDiskNow()
        #expect(vm.externalConflictPending)
        #expect(vm.project.foregroundLayers.first?.scale == 0.60)
    }

    @Test("Test #5: Corrupt/partial write preserves canvas and auto-recovers")
    func corruptWriteHoldsCanvasAndRecovers() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr5-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 50_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: false
        )
        vm.resumeStandaloneIconMode()

        try Data("{broken".utf8).write(to: dir.appendingPathComponent("faber.json"))
        vm.reloadFromDiskNow()
        #expect(vm.project.foregroundLayers.first?.scale == 0.74)
        #expect(vm.errorMessage != nil)
        #expect(vm.hasSessionIssue)

        try writeScale(0.50, in: dir, project: seeded.project)
        vm.reloadFromDiskNow()
        #expect(vm.project.foregroundLayers.first?.scale == 0.50)
        #expect(!vm.hasSessionIssue)
    }

    @Test("Test #6: Asset-only replacement reloads bytes and preserves selection")
    func assetOnlyReplacementReloads() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr6-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 50_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: true
        )
        vm.resumeStandaloneIconMode()
        defer { vm.stopLiveFileWatch() }
        vm.selectedLayerID = seeded.layerID

        let newPNG = try makeSolidPNG(r: 20, g: 180, b: 90)
        try SafeFileIO.writeRegularFileAtomically(
            newPNG,
            to: dir.appendingPathComponent("Assets").appendingPathComponent(seeded.assetName)
        )

        let updated = await waitUntil { vm.assets[seeded.assetName] == newPNG }
        #expect(updated)
        #expect(vm.selectedLayerID == seeded.layerID)
    }

    @Test("Test #7: Atomic rename survives 3 consecutive inode swaps")
    func atomicRenameSurvivesMultipleSwaps() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr7-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 50_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: true
        )
        vm.resumeStandaloneIconMode()
        defer { vm.stopLiveFileWatch() }

        for scale in [0.65, 0.52, 0.39] {
            try writeScale(scale, in: dir, project: seeded.project)
            let ok = await waitUntil(timeoutMs: 30_000) {
                abs((vm.project.foregroundLayers.first?.scale ?? 0) - scale) < 0.0001
            }
            #expect(ok, "Watcher failed to pick up scale \(scale)")
        }
    }

    @Test("Test #8: Cross-mode isolation ignores session/faber.json edits while linked to .icon")
    func crossModeIsolation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr8-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionDir = root.appendingPathComponent("session", isDirectory: true)
        let repoDir = root.appendingPathComponent("repoA", isDirectory: true)
        try FileManager.default.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let seededSession = try seedSession(sessionDir, scale: 0.74)

        // Seed a minimal Apple .icon bundle in repoA.
        let bundleDir = repoDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
        let assetsDir = bundleDir.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        try makeSolidPNG(r: 10, g: 20, b: 200).write(to: assetsDir.appendingPathComponent("glyph.png"))
        let iconJSON = """
        {"fill":{"solid":"display-p3:0.10000,0.20000,0.30000,1.00000"},"groups":[{"layers":[{"image-name":"glyph.png","name":"Glyph","position":{"scale":0.70,"translation-in-points":[0,0]}}]}],"supported-platforms":{"squares":"shared"}}
        """
        try Data(iconJSON.utf8).write(to: bundleDir.appendingPathComponent("icon.json"))

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 50_000_000,
            sessionDirectoryURL: sessionDir,
            enableLiveFileWatch: false
        )
        vm.syncFromWorkbenchProject(name: "RepoA", bundleIdentifier: "com.example.a", projectURL: repoDir, forceReloadIcons: true)
        #expect(!vm.isStandaloneIconMode)
        let linkedName = vm.project.name
        let linkedLayerID = vm.project.foregroundLayers.first?.id

        // Edit standalone session/faber.json — linked .icon mode must completely ignore it.
        try writeScale(0.25, in: sessionDir, project: seededSession.project)
        vm.reloadFromDiskNow(fromDirectory: sessionDir, manifestName: "faber.json", isStandaloneEvent: true)
        #expect(!vm.isStandaloneIconMode)
        #expect(vm.project.name == linkedName)
        #expect(vm.project.foregroundLayers.first?.id == linkedLayerID)
    }

    @Test("Test #9: External backgroundTexture update reloads live without restart")
    func externalBackgroundTextureReloadsLive() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-lr9-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let seeded = try seedSession(dir, scale: 0.74)

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 300_000_000,
            sessionDirectoryURL: dir,
            enableLiveFileWatch: true
        )
        vm.resumeStandaloneIconMode()
        defer { vm.stopLiveFileWatch() }
        #expect(vm.project.backgroundTexture == nil)

        var updated = seeded.project
        updated.background = .gradient(GradientSpec(
            startColor: SRGBColor(red: 0.176, green: 0.549, blue: 1.0),
            endColor: SRGBColor(red: 0.039, green: 0.239, blue: 0.569),
            angleDegrees: 45.0,
            kind: .linear
        ))
        updated.backgroundTexture = BackgroundTextureSpec(kind: .brushedTitanium, intensity: 0.6)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SafeFileIO.writeRegularFileAtomically(encoder.encode(updated), to: dir.appendingPathComponent("faber.json"))

        let reloaded = await waitUntil { vm.project.backgroundTexture?.kind == .brushedTitanium }
        #expect(reloaded)
        #expect(vm.project.backgroundTexture?.intensity == 0.6)
        #expect(vm.backgroundFillMode == .gradient)
        #expect(vm.isTextureEnabled == true)
    }
}
