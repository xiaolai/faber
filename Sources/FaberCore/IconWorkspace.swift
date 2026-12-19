import CoreGraphics
import Foundation
import Observation
import FaberRust

/// Native asset handles and decoded project state for the portable Studio policies.
@MainActor
@Observable
package final class IconWorkspace {
    private let neutral: SRGBColor
    @ObservationIgnored private let writer = IconAutosave()
    @ObservationIgnored private var autosave: Task<Void, Never>?
    package private(set) var generation: UInt64 = 0
    package var errorMessage: String?
    package var statusMessage: String?
    package init(project: IconProject, assets: [String: Data], neutral: SRGBColor) {
        self.neutral = neutral
        self.project = project
        self.assets = assets
        selectedLayerID = project.foregroundLayers.first?.id
    }

    package var project: IconProject
    package var assets: [String: Data]
    package var hiddenLayerIDs: Set<UUID> = []
    package var selectedLayerID: UUID?
    /// Tracks whether the user explicitly detached into Standalone Icon mode (no Workbench project link).
    package var isStandaloneIconMode: Bool = false
    /// Tracks manual Inspector edits so Workbench project sync does not overwrite user overrides.
    package var hasManualProjectNameOverride: Bool = false
    package var hasManualBundleIDOverride: Bool = false
    /// Linked Workbench project repository root, when synced with an opened project.
    package var linkedProjectURL: URL?
    /// Discovered per-platform app & tray icons in the currently linked project repository.
    package private(set) var discoveredProjectIcons: [DiscoveredProjectIcon] = []
    /// Identifier (`relativePath`) of the currently loaded project app icon, if any.
    package private(set) var activeProjectIconID: String?
    /// Identifier (`relativePath`) of the currently loaded project tray icon, if any.
    package private(set) var activeTrayProjectIconID: String?

    package var lastSampledTextureAssetPath: String?
    package var sampledTextureName: String?
    package var customTrayAssetName: String?
    package func syncFromWorkbenchProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL? = nil,
        forceReloadIcons: Bool = false
    ) {
        let normalizedURL = projectURL?.standardizedFileURL
        let plan = faber_icon_link_v1(normalizedURL != nil, normalizedURL != linkedProjectURL,
            forceReloadIcons, activeProjectIconID != nil, hasManualProjectNameOverride,
            hasManualBundleIDOverride, bundleIdentifier?.isEmpty == false)
        isStandaloneIconMode = false
        if plan.reset {
            hasManualProjectNameOverride = false
            hasManualBundleIDOverride = false
            // A tray from another repository must never leak into the next export.
            project.trayIcon.source = .autoFromForeground
            activeTrayProjectIconID = nil
            customTrayAssetName = nil
        }
        if plan.name { project.name = name }
        if plan.bundle { project.bundleIdentifier = bundleIdentifier }
        if let repoURL = normalizedURL, plan.scan {
            linkedProjectURL = repoURL
            importDiscoveredIcons(from: repoURL)
        }
    }

    package func enterStandaloneIconMode() {
        statusMessage = nil
        linkedProjectURL = nil
        isStandaloneIconMode = true
        hasManualProjectNameOverride = false
        hasManualBundleIDOverride = false
        discoveredProjectIcons = []
        activeProjectIconID = nil
        activeTrayProjectIconID = nil
        loadNeutralStarterCanvas(projectName: "Untitled Icon", bundleIdentifier: nil)
    }

    /// Scans `repoURL` for real project app & tray icons and loads the primary app icon
    /// (or a neutral blank canvas if the project genuinely has zero icon files — never Faber's sample icon).
    @discardableResult
    package func importDiscoveredIcons(from repoURL: URL) -> ProjectIconDiscoveryResult {
        let result = ProjectIconDiscovery.discover(in: repoURL)
        statusMessage = nil
        errorMessage = nil
        discoveredProjectIcons = result.discoveredIcons

        let action = faber_icon_scan_v1(result.primaryAppIcon != nil, result.primaryTrayIcon != nil)
        if action == 1, let primary = result.primaryAppIcon {
            loadDiscoveredProjectIcon(primary, trayIcon: result.primaryTrayIcon)
        } else {
            activeProjectIconID = nil
            activeTrayProjectIconID = nil
            loadNeutralStarterCanvas(
                projectName: project.name,
                bundleIdentifier: project.bundleIdentifier
            )
            if action == 2, let tray = result.primaryTrayIcon {
                applyDiscoveredTrayIcon(tray)
            }
            statusMessage = "No app icons found in \(repoURL.lastPathComponent) — using neutral canvas"
        }
        return result
    }

    /// Loads any discovered project icon (app icon or tray icon) into the Studio canvas.
    package func selectDiscoveredProjectIcon(_ icon: DiscoveredProjectIcon) {
        if icon.isTray {
            applyDiscoveredTrayIcon(icon)
        } else {
            loadDiscoveredProjectIcon(icon, trayIcon: nil)
        }
    }

    private func loadNeutralStarterCanvas(projectName: String, bundleIdentifier: String?) {
        generation &+= 1
        let neutralColor = neutral
        assets = [:]
        hiddenLayerIDs = []
        selectedLayerID = nil
        customTrayAssetName = nil
        sampledTextureName = nil
        lastSampledTextureAssetPath = nil
        project = IconProject(
            name: projectName,
            bundleIdentifier: bundleIdentifier,
            background: .solid(neutralColor),
            foregroundLayers: []
        )
        errorMessage = nil
    }

    private func loadDiscoveredProjectIcon(
        _ icon: DiscoveredProjectIcon,
        trayIcon: DiscoveredProjectIcon?
    ) {
        generation &+= 1
        lastSampledTextureAssetPath = nil
        let preservedName = project.name
        let preservedBundleID = project.bundleIdentifier
        let preservedTray = project.trayIcon
        let preservedTrayAssetName = customTrayAssetName
        let preservedTrayAssetData: (String, Data)? = {
            if case .customAsset(let path) = preservedTray.source, let data = assets[path] {
                return (path, data)
            }
            return nil
        }()

        do {
            switch icon.kind {
            case .appleIconBundle:
                let bundle = try AppleIconBundleCodec.read(from: icon.url)
                var reconstructed = AppleIconBundleCodec.reconstructProject(
                    from: bundle,
                    name: preservedName,
                    canvasSize: project.canvasSize
                )
                reconstructed.bundleIdentifier = preservedBundleID
                reconstructed.trayIcon = preservedTray

                var nextAssets = bundle.assets
                if let (trayPath, trayData) = preservedTrayAssetData, nextAssets[trayPath] == nil {
                    nextAssets[trayPath] = trayData
                }

                assets = nextAssets
                project = reconstructed
                hiddenLayerIDs = []
                selectedLayerID = reconstructed.foregroundLayers.first?.id
                sampledTextureName = nil

            case .appIconSet, .rasterImage, .vectorSVG, .macICNS:
                let rawData = try Data(contentsOf: icon.url)
                let decodedImage: CGImage
                let assetData: Data
                let assetExt: String

                if icon.kind == .macICNS {
                    guard let icnsImage = ProjectIconDiscovery.decodeHighestResolutionICNS(from: rawData) else {
                        throw LayerNormalizerError.imageDecodingFailed
                    }
                    decodedImage = icnsImage
                    assetData = try LayerNormalizer.pngData(from: icnsImage)
                    assetExt = "png"
                } else if icon.kind == .vectorSVG {
                    decodedImage = try LayerNormalizer.cgImage(from: rawData)
                    assetData = rawData
                    assetExt = "svg"
                } else {
                    decodedImage = try LayerNormalizer.cgImage(from: rawData)
                    assetData = try LayerNormalizer.pngData(from: decodedImage)
                    assetExt = "png"
                }

                let isTransparentSubject = Self.hasTransparentPerimeter(decodedImage)
                let safeAssetName = "project_icon_\(UUID().uuidString.prefix(8).lowercased()).\(assetExt)"
                let layer = ForegroundLayer(
                    name: icon.displayName,
                    assetPath: safeAssetName,
                    scale: isTransparentSubject ? ForegroundLayer.studioScale : 1.0,
                    offsetX: 0,
                    offsetY: 0,
                    rotationDegrees: 0,
                    opacity: 1.0,
                    glass: isTransparentSubject,
                    specular: false,
                    contactShadow: isTransparentSubject ? .defaultContact : .none
                )

                var nextAssets: [String: Data] = [safeAssetName: assetData]
                if let (trayPath, trayData) = preservedTrayAssetData {
                    nextAssets[trayPath] = trayData
                }

                assets = nextAssets
                project = IconProject(
                    name: preservedName,
                    bundleIdentifier: preservedBundleID,
                    background: .solid(neutral),
                    foregroundLayers: [layer],
                    trayIcon: preservedTray
                )
                hiddenLayerIDs = []
                selectedLayerID = layer.id
                sampledTextureName = nil
                lastSampledTextureAssetPath = nil
            }

            customTrayAssetName = preservedTrayAssetName
            activeProjectIconID = icon.id

            if let trayIcon {
                applyDiscoveredTrayIcon(trayIcon)
            }

            errorMessage = nil
            statusMessage = "Loaded \(icon.displayName) (\(icon.platform.displayName))"
        } catch {
            activeProjectIconID = nil
            activeTrayProjectIconID = nil
            loadNeutralStarterCanvas(projectName: preservedName, bundleIdentifier: preservedBundleID)
            errorMessage = "Could not load project icon '\(icon.displayName)': \(error.localizedDescription)"
        }
    }

    private func applyDiscoveredTrayIcon(_ trayIcon: DiscoveredProjectIcon) {
        guard let rawData = try? Data(contentsOf: trayIcon.url) else { return }
        let assetName: String
        let payload: Data
        if trayIcon.kind == .vectorSVG, SafeFileIO.isValidSVGData(rawData) {
            assetName = "tray_project_\(UUID().uuidString.prefix(8).lowercased()).svg"
            payload = rawData
        } else if let cg = try? LayerNormalizer.cgImage(from: rawData),
                  let png = try? LayerNormalizer.pngData(from: cg) {
            assetName = "tray_project_\(UUID().uuidString.prefix(8).lowercased()).png"
            payload = png
        } else {
            return
        }
        setTray(assetName, payload: payload, displayName: trayIcon.displayName)
        activeTrayProjectIconID = trayIcon.id
    }

    private static func hasTransparentPerimeter(_ image: CGImage) -> Bool {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0, w <= Int.max / 4 / h else { return false }
        let alphaInfo = image.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return false
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let ok = pixels.withUnsafeMutableBytes { buf -> Bool in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
                  ) else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return false }
        let samplePoints: [(Int, Int)] = [
            (0, 0), (w - 1, 0), (0, h - 1), (w - 1, h - 1),
            (w / 2, 0), (w / 2, h - 1), (0, h / 2), (w - 1, h / 2),
        ]
        let packed = samplePoints.reduce(UInt64(0)) { acc, point in
            (acc << 8) | UInt64(pixels[(point.1 * w + point.0) * 4 + 3])
        }
        return faber_icon_subject_v1(packed)
    }
    package func toggleLayerVisibility(_ id: UUID) {
        guard let index = project.foregroundLayers.firstIndex(where: { $0.id == id }) else { return }
        project.applyLayers(.toggle, index: index, selection: &selectedLayerID, hidden: &hiddenLayerIDs)
    }

    package func isLayerVisible(_ id: UUID) -> Bool {
        !hiddenLayerIDs.contains(id)
    }

    package func moveLayers(from source: IndexSet, to destination: Int) {
        _ = project.moveLayers(from: source, to: destination)
    }

    package func deleteLayer(_ id: UUID) {
        _ = project.deleteLayer(id, selection: &selectedLayerID, hidden: &hiddenLayerIDs)
    }

    package func updateSelectedLayer(_ transform: (inout ForegroundLayer) -> Void) {
        guard let id = selectedLayerID, project.editLayer(id, transform) else { return }
    }

    package func resetSelectedLayerTransform() {
        updateSelectedLayer { $0.resetTransform() }
    }

    // MARK: - Platform Background Style Controls

    package func backgroundStyle(for target: PlatformTarget) -> PlatformBackgroundStyle {
        project.platformBackgroundStyles[target] ?? .osDefault
    }

    package func usesBackgroundPlate(for target: PlatformTarget) -> Bool {
        project.usesBackgroundPlate(for: target)
    }

    package func setBackgroundStyle(_ style: PlatformBackgroundStyle, for target: PlatformTarget) {
        if style == .osDefault {
            project.platformBackgroundStyles.removeValue(forKey: target)
        } else {
            project.platformBackgroundStyles[target] = style
        }
    }

}


extension IconWorkspace {
    package enum Refinement: UInt8 {
        case discard, stop, compile, showFallback, showNative
    }

    package static func refinement(current: Bool, enabled: Bool, overridden: Bool, result: UInt8) -> Refinement {
        Refinement(rawValue: faber_icon_refine_v1(current, enabled, overridden, result)) ?? .discard
    }

    package static func refine(_ snapshotProject: IconProject, assets snapshotAssets: [String: Data],
                               appearance snapshotAppearance: IconAppearance, renderSize: Int, dockSize: Int)
        async -> (dockImage: CGImage, studioImage: CGImage, usedIctool: Bool)? {
        return await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            let fm = FileManager.default
            let tempDir = fm.temporaryDirectory
                .appendingPathComponent("faber-live-\(UUID().uuidString)", isDirectory: true)
            let iconBundleURL = tempDir.appendingPathComponent("AppIcon.icon", isDirectory: true)
            let outputPNG = tempDir.appendingPathComponent("preview.png", isDirectory: false)
            defer { try? fm.removeItem(at: tempDir) }

            do {
                try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
                try AppleIconCompiler.compileIconBundle(
                    project: snapshotProject,
                    assets: snapshotAssets,
                    to: iconBundleURL
                )
                guard !Task.isCancelled else { return nil }
                let result = try AppleIconCompiler.renderWithIctool(
                    iconBundleURL: iconBundleURL,
                    appearance: snapshotAppearance,
                    outputPNG: outputPNG,
                    width: renderSize,
                    height: renderSize,
                    scale: 1
                )
                let pngBytes = try Data(contentsOf: result.outputPNGURL)
                let rawImage = try LayerNormalizer.cgImage(from: pngBytes)
                let fittedDock = try IconCompositor.fitForMacDockTile(
                    rawImage,
                    canvasSize: dockSize
                )
                return (dockImage: fittedDock, studioImage: rawImage, usedIctool: result.usedIctool)
            } catch {
                return nil
            }
        }.value

    }
}

extension IconWorkspace {
    package static func sampleTexture(from url: URL) async throws -> (assetName: String, pngData: Data, displayName: String) {
        return try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let sampled = try BackgroundTextureSampler.sampleFullBleedTexture(
                from: source,
                canvasSize: IconProject.defaultCanvasSize
            )
            let png = try LayerNormalizer.pngData(from: sampled)
            let uniqueName = "bg_sampled_\(UUID().uuidString.prefix(8).lowercased()).png"
            return (uniqueName, png, url.deletingPathExtension().lastPathComponent)
        }.value
    }
}

extension IconWorkspace {
    package static func foreground(from url: URL) async throws -> (layer: ForegroundLayer, pngData: Data, method: SubjectCutoutMethod) {
        return try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let cutout = try SubjectCutoutEngine.extractForeground(
                from: source,
                canvasSize: IconProject.defaultCanvasSize
            )
            let png = try LayerNormalizer.pngData(from: cutout.image)
            let uniqueName = "fg_\(UUID().uuidString.prefix(8).lowercased()).png"
            let displayName = url.deletingPathExtension().lastPathComponent
            let layer = ForegroundLayer(
                name: displayName.isEmpty ? "Imported Layer" : displayName,
                assetPath: uniqueName,
                scale: ForegroundLayer.studioScale,
                offsetX: 0,
                offsetY: 0,
                rotationDegrees: 0,
                opacity: 1.0,
                glass: true,
                specular: false,
                contactShadow: .defaultContact
            )
            return (layer, png, cutout.method)
        }.value
    }
}

extension IconWorkspace {
    package static func tray(from url: URL) async throws -> (assetName: String, pngData: Data, displayName: String) {
        return try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let cutout = try SubjectCutoutEngine.extractForeground(
                from: source,
                canvasSize: 256
            )
            let png = try LayerNormalizer.pngData(from: cutout.image)
            let uniqueName = "tray_\(UUID().uuidString.prefix(8).lowercased()).png"
            return (uniqueName, png, url.deletingPathExtension().lastPathComponent)
        }.value
    }
}


extension IconWorkspace {
    package var selectedLayerIndex: Int? {
        guard let id = selectedLayerID else { return nil }
        return project.foregroundLayers.firstIndex { $0.id == id }
    }

    package var selectedLayer: ForegroundLayer? {
        guard let idx = selectedLayerIndex else { return nil }
        return project.foregroundLayers[idx]
    }

    /// Returns a copy of `project` excluding hidden foreground layers for live rendering and export.
    package var visibleProject: IconProject {
        IconSession.visible(project, hiding: hiddenLayerIDs)
    }

    package func insert(_ layer: ForegroundLayer, payload: Data) {
        guard !payload.isEmpty, IconPolicy.transformIssues(layer) == 0,
              !project.foregroundLayers.contains(where: { $0.id == layer.id }),
              project.applyLayers(.insert, payload: layer, selection: &selectedLayerID, hidden: &hiddenLayerIDs) else { return }
        assets[layer.assetPath] = payload
    }

    package func updateTray(_ transform: (inout TrayIconSpec) -> Void) {
        var proposed = project.trayIcon
        transform(&proposed)
        let path: String?
        if case .customAsset(let name) = proposed.source { path = name } else { path = nil }
        let effect = faber_icon_tray_v1(proposed.scale, proposed.alphaThreshold,
            path != nil, path.flatMap { assets[$0] }?.isEmpty == false)
        guard effect != 0 else { return }
        project.trayIcon = proposed
        if effect == 1 {
            customTrayAssetName = nil
            activeTrayProjectIconID = nil
        }
    }

    package func resetTray() {
        updateTray { $0.source = .autoFromForeground }
    }

    package func setTray(_ name: String, payload: Data, displayName: String) {
        guard faber_icon_tray_v1(project.trayIcon.scale, project.trayIcon.alphaThreshold, true, !payload.isEmpty) == 2 else { return }
        assets[name] = payload
        project.trayIcon.source = .customAsset(assetPath: name)
        customTrayAssetName = displayName
        activeTrayProjectIconID = nil
    }

    package func storeTexture(_ name: String, payload: Data) {
        assets[name] = payload
        lastSampledTextureAssetPath = name
    }

    package struct BackgroundUndo {
        package let generation: UInt64
        package let spec: BackgroundSpec
        package let sampledName: String?
    }

    package func texture(fallback: MaterialPresetID) -> BackgroundSpec {
        let path = lastSampledTextureAssetPath
        let available = path.flatMap { assets[$0] }?.isEmpty == false
        if faber_icon_background_v1(generation, generation, true, true, available) == 2, let path {
            return .fullBleedImage(assetPath: path)
        }
        return .proceduralMaterial(fallback)
    }

    package func setBackground(_ background: BackgroundSpec, sampledName: String?, modeChanged: Bool,
                               expected: UInt64?) -> BackgroundUndo? {
        let changed = IconSession.shouldRegisterUndo(from: project.background, to: background, modeChanged: modeChanged)
        let path: String?
        if case .fullBleedImage(let assetPath) = background { path = assetPath } else { path = nil }
        let action = faber_icon_background_v1(generation, expected ?? generation, changed, path != nil,
            path.flatMap { assets[$0] }?.isEmpty == false)
        guard action != 0, path == nil || action == 2 else { return nil }
        let previous = BackgroundUndo(generation: generation, spec: project.background, sampledName: sampledTextureName)
        project.background = background
        sampledTextureName = sampledName
        if action == 2 { lastSampledTextureAssetPath = path }
        if case .proceduralMaterial = background { lastSampledTextureAssetPath = nil }
        return previous
    }

    package func restoreUpdate(from directory: URL, allowSamePID: Bool) -> Bool {
        let restored = try? recover(from: directory, allowSamePID: allowSamePID)
        switch faber_icon_restore_action_v1(restored != nil, restored == true) {
        case 1: cancelAutosave()
        case 2:
            try? FileManager.default.removeItem(at: directory)
            return true
        default: break
        }
        return false
    }

    package func recover(from directory: URL, allowSamePID: Bool) throws -> Bool {
        guard let snapshot = try IconSession.restore(from: directory, allowSamePIDForTesting: allowSamePID)
            else { return false }
        generation &+= 1
        project = snapshot.project
        assets = snapshot.assets
        hiddenLayerIDs = snapshot.hidden
        selectedLayerID = project.foregroundLayers.first?.id
        activeProjectIconID = nil
        activeTrayProjectIconID = nil
        sampledTextureName = nil
        customTrayAssetName = nil
        lastSampledTextureAssetPath = nil
        if case .fullBleedImage(let path) = project.background {
            lastSampledTextureAssetPath = path
            sampledTextureName = path
        }
        if case .customAsset(let path) = project.trayIcon.source { customTrayAssetName = path }
        return true
    }
}

extension IconWorkspace {
    package func saveRecovery(exporting: Bool, to directory: URL) throws {
        try IconSession.save(project: project, assets: assets, hidden: hiddenLayerIDs, recovery: true,
                             exporting: exporting, to: directory)
    }

    package func cancelAutosave() {
        autosave?.cancel()
        autosave = nil
    }

    package func scheduleAutosave(to directory: URL, delay: UInt64,
                                  onError: @escaping @MainActor (Error) -> Void) {
        cancelAutosave()
        autosave = Task { [project, assets, hiddenLayerIDs, writer] in
            do {
                if delay > 0 { try await Task.sleep(nanoseconds: delay) }
                try Task.checkCancellation()
                try await writer.write(project: project, assets: assets, hidden: hiddenLayerIDs, to: directory)
            } catch {
                if !Task.isCancelled { onError(error) }
            }
        }
    }
}
