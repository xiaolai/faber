import FaberConformance
import FaberCore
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
                captureKind: WorkbenchWorkflow.initialCapture(spec.platform),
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
            return WorkbenchWorkflow.precedes(lhsRank, rhsRank, classesDiffer: lhs.deviceClass != rhs.deviceClass,
                desktop: lhs.deviceClass == .desktop, name: lhs.id.localizedStandardCompare(rhs.id) == .orderedAscending)
        }
    }
}

// MARK: - WorkbenchViewModel Manifest & Era Adoption

extension WorkbenchViewModel {
    func noteEraShift(platformKey: String) {
        eraShiftPlatformKeys.insert(platformKey)
        for platform in FaberPlatform.allCases where WorkbenchWorkflow.eraMatches(platform, keys: [platformKey]) {
            eraShiftPlatformKeys.insert(platform.rawValue)
        }
        retagReviewFindings()
    }

    func retagReviewFindings() {
        for index in reviewCells.indices {
            let cell = reviewCells[index]
            reviewCells[index].findingTag = findingTag(passed: cell.passed, platform: cell.platform,
                observed: cell.evidenceStatus != WorkbenchWorkflow.reviewDefaults.status)
        }
        if let cellID = activeDiffState?.cell.id, let cell = reviewCells.first(where: { $0.id == cellID }) {
            activeDiffState?.cell = cell
        }
    }

    func findingTag(passed: Bool, platform: FaberPlatform, observed: Bool = true) -> ReviewFindingTag {
        guard WorkbenchWorkflow.eraFinding(observed: observed, passed: passed, shifted: eraShiftApplies(to: platform)) else { return .none }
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

    /// Confirmed write of one era field. Rejects invalid edits before publication.
    @discardableResult
    func commitEraAdoption(_ adoption: FaberEraTargetEditor.Adoption) -> Bool {
        guard let url = faberYAMLURL, let parsed = try? EraEditor.commit(adoption, at: url) else { return false }
        manifest = parsed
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
        let document = ProjectDocument(url)
        let repoURL = document.root

        // Persist and activate security-scoped bookmark for the project folder so App Sandbox
        // retains read/write access across launches and in-process audits.
        _ = permissionsManager?.grantFolderAccess(for: repoURL)

        do {
            let result = try document.loadResilient()
            manifest = result.manifest
            quarantinedPlatforms = result.quarantinedPlatforms
            projectWarnings = result.warnings
            projectURL = repoURL
            openedManifestURL = document.source
            projectLoadError = nil
            userDefaults.set((document.source ?? repoURL).path, forKey: Self.lastOpenedManifestKey)
            rebuildFromManifest(result.manifest)
            if !result.quarantinedPlatforms.isEmpty {
                let names = result.quarantinedPlatforms.keys.map(\.displayTitle).sorted().joined(separator: ", ")
                let detail = result.quarantinedPlatforms.values.map(\.message).joined(separator: " ")
                liveRuntimeGuidanceBanner = "Opened with \(names) quarantined: \(detail)"
            }
        } catch {
            projectLoadError = error.localizedDescription
            FaberErrorLog.log(
                level: .error,
                source: .app,
                component: "project.open",
                message: "Failed to open project at \(url.path): \(error.localizedDescription)"
            )
        }
    }

    func restoreLastOpenedProjectIfAvailable(explicit: Bool = false) {
        guard WorkbenchWorkflow.restoreProject(explicit: explicit) else { return }
        let allowTemp = allowTempManifests ?? (ProcessInfo.processInfo.environment["FABER_ALLOW_TEMP_MANIFEST"] == "1")
        // Startup guard: discard stale temp-dir or missing workbench-state records without crashing or loading ghosts.
        _ = WorkbenchStateStore.readValidForStartup(from: workbenchStateURL, discardStale: true, allowTemp: allowTemp)

        guard let saved = userDefaults.string(forKey: Self.lastOpenedManifestKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty else {
            return
        }
        if !allowTemp && WorkbenchStateStore.isTempManifestPath(saved) {
            userDefaults.removeObject(forKey: Self.lastOpenedManifestKey)
            return
        }
        // The bookmark covers a directory. A selected manifest can live alongside
        // a different default manifest, so retain its identity on relaunch.
        let savedURL = URL(fileURLWithPath: saved).standardizedFileURL
        let bookmarked = permissionsManager?.resolveBookmarkedURL(for: saved)
        let document = ProjectDocument(bookmarked ?? savedURL)
        let root = bookmarked ?? permissionsManager?.resolveBookmarkedURL(for: document.root.path) ?? document.root
        let source = document.source.map {
            root.appendingPathComponent($0.path.dropFirst(document.root.path.count).description)
        }
        let available = source.map { FileManager.default.fileExists(atPath: $0.path) }
            ?? ProjectDocument(root).available
        if !available {
            userDefaults.removeObject(forKey: Self.lastOpenedManifestKey)
            return
        }
        if WorkbenchWorkflow.restoreProject(explicit: explicit, saved: true, available: available) {
            loadProject(at: source ?? root)
        }
    }

    func rebuildFromManifest(_ manifest: FaberManifest) {
        let rebuilt = WorkbenchManifestStore.buildTargets(from: manifest)
        let primary = WorkbenchWorkflow.primary(rebuilt.map { ($0.deviceClass == .desktop, $0.viewport.first ?? 0) })
        let reset = WorkbenchWorkflow.projectReset(primary: primary != nil,
            posture: primary.flatMap { rebuilt[$0].posture } != nil)
        targets = rebuilt
        if reset.contains(.generation) {
            projectGeneration = UUID()
            foreignProjectSessions = []
            hover = nil
            previousConsoles.removeAll()
            isApplyingScenario = false
            previewQueue.invalidate(context: true)
        }
        if reset.contains(.pins) {
            pendingPinDraft = nil
            selectedPinId = nil
        }
        if reset.contains(.viewport) { selectedLinuxViewport = nil }
        if reset.contains(.review) {
            reviewCells = []
            activeDiffState = nil
        }
        if reset.contains(.scope) { applyScope = .thisPlatform }
        if reset.contains(.focus), let primary {
            selectedDeviceClass = targets[primary].deviceClass
            focusedTargetId = targets[primary].id
        } else {
            focusedTargetId = ""
        }
        let plan = comparisonPlan(for: selectedDeviceClass)
        compareTargetIds = (plan.columns ?? []).map { targets[$0].id }
        selectedScreenId = defaultScreenID
        if reset.contains(.posture), let posture = focusedTarget?.posture {
            selectedPosture = posture
        }
        syncTargetRemoteFlags()
        syncHealthLiveContext()
        populateReviewCellsFromManifestIfEmpty()
    }

    func populateReviewCellsFromManifestIfEmpty() {
        let defaults = WorkbenchWorkflow.reviewDefaults
        switch WorkbenchWorkflow.cells(existing: !reviewCells.isEmpty,
            declared: !declaredMatrixScenarios.isEmpty, count: targets.count) {
        case .keep: return
        case .declared:
            reviewCells = declaredMatrixScenarios.map { id, cell in
                let target = targetState(id: cell.target)
                return ReviewScenarioCell(
                    id: id,
                    targetId: cell.target,
                    platform: target?.platform ?? .web,
                    screenId: cell.route,
                    screenTitle: screenDisplayTitle(for: cell.route),
                    scenarioName: (cell.fixture ?? defaults.fixture).capitalized,
                    appearance: cell.theme == .dark ? .dark : .light,
                    beforeImagePath: nil,
                    afterImagePath: nil,
                    heatmapImagePath: nil,
                    passed: false,
                    ssim: nil,
                    observation: nil,
                    evidenceStatus: defaults.status
                )
            }
        case .samples(let limit):
            reviewCells = targets.prefix(limit).map { target in
                let routeId = orderedRouteIDs.first ?? defaults.route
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
                    passed: false,
                    ssim: nil,
                    observation: nil,
                    evidenceStatus: defaults.status
                )
            }
        }
    }

    var projectYAMLForAtlas: String? { projectYAMLText }

    private func eraShiftApplies(to platform: FaberPlatform) -> Bool {
        WorkbenchWorkflow.eraMatches(platform, keys: eraShiftPlatformKeys)
    }

    private var faberYAMLURL: URL? {
        guard let projectURL else { return nil }
        return ProjectDocument(openedManifestURL ?? projectURL).yamlURL
    }

    private var projectYAMLText: String? {
        guard let faberYAMLURL else { return nil }
        return try? String(contentsOf: faberYAMLURL, encoding: .utf8)
    }
}
