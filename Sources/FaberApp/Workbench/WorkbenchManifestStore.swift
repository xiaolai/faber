import FaberConformance
import FaberProtocol
import Foundation

// MARK: - Manifest Store, Starter YAML & Era Adoption Helpers

enum WorkbenchManifestStore {
    static let sixPostureDisclosure: [FaberPosture] = [
        .phone, .tablet, .folded, .halfOpen, .unfolded, .desktop,
    ]

    static func defaultViewport(for platform: FaberPlatform, deviceClass: WorkbenchDeviceClass) -> [Int] {
        switch (platform, deviceClass) {
        case (.web, .desktop), (.macos, _), (.windows, _), (.linux, _):
            return [1440, 900]
        case (.web, .phone), (.ios, _), (.android, _), (.harmony, _):
            return [390, 844]
        }
    }

    /// Canonical 7-OS display order: macOS, iOS, Android, HarmonyOS, Windows, Linux, Web.
    static func canonicalPlatformRank(_ platform: FaberPlatform) -> Int {
        switch platform {
        case .macos: 0
        case .ios: 1
        case .android: 2
        case .harmony: 3
        case .windows: 4
        case .linux: 5
        case .web: 6
        }
    }

    static func buildTargets(from manifest: FaberManifest) -> [WorkbenchTargetState] {
        let built: [WorkbenchTargetState] = manifest.targets.compactMap { id, spec in
            let devClass = WorkbenchDeviceClass.classify(platform: spec.platform, posture: spec.posture)
            var foldablePostures: [FaberPosture] = []
            if spec.platform == .android || spec.platform == .harmony {
                let foldableMarkers: Set<FaberPosture> = [.folded, .halfOpen, .unfolded]
                let declaredFoldable = spec.posture.map { foldableMarkers.contains($0) } ?? false
                let flowDeclaresFoldable = manifest.flows.values.flatMap(\.self).contains { step in
                    step.action.posture.map { foldableMarkers.contains($0) } ?? false
                }
                if declaredFoldable || flowDeclaresFoldable {
                    foldablePostures = sixPostureDisclosure
                }
            }
            return WorkbenchTargetState(
                id: id,
                platform: spec.platform,
                deviceClass: devClass,
                posture: spec.posture,
                declaredFoldablePostures: foldablePostures,
                viewport: spec.viewport ?? (spec.desktop != nil
                    ? WorkbenchMetrics.linuxDefaultViewport : defaultViewport(for: spec.platform, deviceClass: devClass)),
                sessionId: nil,
                epoch: 0,
                captureKind: spec.platform == .harmony ? .sampledPreview : .continuousVideo,
                statusWord: .offline,
                isApplying: false,
                isAsleep: false,
                lastGoodFrame: nil,
                fallbackImagePath: nil,
                frameGeneration: 0,
                frameSeq: 0,
                latestObservation: nil,
                contrastReport: nil,
                auditReceipt: nil,
                unverifiedSettings: [],
                lastError: nil,
                desktop: spec.desktop
            )
        }
        return built.sorted { lhs, rhs in
            let lhsRank = canonicalPlatformRank(lhs.platform)
            let rhsRank = canonicalPlatformRank(rhs.platform)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.deviceClass != rhs.deviceClass {
                return lhs.deviceClass == .desktop
            }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    static func makeStarterManifest() -> FaberManifest {
        let starterYAML = """
        version: 1
        project:
          id: starter
          name: Faber Starter
        targets:
          webDesktop:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: desktop
            viewport: [1440, 900]
          macosMain:
            platform: macos
            app: "com.example.starter"
            posture: desktop
            viewport: [1280, 800]
          windowsMain:
            platform: windows
            app: "Starter.exe"
            posture: desktop
            viewport: [1280, 800]
          linuxMain:
            platform: linux
            app: "starter"
            posture: desktop
            viewport: [1280, 800]
          webPhone:
            platform: web
            app: "http://127.0.0.1:4173"
            posture: phone
            viewport: [390, 844]
          iosMain:
            platform: ios
            app: "com.example.starter.ios"
            posture: phone
            viewport: [393, 852]
          androidFold:
            platform: android
            app: "com.example.starter.android"
            posture: unfolded
            viewport: [841, 701]
          harmonyPhone:
            platform: harmony
            app: "com.example.starter.harmony"
            posture: phone
            viewport: [390, 844]
        fixtures:
          typical:
            webDesktop: { ready: "inbox-list" }
            macosMain: { ready: "inbox-list" }
            androidFold: { ready: "inbox-list" }
        routes:
          inbox:
            title: "Inbox Workspace"
            webDesktop: { open: "/inbox", ready: "inbox-list" }
            macosMain: { open: "starter://inbox" }
            windowsMain: { open: "starter://inbox" }
            linuxMain: { open: "starter://inbox" }
            webPhone: { open: "/inbox" }
            iosMain: { open: "starter://inbox" }
            androidFold: { open: "starter://inbox" }
            harmonyPhone: { open: "starter://inbox" }
          settings:
            title: "Preferences"
            webDesktop: { open: "/settings" }
            macosMain: { open: "starter://settings" }
            iosMain: { open: "starter://settings" }
            androidFold: { open: "starter://settings" }
        matrix:
          webDesktopTypicalLight:
            target: webDesktop
            route: inbox
            fixture: typical
            theme: light
            contrast: normal
            locale: en-US
            textScale: 1.0
          webDesktopTypicalDark:
            target: webDesktop
            route: inbox
            fixture: typical
            theme: dark
            contrast: normal
            locale: en-US
            textScale: 1.0
        """
        return try! FaberManifest.parse(yaml: starterYAML)
    }
}

// MARK: - WorkbenchViewModel Manifest & Era Adoption

extension WorkbenchViewModel {
    func noteEraShift(platformKey: String) {
        eraShiftPlatformKeys.insert(platformKey)
        if platformKey == "apple" {
            eraShiftPlatformKeys.insert("macos")
            eraShiftPlatformKeys.insert("ios")
        }
        retagReviewFindings()
    }

    func retagReviewFindings() {
        for index in reviewCells.indices {
            reviewCells[index].findingTag = findingTag(passed: reviewCells[index].passed, platform: reviewCells[index].platform)
        }
        if let cellID = activeDiffState?.cell.id, let cell = reviewCells.first(where: { $0.id == cellID }) {
            activeDiffState?.cell = cell
        }
    }

    func findingTag(passed: Bool, platform: FaberPlatform) -> ReviewFindingTag {
        guard !passed, eraShiftApplies(to: platform) else { return .none }
        return .eraShift
    }

    /// Reads the adoption. Does not write `faber.yaml`.
    func previewEraAdoption(platformKey: String, field: String, proposed: String) -> FaberEraTargetEditor.Adoption? {
        guard let yaml = projectYAMLText,
              let resolved = FaberEraTargetEditor.resolvedKey(yaml: yaml, requested: platformKey),
              let applied = FaberEraTargetEditor.apply(yaml: yaml, platformKey: resolved, field: field, proposed: proposed) else {
            return nil
        }
        return applied.adoption
    }

    /// Confirmed write of one era field. Restores the file if the manifest no longer parses.
    @discardableResult
    func commitEraAdoption(_ adoption: FaberEraTargetEditor.Adoption) -> Bool {
        guard let url = faberYAMLURL,
              let yaml = try? String(contentsOf: url, encoding: .utf8),
              let applied = FaberEraTargetEditor.apply(
                yaml: yaml,
                platformKey: adoption.platformKey,
                field: adoption.field,
                proposed: adoption.proposed
              ),
              applied.adoption.previous == adoption.previous else {
            return false
        }
        do {
            try applied.yaml.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            return false
        }
        guard (try? FaberManifest.parse(yaml: applied.yaml)) != nil else {
            try? yaml.write(to: url, atomically: true, encoding: .utf8)
            return false
        }
        if let parsed = try? FaberManifest.parse(yaml: applied.yaml) {
            manifest = parsed
        }
        noteEraShift(platformKey: adoption.platformKey)
        refreshEraAttention()
        return true
    }

    func refreshEraAttention() {
        let directory = try? GuidelinesRegistry().resolveGuidelinesDirectory()
        higAtlasNeedsAttention = FaberEraDigest.needsAttention(
            guidelinesDirectory: directory,
            projectYAML: projectYAMLText
        )
    }

    func loadProject(at url: URL) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let repoURL: URL
        let loadTarget: URL
        if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            repoURL = url.standardizedFileURL
            loadTarget = repoURL
        } else {
            loadTarget = url.standardizedFileURL
            if url.lastPathComponent == "faber.routes.json" {
                repoURL = url.deletingLastPathComponent().deletingLastPathComponent()
            } else {
                repoURL = url.deletingLastPathComponent()
            }
        }

        // Persist and activate security-scoped bookmark for the project folder so App Sandbox
        // retains read/write access across launches and in-process audits.
        _ = permissionsManager?.grantFolderAccess(for: repoURL)

        do {
            let loaded: FaberManifest
            if loadTarget.pathExtension.lowercased() == "yaml" || loadTarget.pathExtension.lowercased() == "yml" || loadTarget.pathExtension.lowercased() == "json" {
                loaded = try FaberManifest.load(from: loadTarget)
            } else {
                loaded = try FaberManifest.load(fromRepo: repoURL)
            }
            manifest = loaded
            projectURL = repoURL
            openedManifestURL = isDir.boolValue ? nil : loadTarget
            projectLoadError = nil
            userDefaults.set(repoURL.path, forKey: Self.lastOpenedManifestKey)
            rebuildFromManifest(loaded)
        } catch {
            projectLoadError = error.localizedDescription
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "project.open",
                message: "Failed to open project at \(loadTarget.path): \(error.localizedDescription)"
            )
        }
    }

    func restoreLastOpenedProjectIfAvailable() {
        guard let saved = userDefaults.string(forKey: Self.lastOpenedManifestKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty else {
            return
        }
        let url = permissionsManager?.resolveBookmarkedURL(for: saved) ?? URL(fileURLWithPath: saved)
        let yaml = url.appendingPathComponent(FaberManifest.defaultRelativePath)
        let legacy = url.appendingPathComponent(FaberManifest.legacyRelativePath)
        if FileManager.default.fileExists(atPath: yaml.path) || FileManager.default.fileExists(atPath: legacy.path) {
            loadProject(at: url)
        }
    }

    func rebuildFromManifest(_ manifest: FaberManifest) {
        targets = WorkbenchManifestStore.buildTargets(from: manifest)
        pendingPinDraft = nil
        selectedPinId = nil
        selectedLinuxViewport = nil
        reviewCells = []
        activeDiffState = nil
        applyScope = .thisPlatform

        if let primaryDesktop = targets
            .filter({ $0.deviceClass == .desktop })
            .max(by: { ($0.viewport.first ?? 0) < ($1.viewport.first ?? 0) }) {
            selectedDeviceClass = .desktop
            focusedTargetId = primaryDesktop.id
        } else if let firstAny = targets.first {
            selectedDeviceClass = firstAny.deviceClass
            focusedTargetId = firstAny.id
        }
        compareTargetIds = Array(
            orderedCompareCandidates(for: selectedDeviceClass)
                .prefix(WorkbenchMetrics.compareMaxInlineColumns)
                .map(\.id)
        )
        selectedScreenId = defaultScreenID
        if let posture = focusedTarget?.posture {
            selectedPosture = posture
        }
        populateReviewCellsFromManifestIfEmpty()
    }

    func populateReviewCellsFromManifestIfEmpty() {
        guard reviewCells.isEmpty else { return }
        if !declaredMatrixScenarios.isEmpty {
            reviewCells = declaredMatrixScenarios.map { id, cell in
                let target = targetState(id: cell.target)
                return ReviewScenarioCell(
                    id: id,
                    targetId: cell.target,
                    platform: target?.platform ?? .web,
                    screenId: cell.route,
                    screenTitle: screenDisplayTitle(for: cell.route),
                    scenarioName: (cell.fixture ?? "Typical").capitalized,
                    appearance: cell.theme == .dark ? .dark : .light,
                    beforeImagePath: nil,
                    afterImagePath: nil,
                    heatmapImagePath: nil,
                    passed: true,
                    ssim: nil,
                    observation: nil
                )
            }
        } else {
            reviewCells = targets.prefix(4).map { target in
                let routeId = orderedRouteIDs.first ?? "inbox"
                return ReviewScenarioCell(
                    id: "\(target.id)-\(routeId)",
                    targetId: target.id,
                    platform: target.platform,
                    screenId: routeId,
                    screenTitle: screenDisplayTitle(for: routeId),
                    scenarioName: selectedScenarioName,
                    appearance: selectedAppearance,
                    beforeImagePath: nil,
                    afterImagePath: nil,
                    heatmapImagePath: nil,
                    passed: true,
                    ssim: nil,
                    observation: nil
                )
            }
        }
    }

    var projectYAMLForAtlas: String? { projectYAMLText }

    private func eraShiftApplies(to platform: FaberPlatform) -> Bool {
        if eraShiftPlatformKeys.contains(platform.rawValue) { return true }
        if eraShiftPlatformKeys.contains("apple"), platform == .macos || platform == .ios { return true }
        return false
    }

    private var faberYAMLURL: URL? {
        guard let projectURL else { return nil }
        let yaml = projectURL.appendingPathComponent(FaberManifest.defaultRelativePath)
        return FileManager.default.fileExists(atPath: yaml.path) ? yaml : nil
    }

    private var projectYAMLText: String? {
        guard let faberYAMLURL else { return nil }
        return try? String(contentsOf: faberYAMLURL, encoding: .utf8)
    }
}
