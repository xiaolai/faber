import FaberCore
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
    @ObservationIgnored private var autosaveTicket: UInt64 = 0
    @ObservationIgnored private var autosaveIsDirtyDoc = false
    @ObservationIgnored private var documentGeneration: UInt64 = 0
    @ObservationIgnored private var inFlightSelfDigests: Set<String> = []
    @ObservationIgnored private var recentSelfDigests: [String] = []
    @ObservationIgnored private var standaloneOpened = false
    @ObservationIgnored private var checkedForAutosave = false
    package private(set) var sessionIssue: String?
    package private(set) var lastDiskDigest: String?
    package private(set) var externalConflictPending = false
    package private(set) var externalReloadCount = 0
    package private(set) var autosaveWriteCount = 0
    package private(set) var localDirty = false
    package var hasPendingAutosave: Bool { autosave != nil }
    @ObservationIgnored private let generations = WorkspaceGenerations()
    @ObservationIgnored private var refinementTask: Task<Void, Never>?
    package var generation: UInt64 { faber_icon_generation_v1(generations.handle, 0) }

    private func beginDocument() {
        refinementTask?.cancel()
        _ = faber_icon_generation_v1(generations.handle, 1)
    }

    package var errorMessage: String?
    package var statusMessage: String?
    package init(project: IconProject, assets: [String: Data], neutral: SRGBColor) {
        self.neutral = neutral
        self.project = project
        self.assets = assets
        let slot = faber_icon_document_slot_v1(1, !project.foregroundLayers.isEmpty, false)
        selectedLayerID = slot == 2 ? project.foregroundLayers.first?.id : nil
    }

    package var project: IconProject
    package var assets: [String: Data]
    package var hiddenLayerIDs: Set<UUID> = []
    package var selectedLayerID: UUID?
    /// Tracks whether the user explicitly detached into Standalone Icon mode (no Workbench project link).
    package var isStandaloneIconMode: Bool {
        get {
            access(keyPath: \.isStandaloneIconMode)
            return faber_icon_flag_v1(generations.handle, 0, 0)
        }
        set {
            withMutation(keyPath: \.isStandaloneIconMode) {
                _ = faber_icon_flag_v1(generations.handle, 0, newValue ? 2 : 1)
            }
        }
    }
    /// Tracks manual Inspector edits so Workbench project sync does not overwrite user overrides.
    package var hasManualProjectNameOverride: Bool {
        get {
            access(keyPath: \.hasManualProjectNameOverride)
            return faber_icon_flag_v1(generations.handle, 1, 0)
        }
        set {
            withMutation(keyPath: \.hasManualProjectNameOverride) {
                _ = faber_icon_flag_v1(generations.handle, 1, newValue ? 2 : 1)
            }
        }
    }
    package var hasManualBundleIDOverride: Bool {
        get {
            access(keyPath: \.hasManualBundleIDOverride)
            return faber_icon_flag_v1(generations.handle, 2, 0)
        }
        set {
            withMutation(keyPath: \.hasManualBundleIDOverride) {
                _ = faber_icon_flag_v1(generations.handle, 2, newValue ? 2 : 1)
            }
        }
    }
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
    @discardableResult
    package func syncFromWorkbenchProject(
        name: String,
        bundleIdentifier: String?,
        projectURL: URL? = nil,
        forceReloadIcons: Bool = false
    ) -> Bool {
        let before = generation
        let normalizedURL = projectURL?.standardizedFileURL
        let plan = faber_icon_link_v1(normalizedURL != nil, normalizedURL != linkedProjectURL,
            forceReloadIcons, activeProjectIconID != nil, hasManualProjectNameOverride,
            hasManualBundleIDOverride, bundleIdentifier?.isEmpty == false)
        switchMode(reset: plan.reset, standalone: false)
        if plan.reset {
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
        return !faber_icon_fresh_v1(before, generation)
    }

    private func switchMode(reset: Bool, standalone: Bool) {
        withMutation(keyPath: \.isStandaloneIconMode) {
            withMutation(keyPath: \.hasManualProjectNameOverride) {
                withMutation(keyPath: \.hasManualBundleIDOverride) {
                    faber_icon_mode_v1(generations.handle, reset, standalone)
                }
            }
        }
    }

    /// Idempotent window startup. New Standalone Icon is a separate command.
    package func resumeStandalone(from directory: URL) -> Bool {
        let initial = faber_icon_workspace_resume_v1(standaloneOpened, false, false)
        guard initial.action != 0 else { return false }
        if initial.cancel_autosave { cancelAutosave() }
        let snapshot = inspectSession(from: directory)
        let plan = faber_icon_workspace_resume_v1(standaloneOpened, snapshot != nil, sessionIssue != nil)
        switch plan.action {
        case 1:
            resetToBlankStandaloneCanvas()
        case 2:
            guard let snapshot else { return false }
            if plan.detach_project { detachProject() }
            install(project: snapshot.project, assets: snapshot.assets, hidden: [])
            lastDiskDigest = try? IconSession.bundleContentDigest(directory: directory, manifestName: "faber.json")
            externalConflictPending = false
            localDirty = false
            statusMessage = "Restored Icon Studio session"
        default:
            resetToBlankStandaloneCanvas()
            return true // Render a neutral preview while keeping writes blocked.
        }
        if plan.set_standalone_opened { standaloneOpened = true }
        return true
    }

    @discardableResult
    private func inspectSession(from directory: URL) -> (project: IconProject, assets: [String: Data])? {
        checkedForAutosave = true
        do {
            let document = try IconSession.liveDocument(from: directory)
            sessionIssue = nil
            return document
        } catch {
            sessionIssue = "Studio autosave paused. Could not restore faber.json. " + error.localizedDescription
            return nil
        }
    }

    private func detachProject() {
        statusMessage = nil
        linkedProjectURL = nil
        switchMode(reset: true, standalone: true)
        discoveredProjectIcons = []
        activeProjectIconID = nil
        activeTrayProjectIconID = nil
    }

    package func enterStandaloneIconMode(sessionDirectory: URL? = nil) {
        let plan = faber_icon_workspace_enter_standalone_v1(sessionDirectory != nil)
        if plan.cancel_autosave { cancelAutosave() }
        if plan.inspect_session_dir, let sessionDirectory { inspectSession(from: sessionDirectory) }
        if plan.set_standalone_opened { standaloneOpened = true }
        if plan.reset_blank_canvas { resetToBlankStandaloneCanvas() }
    }

    private func resetToBlankStandaloneCanvas() {
        detachProject()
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
        if faber_icon_document_slot_v1(3, false, icon.isTray) == 3 {
            applyDiscoveredTrayIcon(icon)
        } else {
            loadDiscoveredProjectIcon(icon, trayIcon: nil)
        }
    }

    private func loadNeutralStarterCanvas(projectName: String, bundleIdentifier: String?) {
        beginDocument()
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
        beginDocument()
        lastSampledTextureAssetPath = nil
        let preservedName = project.name
        let preservedBundleID = project.bundleIdentifier
        let preservedTray = project.trayIcon
        let preservedTrayAssetName = customTrayAssetName
        func mergeTray(into next: inout [String: Data]) {
            let path = TrayIconRenderer.trayAsset(preservedTray.source, resolve: true).path
            let data = path.flatMap { assets[$0] }
            let occupied = path.flatMap { next[$0] } != nil
            if faber_icon_tray_merge_v1(data != nil, occupied, path != nil), let path, let data {
                next[path] = data
            }
        }

        do {
            let kind = faber_icon_import_kind_v1(icon.kind == .appleIconBundle, icon.kind == .macICNS, icon.kind == .vectorSVG)
            switch kind {
            case 1:
                let bundle = try AppleIconBundleCodec.read(from: icon.url)
                var reconstructed = AppleIconBundleCodec.reconstructProject(
                    from: bundle,
                    name: preservedName,
                    canvasSize: project.canvasSize
                )
                reconstructed.bundleIdentifier = preservedBundleID
                reconstructed.trayIcon = preservedTray

                var nextAssets = bundle.assets
                mergeTray(into: &nextAssets)
                assets = nextAssets
                project = reconstructed

            default:
                let rawData = try Data(contentsOf: icon.url)
                let decodedImage: CGImage
                let assetData: Data

                if kind == 2 {
                    guard let icnsImage = ProjectIconDiscovery.decodeHighestResolutionICNS(from: rawData) else {
                        throw LayerNormalizerError.imageDecodingFailed
                    }
                    decodedImage = icnsImage
                    assetData = try LayerNormalizer.pngData(from: icnsImage)
                } else if kind == 3 {
                    decodedImage = try LayerNormalizer.cgImage(from: rawData)
                    assetData = rawData
                } else {
                    decodedImage = try LayerNormalizer.cgImage(from: rawData)
                    assetData = try LayerNormalizer.pngData(from: decodedImage)
                }

                let plan = faber_icon_import_plan_v1(0, Self.hasTransparentPerimeter(decodedImage), kind == 3)
                let safeAssetName = plan.assetName
                let layer = ForegroundLayer(
                    name: icon.displayName,
                    assetPath: safeAssetName,
                    scale: plan.scale,
                    offsetX: 0,
                    offsetY: 0,
                    rotationDegrees: 0,
                    opacity: 1.0,
                    glass: plan.glass,
                    specular: false,
                    contactShadow: plan.contact ? .defaultContact : .none
                )

                var nextAssets: [String: Data] = [safeAssetName: assetData]
                mergeTray(into: &nextAssets)
                assets = nextAssets
                project = IconProject(
                    name: preservedName,
                    bundleIdentifier: preservedBundleID,
                    background: .solid(neutral),
                    foregroundLayers: [layer],
                    trayIcon: preservedTray
                )
            }

            let slot = faber_icon_document_slot_v1(1, !project.foregroundLayers.isEmpty, false)
            hiddenLayerIDs = []
            selectedLayerID = slot == 2 ? project.foregroundLayers.first?.id : nil
            sampledTextureName = nil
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
            assetName = faber_icon_import_plan_v1(1, false, true).assetName
            payload = rawData
        } else if let cg = try? LayerNormalizer.cgImage(from: rawData),
                  let png = try? LayerNormalizer.pngData(from: cg) {
            assetName = faber_icon_import_plan_v1(1, false, false).assetName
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
        return faber_icon_perimeter_v1(pixels, pixels.count, w, h)
    }

    package func toggleLayerVisibility(_ id: UUID) {
        guard let index = project.foregroundLayers.firstIndex(where: { $0.id == id }) else { return }
        let currentlyHidden = hiddenLayerIDs.contains(id) || project.foregroundLayers[index].visible == false
        if let updated = try? IconStudioEditEngine.apply(
            to: project,
            operation: .init(op: .layerState, id: id, visible: currentlyHidden)
        ) {
            project = updated
        }
        project.applyLayers(.toggle, index: index, selection: &selectedLayerID, hidden: &hiddenLayerIDs)
    }

    package func isLayerVisible(_ id: UUID) -> Bool {
        !hiddenLayerIDs.contains(id)
    }

    @discardableResult
    package func moveLayers(from source: IndexSet, to destination: Int) -> Bool {
        project.applyLayers(.move, index: destination, source: source, selection: &selectedLayerID, hidden: &hiddenLayerIDs)
    }

    @discardableResult
    package func moveLayer(id: UUID, to destination: Int) -> Bool {
        guard let sourceIndex = project.foregroundLayers.firstIndex(where: { $0.id == id }) else {
            return false
        }
        return moveLayers(from: IndexSet(integer: sourceIndex), to: destination)
    }

    @discardableResult
    package func moveLayer(id: UUID, by delta: Int) -> Bool {
        let layers = project.foregroundLayers
        guard let source = layers.firstIndex(where: { $0.id == id }) else { return false }
        let destination = faber_icon_layer_gap_v1(source, layers.count, Int64(delta))
        return destination >= 0 && moveLayers(from: IndexSet(integer: source), to: destination)
    }

    package func restoreLayerOrder(_ ids: [UUID]) -> Bool {
        let layers = project.foregroundLayers
        let indices = ids.map { id in layers.firstIndex { $0.id == id } ?? layers.count }
        guard faber_icon_restore_order_v1(indices, indices.count, layers.count) else { return false }
        project.foregroundLayers = indices.map { layers[$0] }
        return true
    }

    package func loadComparisonBundle(_ url: URL) throws {
        let bundle = try AppleIconBundleCodec.read(from: url)
        let restored = AppleIconBundleCodec.reconstructProject(from: bundle, name: url.deletingPathExtension().lastPathComponent)
        beginDocument()
        project = restored
        assets = bundle.assets
        selectedLayerID = restored.foregroundLayers.first?.id
        hiddenLayerIDs = []
    }

    package func deleteLayer(_ id: UUID) {
        _ = project.deleteLayer(id, selection: &selectedLayerID, hidden: &hiddenLayerIDs)
    }

    package func updateSelectedLayer(_ transform: (inout ForegroundLayer) -> Void) {
        guard let id = selectedLayerID,
              let index = project.foregroundLayers.firstIndex(where: { $0.id == id }) else { return }
        let before = project.foregroundLayers[index]
        var candidate = before
        transform(&candidate)
        guard candidate.id == id, IconPolicy.transformIssues(candidate) == 0, candidate != before else { return }

        let visibleChanged = candidate.visible != before.visible
        let glassChanged = candidate.glass != before.glass
        let specularChanged = candidate.specular != before.specular
        let shadowChanged = candidate.contactShadow != before.contactShadow
        let translucencyChanged = candidate.translucency != before.translucency
        let hasLayerStateChange = visibleChanged || glassChanged || specularChanged || shadowChanged || translucencyChanged

        if hasLayerStateChange {
            var baseOnly = candidate
            baseOnly.visible = before.visible
            baseOnly.glass = before.glass
            baseOnly.specular = before.specular
            baseOnly.contactShadow = before.contactShadow
            baseOnly.translucency = before.translucency
            if baseOnly != before {
                _ = project.editLayer(id) { $0 = baseOnly }
            }
            if let updated = try? IconStudioEditEngine.apply(
                to: project,
                operation: .init(
                    op: .layerState,
                    id: id,
                    visible: visibleChanged ? (candidate.visible != false) : nil,
                    glass: glassChanged ? candidate.glass : nil,
                    specular: specularChanged ? candidate.specular : nil,
                    contactShadow: shadowChanged ? candidate.contactShadow : nil,
                    translucency: translucencyChanged ? candidate.translucency : nil
                )
            ) {
                project = updated
                if visibleChanged {
                    if candidate.visible == false {
                        hiddenLayerIDs.insert(id)
                    } else {
                        hiddenLayerIDs.remove(id)
                    }
                }
            }
        } else {
            _ = project.editLayer(id, transform)
        }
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
        if let updated = try? IconStudioEditEngine.apply(
            to: project,
            operation: .init(op: .platformBackground, platform: target.rawValue, backgroundStyle: style)
        ) {
            project = updated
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
            let plan = faber_icon_import_plan_v1(2, false, false)
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let sampled = try BackgroundTextureSampler.sampleFullBleedTexture(
                from: source,
                canvasSize: plan.size
            )
            let png = try LayerNormalizer.pngData(from: sampled)
            let uniqueName = plan.assetName
            return (uniqueName, png, url.deletingPathExtension().lastPathComponent)
        }.value
    }
}

extension IconWorkspace {
    package static func foreground(from url: URL) async throws -> (layer: ForegroundLayer, pngData: Data, method: SubjectCutoutMethod) {
        return try await Task.detached(priority: .userInitiated) {
            let plan = faber_icon_import_plan_v1(3, false, false)
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let cutout = try SubjectCutoutEngine.extractForeground(
                from: source,
                canvasSize: plan.size
            )
            let png = try LayerNormalizer.pngData(from: cutout.image)
            let uniqueName = plan.assetName
            let displayName = url.deletingPathExtension().lastPathComponent
            let layer = ForegroundLayer(
                name: displayName.isEmpty ? "Imported Layer" : displayName,
                assetPath: uniqueName,
                scale: plan.scale,
                offsetX: 0,
                offsetY: 0,
                rotationDegrees: 0,
                opacity: 1.0,
                glass: plan.glass,
                specular: false,
                contactShadow: plan.contact ? .defaultContact : .none
            )
            return (layer, png, cutout.method)
        }.value
    }
}

extension IconWorkspace {
    package static func tray(from url: URL) async throws -> (assetName: String, pngData: Data, displayName: String) {
        return try await Task.detached(priority: .userInitiated) {
            let plan = faber_icon_import_plan_v1(4, false, false)
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let cutout = try SubjectCutoutEngine.extractForeground(
                from: source,
                canvasSize: plan.size
            )
            let png = try LayerNormalizer.pngData(from: cutout.image)
            let uniqueName = plan.assetName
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
        let duplicate = project.foregroundLayers.contains { $0.id == layer.id }
        guard faber_icon_admit_layer_v1(!payload.isEmpty, IconPolicy.transformIssues(layer) == 0, duplicate),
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
        let trayOp = IconStudioEditEngine.EditOperation(
            op: .trayIcon,
            scale: proposed.scale,
            assetPath: path,
            traySource: path == nil ? "auto" : "custom",
            alphaThreshold: proposed.alphaThreshold,
            renderingMode: proposed.renderingMode,
            opticalFit: proposed.opticalFit,
            opticalWeightCompensation: proposed.opticalWeightCompensation,
            opticalCentering: proposed.opticalCentering,
            templateStyle: proposed.templateStyle
        )
        if let updated = try? IconStudioEditEngine.apply(to: project, operation: trayOp) {
            project = updated
        }
        if effect == 1 {
            customTrayAssetName = nil
            activeTrayProjectIconID = nil
        }
    }

    package func resetTray() {
        if let updated = try? IconStudioEditEngine.apply(
            to: project,
            operation: .init(op: .trayIcon, resetTray: true)
        ) {
            project = updated
            customTrayAssetName = nil
            activeTrayProjectIconID = nil
        }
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

    package func storeTextureOverlay(_ name: String, payload: Data) {
        assets[name] = payload
    }

    package struct BackgroundUndo {
        package let generation: UInt64
        package let spec: BackgroundSpec
        package let texture: BackgroundTextureSpec?
        package let darkTexture: BackgroundTextureSpec?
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
        applyBackgroundState(
            background,
            texture: project.backgroundTexture,
            darkTexture: project.appearanceBackgroundTextures?[.dark],
            sampledName: sampledName,
            modeChanged: modeChanged,
            expected: expected,
            updatingTexture: false
        )
    }

    package func applyBackgroundState(
        _ background: BackgroundSpec,
        texture: BackgroundTextureSpec?,
        darkTexture: BackgroundTextureSpec?,
        sampledName: String?,
        modeChanged: Bool,
        expected: UInt64?,
        updatingTexture: Bool = true
    ) -> BackgroundUndo? {
        let bgChanged = IconSession.shouldRegisterUndo(from: project.background, to: background, modeChanged: modeChanged)
        let currentDarkTex = project.appearanceBackgroundTextures?[.dark]
        let texChanged = updatingTexture && (project.backgroundTexture != texture || currentDarkTex != darkTexture)
        let changed = bgChanged || texChanged
        let path: String?
        if case .fullBleedImage(let assetPath) = background { path = assetPath } else { path = nil }
        let action = faber_icon_background_v1(generation, expected ?? generation, changed, path != nil,
            path.flatMap { assets[$0] }?.isEmpty == false)
        guard action != 0, path == nil || action == 2 else { return nil }
        if updatingTexture {
            if let texture, texture.kind == .customImage {
                guard let assetPath = texture.assetPath,
                      AppleIconBundleCodec.isSafeAssetName(assetPath),
                      assets[assetPath]?.isEmpty == false else {
                    return nil
                }
            }
            if let darkTexture, darkTexture.kind == .customImage {
                guard let assetPath = darkTexture.assetPath,
                      AppleIconBundleCodec.isSafeAssetName(assetPath),
                      assets[assetPath]?.isEmpty == false else {
                    return nil
                }
            }
        }
        let previous = BackgroundUndo(
            generation: generation,
            spec: project.background,
            texture: project.backgroundTexture,
            darkTexture: currentDarkTex,
            sampledName: sampledTextureName
        )
        let bgOperation: IconStudioEditEngine.EditOperation = switch background {
        case .solid(let color):
            .init(op: .background, fillType: "solid", color: .init(color))
        case .gradient(let spec):
            .init(
                op: .background,
                fillType: "gradient",
                startColor: .init(spec.startColor),
                endColor: .init(spec.endColor),
                angleDegrees: spec.angleDegrees,
                gradientKind: spec.kind
            )
        case .proceduralMaterial(let preset):
            .init(op: .background, fillType: "material", preset: preset)
        case .fullBleedImage(let assetPath):
            .init(op: .background, assetPath: assetPath, fillType: "image")
        }
        if let updated = try? IconStudioEditEngine.apply(to: project, operation: bgOperation) {
            project = updated
        } else {
            return nil
        }
        if updatingTexture {
            let lightTexOp: IconStudioEditEngine.EditOperation = if let texture {
                .init(op: .backgroundTexture, enabled: true, kind: texture.kind, intensity: texture.intensity, assetPath: texture.assetPath, seed: texture.seed)
            } else {
                .init(op: .backgroundTexture, enabled: false)
            }
            if let updated = try? IconStudioEditEngine.apply(to: project, operation: lightTexOp) {
                project = updated
            }
            let darkTexOp: IconStudioEditEngine.EditOperation = if let darkTexture {
                .init(op: .backgroundTexture, enabled: true, kind: darkTexture.kind, intensity: darkTexture.intensity, assetPath: darkTexture.assetPath, seed: darkTexture.seed, appearance: .dark)
            } else {
                .init(op: .backgroundTexture, enabled: false, appearance: .dark)
            }
            if let updated = try? IconStudioEditEngine.apply(to: project, operation: darkTexOp) {
                project = updated
            }
        }
        sampledTextureName = sampledName
        if action == 2 { lastSampledTextureAssetPath = path }
        if case .proceduralMaterial = background { lastSampledTextureAssetPath = nil }
        return previous
    }

    package static func textureOverlay(from url: URL) async throws -> (assetName: String, pngData: Data, displayName: String) {
        return try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url)
            let source = try LayerNormalizer.cgImage(from: data)
            let normalized = try LayerNormalizer.normalizeFullBleedBackground(
                cgImage: source,
                canvasSize: IconProject.defaultCanvasSize
            )
            let png = try LayerNormalizer.pngData(from: normalized)
            let uniqueName = "bg_overlay_\(UUID().uuidString.prefix(8).lowercased()).png"
            return (uniqueName, png, url.deletingPathExtension().lastPathComponent)
        }.value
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
        let snapshot = try IconSession.restore(from: directory, allowSamePIDForTesting: allowSamePID)
        let plan = faber_icon_workspace_recover_v1(snapshot != nil)
        guard plan.proceed, let snapshot else { return false }
        install(project: snapshot.project, assets: snapshot.assets, hidden: snapshot.hidden)
        if plan.clear_session_issue { sessionIssue = nil }
        if plan.mark_checked_for_autosave { checkedForAutosave = true }
        if plan.mark_standalone_opened { standaloneOpened = true }
        return true
    }

    private func install(project: IconProject, assets: [String: Data], hidden: Set<UUID>) {
        cancelAutosave()
        beginDocument()
        self.project = project
        self.assets = assets
        hiddenLayerIDs = hidden.union(project.foregroundLayers.filter { $0.visible == false }.map(\.id))
        let slot = faber_icon_document_slot_v1(2, !project.foregroundLayers.isEmpty, false)
        selectedLayerID = slot == 2 ? project.foregroundLayers.first?.id : nil
        activeProjectIconID = nil
        activeTrayProjectIconID = nil
        let texture: String?
        let tray: String?
        if case .fullBleedImage(let path) = project.background { texture = path } else { texture = nil }
        if case .customAsset(let path) = project.trayIcon.source { tray = path } else { tray = nil }
        let restore = faber_icon_restore_asset_v1(texture != nil, tray != nil)
        lastSampledTextureAssetPath = restore & 1 != 0 ? texture : nil
        sampledTextureName = lastSampledTextureAssetPath
        customTrayAssetName = restore & 2 != 0 ? tray : nil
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
        autosaveIsDirtyDoc = false
    }

    package func markDocumentDirty() {
        documentGeneration &+= 1
        localDirty = true
    }

    package func recordDiskBaseline(digest: String?) {
        lastDiskDigest = digest
        externalConflictPending = false
        inFlightSelfDigests.removeAll()
    }

    package func recordWillWriteSelfDigest(_ digest: String) {
        inFlightSelfDigests.insert(digest)
    }

    private func pushRecentSelfDigest(_ digest: String) {
        recentSelfDigests.removeAll { $0 == digest }
        recentSelfDigests.append(digest)
        if recentSelfDigests.count > 8 {
            recentSelfDigests.removeFirst(recentSelfDigests.count - 8)
        }
    }

    package func sessionWritable(enabled: Bool, previewOnly: Bool) -> Bool {
        faber_icon_writable_v1(enabled, previewOnly, sessionIssue != nil || externalConflictPending)
    }

    package func reloadStandaloneFromDisk(at directory: URL) throws {
        guard let snapshot = try IconSession.liveDocument(from: directory) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let priorSelection = selectedLayerID
        beginDocument()
        project = snapshot.project
        assets = snapshot.assets
        hiddenLayerIDs = Set(snapshot.project.foregroundLayers.filter { $0.visible == false }.map(\.id))
        sessionIssue = nil
        externalConflictPending = false
        localDirty = false
        errorMessage = nil
        if let priorSelection, project.foregroundLayers.contains(where: { $0.id == priorSelection }) {
            selectedLayerID = priorSelection
        } else {
            selectedLayerID = project.foregroundLayers.first?.id
        }
        let texture: String?
        let tray: String?
        if case .fullBleedImage(let path) = project.background { texture = path } else { texture = nil }
        if case .customAsset(let path) = project.trayIcon.source { tray = path } else { tray = nil }
        let restore = faber_icon_restore_asset_v1(texture != nil, tray != nil)
        lastSampledTextureAssetPath = restore & 1 != 0 ? texture : nil
        sampledTextureName = lastSampledTextureAssetPath
        customTrayAssetName = restore & 2 != 0 ? tray : nil
    }

    package func reloadLinkedIconFromDisk(icon: DiscoveredProjectIcon) throws {
        let priorSelection = selectedLayerID
        let priorLayerMeta = selectedLayer.map { (name: $0.name, assetPath: $0.assetPath) }
        let preservedName = project.name
        let preservedBundleID = project.bundleIdentifier
        let preservedTray = project.trayIcon
        let preservedTrayAssetName = customTrayAssetName

        func mergeTray(into next: inout [String: Data]) {
            let path = TrayIconRenderer.trayAsset(preservedTray.source, resolve: true).path
            let data = path.flatMap { assets[$0] }
            let occupied = path.flatMap { next[$0] } != nil
            if faber_icon_tray_merge_v1(data != nil, occupied, path != nil), let path, let data {
                next[path] = data
            }
        }

        let kind = faber_icon_import_kind_v1(icon.kind == .appleIconBundle, icon.kind == .macICNS, icon.kind == .vectorSVG)
        let nextProject: IconProject
        var nextAssets: [String: Data]
        switch kind {
        case 1:
            let bundle = try AppleIconBundleCodec.read(from: icon.url)
            var reconstructed = AppleIconBundleCodec.reconstructProject(
                from: bundle,
                name: preservedName,
                canvasSize: project.canvasSize
            )
            reconstructed.bundleIdentifier = preservedBundleID
            reconstructed.trayIcon = preservedTray
            nextAssets = bundle.assets
            mergeTray(into: &nextAssets)
            nextProject = reconstructed
        default:
            let rawData = try Data(contentsOf: icon.url)
            let decodedImage: CGImage
            let assetData: Data
            if kind == 2 {
                guard let icnsImage = ProjectIconDiscovery.decodeHighestResolutionICNS(from: rawData) else {
                    throw LayerNormalizerError.imageDecodingFailed
                }
                decodedImage = icnsImage
                assetData = try LayerNormalizer.pngData(from: icnsImage)
            } else if kind == 3 {
                decodedImage = try LayerNormalizer.cgImage(from: rawData)
                assetData = rawData
            } else {
                decodedImage = try LayerNormalizer.cgImage(from: rawData)
                assetData = try LayerNormalizer.pngData(from: decodedImage)
            }
            let plan = faber_icon_import_plan_v1(0, Self.hasTransparentPerimeter(decodedImage), kind == 3)
            let safeAssetName = plan.assetName
            let layer = ForegroundLayer(
                name: icon.displayName,
                assetPath: safeAssetName,
                scale: plan.scale,
                offsetX: 0,
                offsetY: 0,
                rotationDegrees: 0,
                opacity: 1.0,
                glass: plan.glass,
                specular: false,
                contactShadow: plan.contact ? .defaultContact : .none
            )
            nextAssets = [safeAssetName: assetData]
            mergeTray(into: &nextAssets)
            nextProject = IconProject(
                name: preservedName,
                bundleIdentifier: preservedBundleID,
                background: .solid(neutral),
                foregroundLayers: [layer],
                trayIcon: preservedTray
            )
        }

        beginDocument()
        project = nextProject
        assets = nextAssets
        hiddenLayerIDs = []
        customTrayAssetName = preservedTrayAssetName
        externalConflictPending = false
        localDirty = false
        errorMessage = nil
        if let priorSelection, project.foregroundLayers.contains(where: { $0.id == priorSelection }) {
            selectedLayerID = priorSelection
        } else if let priorLayerMeta,
                  let matched = project.foregroundLayers.first(where: { $0.name == priorLayerMeta.name && $0.assetPath == priorLayerMeta.assetPath }) {
            selectedLayerID = matched.id
        } else {
            selectedLayerID = project.foregroundLayers.first?.id
        }
    }

    @discardableResult
    package func applyExternalReloadEvent(
        directory: URL,
        manifestName: String?,
        activeModeMatches: Bool,
        linkedIcon: DiscoveredProjectIcon? = nil
    ) -> FaberExternalReloadPlan {
        guard activeModeMatches else {
            return faber_icon_external_event_v1(false, false, false, false, hasPendingAutosave, autosaveIsDirtyDoc)
        }

        func holdCorrupt(_ error: Error) -> FaberExternalReloadPlan {
            let plan = faber_icon_external_event_v1(true, false, false, false, hasPendingAutosave, autosaveIsDirtyDoc)
            if plan.cancel_autosave { cancelAutosave() }
            let message = "External icon file is unreadable or invalid — keeping current canvas. \(error.localizedDescription)"
            if isStandaloneIconMode || linkedIcon == nil {
                sessionIssue = message
            }
            errorMessage = message
            return plan
        }

        let observedDigest: String
        do {
            if let manifestName {
                observedDigest = try IconSession.bundleContentDigest(directory: directory, manifestName: manifestName)
            } else if let linkedIcon {
                let raw = try Data(contentsOf: linkedIcon.url)
                observedDigest = SafeFileIO.sha256Hex(raw)
            } else {
                throw CocoaError(.fileReadNoSuchFile)
            }
        } catch {
            return holdCorrupt(error)
        }

        let digestChanged = observedDigest != lastDiskDigest
        let isSelfEcho = inFlightSelfDigests.contains(observedDigest) || recentSelfDigests.contains(observedDigest)
        let plan = faber_icon_external_event_v1(
            true,
            true,
            digestChanged,
            isSelfEcho,
            hasPendingAutosave,
            localDirty || autosaveIsDirtyDoc
        )

        switch plan.action {
        case 0:
            if isSelfEcho {
                lastDiskDigest = observedDigest
            }
            if plan.clear_error {
                if manifestName != "faber.json" || sessionIssue == nil || (try? IconSession.liveDocument(from: directory)) != nil {
                    sessionIssue = nil
                }
                if !externalConflictPending && sessionIssue == nil {
                    errorMessage = nil
                }
            }
            return plan
        case 2:
            if plan.cancel_autosave { cancelAutosave() }
            externalConflictPending = true
            errorMessage = "External change detected on disk — autosave paused to avoid overwriting."
            return plan
        case 1:
            do {
                if let linkedIcon {
                    try reloadLinkedIconFromDisk(icon: linkedIcon)
                } else {
                    try reloadStandaloneFromDisk(at: directory)
                }
            } catch {
                return holdCorrupt(error)
            }
            if plan.cancel_autosave { cancelAutosave() }
            lastDiskDigest = observedDigest
            externalReloadCount += 1
            return plan
        default:
            return plan
        }
    }

    package func scheduleAutosave(to directory: URL, delay: UInt64,
                                  isDirtyDoc: Bool = true,
                                  onError: @escaping @MainActor (Error) -> Void) {
        cancelAutosave()
        // Linked-project launches can schedule a write before standalone startup.
        if !checkedForAutosave { inspectSession(from: directory) }
        guard sessionWritable(enabled: true, previewOnly: false) else { return }
        autosaveTicket &+= 1
        let ticket = autosaveTicket
        let snapshotDocGen = documentGeneration
        autosaveIsDirtyDoc = isDirtyDoc
        autosave = Task { [weak self, project, assets, hiddenLayerIDs, writer] in
            var preparedDigest: String?
            do {
                if delay > 0 { try await Task.sleep(nanoseconds: delay) }
                try Task.checkCancellation()
                let digest = try await writer.write(
                    project: project,
                    assets: assets,
                    hidden: hiddenLayerIDs,
                    to: directory
                ) { [weak self] expectedDigest in
                    preparedDigest = expectedDigest
                    self?.recordWillWriteSelfDigest(expectedDigest)
                }
                guard let self else { return }
                let outcome = faber_icon_autosave_outcome_v1(
                    true,
                    self.documentGeneration == snapshotDocGen,
                    self.externalConflictPending
                )
                if outcome.update_last_disk_digest { self.lastDiskDigest = digest }
                if outcome.record_self_digest { self.pushRecentSelfDigest(digest) }
                if outcome.clear_local_dirty {
                    self.localDirty = false
                    self.autosaveIsDirtyDoc = false
                }
                self.inFlightSelfDigests.remove(digest)
                self.autosaveWriteCount += 1
                if self.autosaveTicket == ticket {
                    self.autosave = nil
                }
            } catch {
                guard let self else { return }
                if let preparedDigest {
                    self.inFlightSelfDigests.remove(preparedDigest)
                }
                if self.autosaveTicket == ticket {
                    self.autosave = nil
                    self.autosaveIsDirtyDoc = false
                }
                if !Task.isCancelled {
                    _ = faber_icon_autosave_outcome_v1(
                        false,
                        self.documentGeneration == snapshotDocGen,
                        self.externalConflictPending
                    )
                    onError(error)
                }
            }
        }
    }
}

private extension FaberIconImportPlan {
    var assetName: String {
        let id = UUID().uuidString.prefix(8).lowercased()
        return "\(String(cString: prefix))\(id).\(String(cString: ext))"
    }
}

/// The editor handle owns the document and render generations and metadata overrides.
private final class WorkspaceGenerations {
    let handle = faber_icon_generations_v1()
    deinit { faber_icon_generations_free_v1(handle) }
}

extension IconWorkspace {
    package enum ArtworkInput: UInt8 { case texture = 1, foreground, tray, textureOverlay }
    package enum ArtworkChange {
        case texture(path: String, name: String)
        case textureOverlay(path: String, name: String)
        case foreground(name: String, method: SubjectCutoutMethod)
        case tray(name: String)
        case failure(Error)
    }

    /// Retain the picker grant until the decoder finishes, even if the document changes.
    package func importArtwork(_ input: ArtworkInput, from url: URL,
                               completion: @escaping @MainActor (ArtworkChange) -> Void) {
        let accessed = url.startAccessingSecurityScopedResource()
        let ticket = generation
        let rustKind: UInt8 = input == .textureOverlay ? ArtworkInput.texture.rawValue : input.rawValue
        Task {
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            @MainActor func effect(_ ok: Bool) -> UInt8 {
                faber_icon_job_v1(generations.handle, ticket, rustKind, ok)
            }
            do {
                switch input {
                case .texture:
                    let result = try await Self.sampleTexture(from: url)
                    guard effect(true) == 1 else { return }
                    storeTexture(result.assetName, payload: result.pngData)
                    completion(.texture(path: result.assetName, name: result.displayName))
                case .textureOverlay:
                    let result = try await Self.textureOverlay(from: url)
                    guard effect(true) == 1 else { return }
                    storeTextureOverlay(result.assetName, payload: result.pngData)
                    completion(.textureOverlay(path: result.assetName, name: result.displayName))
                case .foreground:
                    let result = try await Self.foreground(from: url)
                    guard effect(true) == 2 else { return }
                    insert(result.layer, payload: result.pngData)
                    completion(.foreground(name: result.layer.name, method: result.method))
                case .tray:
                    let result = try await Self.tray(from: url)
                    guard effect(true) == 3 else { return }
                    setTray(result.assetName, payload: result.pngData, displayName: result.displayName)
                    completion(.tray(name: result.displayName))
                }
            } catch {
                if effect(false) == 4 { completion(.failure(error)) }
            }
        }
    }

    package struct RefinedImages {
        package let dock: CGImage
        package let studio: CGImage?
        package let native: Bool
    }

    /// Snapshot on the main actor. The native executor only runs jobs admitted by Rust.
    package func preview(appearance: IconAppearance, previewSize: Int, dockSize: Int, faviconSize: Int,
                         traySize: Int, trayPlacementSize: Int, renderSize: Int, debounce: UInt64,
                         autosave: Bool, fixture: Bool, enabled: Bool,
                         currentAppearance: @escaping @MainActor () -> IconAppearance?,
                         completion: @escaping @MainActor (RefinedImages?) -> Void) throws
        -> (images: IconPreview, save: Bool, refining: Bool) {
        refinementTask?.cancel()
        let ticket = faber_icon_generation_v1(generations.handle, 2)
        let document = visibleProject
        let snapshot = assets
        let images = try IconPreview(project: document, assets: snapshot, appearance: appearance,
            previewSize: previewSize, dockSize: dockSize, faviconSize: faviconSize,
            traySize: traySize, trayPlacementSize: trayPlacementSize)
        let plan = IconFixturePolicy.renderPlan(ok: true, save: autosave, fixture: fixture, enabled: enabled,
            overridden: document.appearanceBackgrounds[appearance] != nil)
        if plan.refine {
            refinementTask = Task { [weak self] in
                do {
                    if debounce > 0 { try await Task.sleep(nanoseconds: debounce) }
                    try Task.checkCancellation()
                } catch { return }
                let result = await Self.refine(document, assets: snapshot, appearance: appearance,
                    renderSize: renderSize, dockSize: dockSize)
                guard let self else { return }
                let effect = faber_icon_completion_v1(self.generations.handle, ticket, Task.isCancelled,
                    currentAppearance() == appearance, result.map { $0.usedIctool ? 2 : 1 } ?? 3)
                guard effect != Refinement.discard.rawValue else { return }
                completion(result.map {
                    RefinedImages(dock: $0.dockImage, studio: effect == Refinement.showNative.rawValue ? $0.studioImage : nil,
                                  native: $0.usedIctool)
                })
            }
        }
        return (images, plan.save, plan.refine)
    }
}

extension IconWorkspace {
    package func export(_ targets: Set<PlatformTarget>, to directory: URL,
                        appearance: IconAppearance) async throws -> IconExportResult {
        let document = visibleProject
        let snapshot = assets
        let ordered = IconFixturePolicy.orderedTargets(targets)
        return try await Task.detached(priority: .userInitiated) {
            try IconExportWorkflow.export(project: document, assets: snapshot, targets: ordered, to: directory,
                                          requireCar: false, appearance: appearance)
        }.value
    }

    package func insertStarter(_ payload: Data) {
        let suffix = UUID().uuidString.prefix(6).lowercased()
        let starter = IconFixturePolicy.starter(template: nil, templateName: "", emblem: payload,
                                                emblemName: "fg_starter_\(suffix).png")
        if let layer = starter.layers.first { insert(layer, payload: payload) }
    }
}

extension IconWorkspace {
    package func editMetadata(_ text: String, bundle: Bool) {
        switch faber_icon_manual_v1(bundle, text.isEmpty) {
        case 1:
            project.name = text
            hasManualProjectNameOverride = true
        case 2:
            project.bundleIdentifier = text
            hasManualBundleIDOverride = true
        case 3:
            project.bundleIdentifier = nil
            hasManualBundleIDOverride = true
        default: break
        }
    }
}

extension GradientSpec {
    package var studioDirection: UInt8 {
        faber_icon_direction_v1(kind == .radial, angleDegrees)
    }
}
