import FaberConformance
import FaberProtocol
import Foundation

// MARK: - Manifest Store, Starter YAML & Era Adoption Helpers

enum WorkbenchManifestStore {
    static func buildTargets(from manifest: FaberManifest) -> [WorkbenchTargetState] {
        let hasFoldableFlow = manifest.hasFoldableFlow
        let built: [WorkbenchTargetState] = manifest.targets.map { id, spec in
            let policy = ProjectTargetPolicy(platform: spec.platform, posture: spec.posture,
                                             profiled: spec.desktop != nil, foldableFlow: hasFoldableFlow)
            return WorkbenchTargetState(
                id: id,
                platform: spec.platform,
                deviceClass: policy.isPhone ? .phone : .desktop,
                posture: spec.posture,
                declaredFoldablePostures: policy.disclosedPostures,
                viewport: spec.viewport ?? policy.defaultViewport,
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
            let lhsRank = ProjectTargetPolicy.rank(lhs.platform)
            let rhsRank = ProjectTargetPolicy.rank(rhs.platform)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.deviceClass != rhs.deviceClass {
                return lhs.deviceClass == .desktop
            }
            return lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending
        }
    }

    static func makeStarterManifest() -> FaberManifest {
        FaberManifest.starter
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
