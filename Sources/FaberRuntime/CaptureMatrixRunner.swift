import CryptoKit
import FaberConformance
import FaberRust
import Foundation
import Synchronization

public struct StateMatrixCellReceipt: Codable, Equatable, Hashable, Sendable {
    public let cellId: String
    public let routeId: String
    public let platform: LivePlatform
    public let theme: LiveTheme
    public let fixture: String?
    public let bundleId: String?
    public let screenshotPath: String
    public let relativePath: String
    public let bytes: Int
    public let sha256: String
    public let ok: Bool
    public let note: String?

    public init(
        cellId: String,
        routeId: String,
        platform: LivePlatform,
        theme: LiveTheme,
        fixture: String?,
        bundleId: String?,
        screenshotPath: String,
        relativePath: String,
        bytes: Int,
        sha256: String,
        ok: Bool,
        note: String?
    ) {
        self.cellId = cellId
        self.routeId = routeId
        self.platform = platform
        self.theme = theme
        self.fixture = fixture
        self.bundleId = bundleId
        self.screenshotPath = screenshotPath
        self.relativePath = relativePath
        self.bytes = bytes
        self.sha256 = sha256
        self.ok = ok
        self.note = note
    }
}

public struct StateMatrixManifest: Codable, Equatable, Hashable, Sendable {
    public let schemaVersion: String
    public let generatedAt: String
    public let app: String
    public let bundleId: String?
    public let routeSelector: String
    public let settleMs: Int
    public let platforms: [LivePlatform]
    public let themes: [LiveTheme]
    public let ok: Bool
    public let cellCount: Int
    public let cells: [StateMatrixCellReceipt]
    public let errors: [String]

    public init(
        schemaVersion: String = "1.0",
        generatedAt: String = ISO8601DateFormatter().string(from: Date()),
        app: String,
        bundleId: String?,
        routeSelector: String,
        settleMs: Int,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        ok: Bool,
        cells: [StateMatrixCellReceipt],
        errors: [String]
    ) {
        self.schemaVersion = schemaVersion
        self.generatedAt = generatedAt
        self.app = app
        self.bundleId = bundleId
        self.routeSelector = routeSelector
        self.settleMs = settleMs
        self.platforms = platforms
        self.themes = themes
        self.ok = ok
        self.cellCount = cells.count
        self.cells = cells
        self.errors = errors
    }
}

public struct LiveCaptureMatrixReport: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let app: String
    public let outputDirectory: String
    public let routeSelector: String
    public let platforms: [LivePlatform]
    public let themes: [LiveTheme]
    public let captures: [LiveCaptureReceipt]
    public let errors: [String]
    public let manifestPath: String?

    public init(
        ok: Bool,
        app: String,
        outputDirectory: String,
        routeSelector: String,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        captures: [LiveCaptureReceipt],
        errors: [String],
        manifestPath: String? = nil
    ) {
        self.ok = ok
        self.app = app
        self.outputDirectory = outputDirectory
        self.routeSelector = routeSelector
        self.platforms = platforms
        self.themes = themes
        self.captures = captures
        self.errors = errors
        self.manifestPath = manifestPath
    }
}

/// Executes multi-platform route × theme capture matrices and direct single-frame snapshots.
public struct CaptureMatrixRunner: Sendable {
    public let registry: LiveRunnerRegistry
    public let sessionStore: LiveSessionStore
    public let liveWallStateStore: LiveWallStateStore
    public let grader: GraderBridge

    public init(
        registry: LiveRunnerRegistry,
        sessionStore: LiveSessionStore,
        liveWallStateStore: LiveWallStateStore,
        grader: GraderBridge
    ) {
        self.registry = registry
        self.sessionStore = sessionStore
        self.liveWallStateStore = liveWallStateStore
        self.grader = grader
    }

    public func captureMatrix(
        manifest: RouteManifest,
        routeSelector: String,
        platforms: [LivePlatform],
        themes: [LiveTheme],
        fixture: String? = nil,
        outputDirectory: URL,
        host: String? = nil,
        device: String? = nil,
        bundleId: String? = nil,
        settleMs: Int? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        verifyVisual: Bool = false,
        sessionIds: [LivePlatform: String] = [:],
        source: String = "cli",
        navigate: @escaping @Sendable (RouteManifest, String, LivePlatform, LiveTheme?, String?, String?, String?, Int?, String?, String?, String?, Bool, String?, String) throws -> LiveActionReceipt
    ) throws -> LiveCaptureMatrixReport {
        // Refuse direct session/wall writes BEFORE running any target navigations while faberd holds writer.lock.
        if source != "studio" {
            try sessionStore.ensureDirectWriteAllowed()
        }
        let cleanBundleId = try LiveSessionStore.normalizedBundleId(bundleId)
        let resolvedSettleMs = try LiveSessionStore.validatedSettleMs(settleMs)

        let targetRoutes: [RouteDefinition]
        let all = routeSelector.lowercased() == "all"
        let matched = all ? nil : manifest.route(id: routeSelector)
        switch faber_observe_capture_target_v1(all, matched != nil) {
        case 1: targetRoutes = manifest.routes
        case 2:
            guard let matched else { throw LiveRuntimeError.routeNotFound(routeSelector) }
            targetRoutes = [matched]
        default: throw LiveRuntimeError.routeNotFound(routeSelector)
        }

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        let resolvedThemes = themes.isEmpty ? [LiveTheme.light] : themes

        struct PlatformOutcome: Sendable {
            var planned: UInt64 = 0
            var captures: [LiveCaptureReceipt] = []
            var matrixCells: [StateMatrixCellReceipt] = []
            var errors: [String] = []
            var platformFailureDetails: [(platform: LivePlatform, message: String)] = []
        }

        let executePlatform: @Sendable (LivePlatform) throws -> PlatformOutcome = { platform in
            var outcome = PlatformOutcome()
            let allowed: [UInt8] = targetRoutes.map { $0.platforms.contains(platform) ? 1 : 0 }
            let capacity = allowed.count.multipliedReportingOverflow(by: resolvedThemes.count)
            guard !capacity.overflow else { throw LiveRuntimeError.invalidInput("Capture matrix is too large.") }
            var plan = [FaberCaptureCell](repeating: .init(), count: capacity.partialValue)
            let count = faber_observe_plan_v1(allowed, allowed.count, resolvedThemes.count, &plan, capacity.partialValue)
            guard faber_observe_capture_count_v1(!platforms.isEmpty, count > 0, !resolvedThemes.isEmpty) else {
                let detail = "No selected route is declared for \(platform.rawValue)."
                outcome.errors.append(detail)
                outcome.platformFailureDetails.append((platform, detail))
                return outcome
            }
            outcome.planned += UInt64(count)
            let adapter: any LiveSurfaceAdapter
            do {
                adapter = try registry.adapter(for: platform)
            } catch {
                let errText = error.localizedDescription
                outcome.errors.append("[\(platform.rawValue)] \(errText)")
                outcome.platformFailureDetails.append((platform, errText))
                return outcome
            }

            // Cells within a single platform run serially to avoid colliding on one guest/device.
            for cell in plan.prefix(count) {
                let route = targetRoutes[cell.route]
                let theme = resolvedThemes[cell.theme]
                let safeRoute = RuntimeInputSanitizer.sanitizeFilenameComponent(route.id)
                let fixtureSuffix = fixture.map { "-\(RuntimeInputSanitizer.sanitizeFilenameComponent($0.lowercased()))" } ?? ""
                let candidateName = "\(safeRoute)-\(platform.rawValue)-\(theme.rawValue)\(fixtureSuffix).png"
                let fileName = RuntimeInputSanitizer.boundedFilename(
                    candidate: candidateName,
                    canonicalRawComponents: [route.id, platform.rawValue, theme.rawValue, fixture?.lowercased() ?? ""],
                    fileExtension: "png"
                )
                let outFile = outputDirectory.appendingPathComponent(fileName, isDirectory: false)

                do {
                    let navigation = try navigate(
                        manifest, route.id, platform, theme, fixture, host, device,
                        port, proxyJump, nil, repoPath, allowHostWindow, sessionIds[platform], source
                    )
                    guard navigation.ok else { throw LiveRuntimeError.ioFailed(navigation.detail) }
                    if resolvedSettleMs > 0 {
                        Thread.sleep(forTimeInterval: Double(resolvedSettleMs) / 1000.0)
                    }
                    let (baseSession, _) = try sessionStore.effectiveSession(
                        for: platform,
                        sessionId: navigation.sessionId ?? sessionIds[platform],
                        host: host,
                        device: device,
                        port: port,
                        proxyJump: proxyJump,
                        allowHostWindow: allowHostWindow
                    )
                    let session = LiveSessionStore.sessionWithBundleId(baseSession, bundleId: cleanBundleId)
                    let receipt: LiveCaptureReceipt
                    if let macAdapter = adapter as? MacOSLiveAdapter {
                        receipt = try macAdapter.capture(
                            outputPath: outFile.path, allowHostWindow: allowHostWindow, session: session
                        )
                    } else {
                        receipt = try adapter.capture(outputPath: outFile.path, session: session)
                    }
                    guard LiveWorkflow.accepted(receipt, on: platform, at: outFile) else {
                        throw LiveRuntimeError.ioFailed("Missing, invalid or mismatched matrix frame.")
                    }
                    let cellId = "\(route.id)-\(platform.rawValue)-\(theme.rawValue)\(fixture.map { "-\($0.lowercased())" } ?? "")"
                    var visualGrade: GraderReceipt?
                    if verifyVisual {
                        let grade = try grader.gradeCapture(
                            imageURL: URL(fileURLWithPath: receipt.outputPath),
                            platform: platform.rawValue,
                            cellId: cellId
                        )
                        visualGrade = grade
                        if grade.failed {
                            let detail = grade.findings.first?.message ?? "Visual grader verdict: \(grade.verdict)"
                            outcome.errors.append("[\(platform.rawValue)/\(route.id)/\(theme.rawValue)] \(detail)")
                            outcome.platformFailureDetails.append((platform, detail))
                        }
                    }
                    let normalizedReceipt = LiveCaptureReceipt(
                        ok: faber_observe_capture_status_v1(receipt.ok, verifyVisual, visualGrade?.failed == true),
                        platform: platform,
                        routeId: route.id,
                        theme: theme,
                        fixture: fixture,
                        outputPath: receipt.outputPath,
                        bytes: receipt.bytes,
                        commands: receipt.commands,
                        note: receipt.note,
                        visualGrade: visualGrade
                    )
                    outcome.captures.append(normalizedReceipt)

                    let fileSHA = Self.sha256Hex(ofFileAtPath: normalizedReceipt.outputPath)
                    let effectiveBundleId = cleanBundleId ?? session.metadata["bundleId"]
                    outcome.matrixCells.append(StateMatrixCellReceipt(
                        cellId: cellId,
                        routeId: route.id,
                        platform: platform,
                        theme: theme,
                        fixture: fixture,
                        bundleId: effectiveBundleId,
                        screenshotPath: normalizedReceipt.outputPath,
                        relativePath: fileName,
                        bytes: normalizedReceipt.bytes,
                        sha256: fileSHA,
                        ok: normalizedReceipt.ok,
                        note: normalizedReceipt.note
                    ))
                } catch {
                    let msg = "[\(platform.rawValue)/\(route.id)/\(theme.rawValue)] \(error.localizedDescription)"
                    outcome.errors.append(msg)
                    outcome.platformFailureDetails.append((platform, error.localizedDescription))
                }
            }
            return outcome
        }

        // Parallelize across independent platforms while preserving deterministic output order.
        let slotResults = Mutex<[Result<PlatformOutcome, Error>?]>(Array(repeating: nil, count: platforms.count))
        if platforms.count <= 1 {
            for idx in platforms.indices {
                let res = Result { try executePlatform(platforms[idx]) }
                slotResults.withLock { $0[idx] = res }
            }
        } else {
            DispatchQueue.concurrentPerform(iterations: platforms.count) { idx in
                let res = Result { try executePlatform(platforms[idx]) }
                slotResults.withLock { $0[idx] = res }
            }
        }

        var captures: [LiveCaptureReceipt] = []
        var matrixCells: [StateMatrixCellReceipt] = []
        var errors: [String] = []
        var platformFailureDetails: [(platform: LivePlatform, message: String)] = []
        var planned: UInt64 = 0
        let orderedResults = slotResults.withLock { $0 }
        for res in orderedResults {
            guard let res else { continue }
            let outcome = try res.get()
            planned += outcome.planned
            captures.append(contentsOf: outcome.captures)
            matrixCells.append(contentsOf: outcome.matrixCells)
            errors.append(contentsOf: outcome.errors)
            platformFailureDetails.append(contentsOf: outcome.platformFailureDetails)
        }

        let matrixOK = faber_live_finish_v1(planned, UInt64(matrixCells.count), UInt64(errors.count),
                                             matrixCells.allSatisfy { $0.ok && !$0.sha256.isEmpty })
        if !matrixOK && errors.isEmpty { errors.append("Matrix evidence is incomplete.") }
        let matrixManifest = StateMatrixManifest(
            app: manifest.app,
            bundleId: cleanBundleId,
            routeSelector: routeSelector,
            settleMs: resolvedSettleMs,
            platforms: platforms,
            themes: resolvedThemes,
            ok: matrixOK,
            cells: matrixCells,
            errors: errors
        )
        let manifestURL = outputDirectory.appendingPathComponent("state-matrix.json", isDirectory: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(matrixManifest).write(to: manifestURL, options: .atomic)

        if faber_observe_capture_save_v1(source == "studio", false, false) != 0 {
            _ = try liveWallStateStore.update { state in
                state.bindManifest(at: repoPath)
                if let lastTheme = resolvedThemes.last { state.appearance = lastTheme }
                if let fixture = LiveSessionStore.normalizedOptional(fixture) { state.fixture = fixture }
                if let cleanBundleId { state.targetBundleId = cleanBundleId }
                for cap in captures where cap.ok && cap.bytes > 0 {
                    if let rid = cap.routeId { state.selectedRouteId = rid }
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: cap.platform, path: cap.outputPath, routeId: cap.routeId,
                            theme: cap.theme, fixture: cap.fixture, bytes: cap.bytes,
                            source: source, error: nil
                        ),
                        actionMessage: "Captured \(captures.count) live matrix frame(s)"
                    )
                }
                for failure in platformFailureDetails where failure.message != LiveSessionStore.writerLockRefusalMessage {
                    state.recordError(platform: failure.platform, source: source, action: "capture", message: failure.message)
                }
            }
        }

        return LiveCaptureMatrixReport(
            ok: matrixOK, app: manifest.app, outputDirectory: outputDirectory.path,
            routeSelector: routeSelector, platforms: platforms, themes: resolvedThemes,
            captures: captures, errors: errors, manifestPath: manifestURL.path
        )
    }

    public func snapshot(
        platform: LivePlatform,
        outputPath: String,
        theme: LiveTheme? = nil,
        waylandDisplay: String? = nil,
        host: String? = nil,
        device: String? = nil,
        bundleId: String? = nil,
        port: Int? = nil,
        proxyJump: String? = nil,
        url: String? = nil,
        repoPath: String? = nil,
        allowHostWindow: Bool = false,
        verifyVisual: Bool = false,
        sessionId: String? = nil,
        source: String = "cli"
    ) throws -> LiveCaptureReceipt {
        let cleanBundleId = try LiveSessionStore.normalizedBundleId(bundleId)
        let cleanURL: String? = try {
            guard let raw = LiveSessionStore.normalizedOptional(url) else { return nil }
            let normalized = (platform == .web && !raw.contains("://"))
                ? (RouteManifest.normalizedWebBaseURL(raw) ?? raw)
                : raw
            return try RuntimeInputSanitizer.validateDeepLink(normalized)
        }()
        let adapter = try registry.adapter(for: platform)
        let (baseSession, isNewlySynthesized) = try sessionStore.effectiveSession(
            for: platform, sessionId: sessionId, host: host, device: device,
            port: port, proxyJump: proxyJump, allowHostWindow: allowHostWindow
        )
        let plannedSave = faber_observe_capture_save_v1(source == "studio", isNewlySynthesized, cleanURL != nil)
        let plannedSessionAction = plannedSave != 0
            ? faber_observe_capture_session_v1(plannedSave == 2, isNewlySynthesized, cleanURL != nil)
            : 0
        if plannedSessionAction != 0 {
            // Refuse direct session updates BEFORE capturing a frame while faberd holds writer.lock.
            try sessionStore.ensureDirectWriteAllowed()
        }
        var meta = baseSession.metadata
        if let theme { meta["theme"] = theme.rawValue }
        if let cleanBundleId { meta["bundleId"] = cleanBundleId }
        let wallState = try liveWallStateStore.readIfPresent()
        if let cleanURL {
            meta["currentURL"] = cleanURL
            let lowerURL = cleanURL.lowercased()
            if faber_observe_capture_origin_v1(platform == .web, lowerURL.hasPrefix("http://"), lowerURL.hasPrefix("https://")) {
                if let origin = Self.webOrigin(from: cleanURL) {
                    meta["baseURL"] = meta["baseURL"] ?? origin
                }
            }
        } else if platform == .web,
                  LiveSessionStore.normalizedOptional(meta["currentURL"]) == nil,
                  LiveSessionStore.normalizedOptional(meta["baseURL"]) == nil,
                  let wallBase = LiveSessionStore.normalizedOptional(wallState?.webBaseURL) {
            meta["baseURL"] = wallBase
        }
        if platform == .linux {
            meta["headlessWayland"] = "1"
            if let waylandDisplay, !waylandDisplay.isEmpty {
                meta["waylandDisplay"] = waylandDisplay
            }
        }
        let captureSession = LiveSession(
            sessionId: baseSession.sessionId, platform: baseSession.platform, device: baseSession.device,
            posture: baseSession.posture, host: baseSession.host, status: baseSession.status,
            startedAt: baseSession.startedAt, metadata: meta
        )

        do {
            let rawReceipt: LiveCaptureReceipt
            if let macAdapter = adapter as? MacOSLiveAdapter {
                rawReceipt = try macAdapter.capture(
                    outputPath: outputPath, allowHostWindow: allowHostWindow, session: captureSession
                )
            } else {
                rawReceipt = try adapter.capture(outputPath: outputPath, session: captureSession)
            }
            guard faber_observe_capture_valid_v1(rawReceipt.ok, rawReceipt.bytes > 0) else {
                throw LiveRuntimeError.ioFailed("Snapshot on '\(platform.rawValue)' produced an empty frame at '\(outputPath)'.")
            }
            var visualGrade: GraderReceipt?
            if verifyVisual {
                let grade = try grader.gradeCapture(
                    imageURL: URL(fileURLWithPath: rawReceipt.outputPath),
                    platform: platform.rawValue,
                    cellId: "snapshot-\(platform.rawValue)"
                )
                visualGrade = grade
                if grade.failed {
                    let detail = grade.findings.first?.message ?? "Visual grader returned \(grade.verdict)"
                    throw LiveRuntimeError.ioFailed("Visual grading failed for '\(platform.rawValue)': \(detail)")
                }
            }
            let receipt = LiveCaptureReceipt(
                ok: rawReceipt.ok, platform: rawReceipt.platform, routeId: rawReceipt.routeId,
                theme: rawReceipt.theme, fixture: rawReceipt.fixture, outputPath: rawReceipt.outputPath,
                bytes: rawReceipt.bytes, commands: rawReceipt.commands, note: rawReceipt.note,
                visualGrade: visualGrade
            )
            let save = faber_observe_capture_save_v1(source == "studio", isNewlySynthesized, cleanURL != nil)
            if save != 0 {
                let sessionAction = faber_observe_capture_session_v1(save == 2, isNewlySynthesized, cleanURL != nil)
                if sessionAction != 0 {
                    try sessionStore.updateExistingSession(
                        sessionId: baseSession.sessionId, platform: platform,
                        synthesizedFallback: captureSession, allowInsert: sessionAction == 2
                    ) { current in
                        var nextMeta = current.metadata
                        if let cleanURL { nextMeta["currentURL"] = cleanURL }
                        if let baseURL = meta["baseURL"] { nextMeta["baseURL"] = baseURL }
                        if let theme { nextMeta["theme"] = theme.rawValue }
                        if let cleanBundleId { nextMeta["bundleId"] = cleanBundleId }
                        return LiveSession(
                            sessionId: current.sessionId, platform: current.platform, device: current.device,
                            posture: current.posture, host: current.host, status: current.status,
                            startedAt: current.startedAt, metadata: nextMeta
                        )
                    }
                }
                _ = try liveWallStateStore.update { state in
                    state.bindManifest(at: repoPath)
                    if let theme { state.appearance = theme }
                    if platform == .web {
                        if let cleanURL {
                            let lower = cleanURL.lowercased()
                            if faber_observe_capture_origin_v1(true, lower.hasPrefix("http://"), lower.hasPrefix("https://")) {
                                state.webBaseURL = Self.webOrigin(from: cleanURL) ?? cleanURL
                            }
                        } else if let baseURL = meta["baseURL"] {
                            state.webBaseURL = state.webBaseURL ?? baseURL
                        }
                    }
                    if platform == .macos, let cleanBundleId { state.targetBundleId = cleanBundleId }
                    state.recordCapturedFrame(
                        LiveWallCapturedFrame(
                            platform: platform, path: receipt.outputPath, routeId: receipt.routeId ?? state.selectedRouteId,
                            theme: receipt.theme ?? theme, fixture: receipt.fixture ?? state.fixture,
                            bytes: receipt.bytes, source: source, error: nil
                        ),
                        actionMessage: "Captured \(platform.rawValue) frame (\(receipt.bytes) bytes)"
                    )
                }
            }
            return receipt
        } catch {
            if faber_observe_capture_save_v1(source == "studio", false, false) != 0,
               !LiveSessionStore.isWriterLockRefusal(error) {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: platform, source: source, action: "snapshot",
                        message: error.localizedDescription, routeId: state.selectedRouteId,
                        theme: theme ?? state.appearance, fixture: state.fixture
                    )
                }
            }
            throw error
        }
    }

    package static func webOrigin(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              faber_observe_capture_origin_v1(true, scheme == "http", scheme == "https"),
              let host = url.host else { return nil }
        if let port = url.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    package static func sha256Hex(ofFileAtPath path: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
