import FaberRust
import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization

/// The router serializes a session's RPCs. Different guests can still capture
/// concurrently. The only shared lock here protects short log-ring updates.
final class NativeObservations: Sendable {
    private let mobile, desktop: any NativeObservationDriver
    private let windows: LocalVMManager?
    private let store: ArtifactStore
    private let rfbTunnelRegistry: RealMachineRFBTunnelRegistry
    private struct Tail {
        var ring = LogRingBuffer()
        var previous: [String] = []
    }
    struct PersistBuffer: Sendable {
        let clean: Data
        let cleanSHA256: String
        let som: Data?
        let somSHA256: String?
        let px: [Int]
    }

    struct SessionForegroundState: Sendable {
        let expectedApp: String?
        let foregroundApp: String?
        let foregroundWindowTitle: String?
        let launchError: String?
        let updatedAt: ContinuousClock.Instant
    }

    private let bindings = Mutex<[String: (snapshot: String, index: AXIdentityIndex, nodes: [InspectNode])]>([:])
    private let tails = Mutex<[String: Tail]>([:])
    private let sceneReports = Mutex<[String: NativeSceneReport]>([:])
    private let persistBuffers = Mutex<[String: PersistBuffer]>([:])
    private let foregroundStates = Mutex<[String: SessionForegroundState]>([:])

    func foregroundState(for sessionId: String) -> SessionForegroundState? {
        foregroundStates.withLock { $0[sessionId] }
    }

    func recordForegroundObservation(
        sessionId: String,
        expectedApp: String?,
        foregroundApp: String?,
        foregroundWindowTitle: String?,
        launchError: String? = nil
    ) {
        foregroundStates.withLock { map in
            let prior = map[sessionId]
            map[sessionId] = SessionForegroundState(
                expectedApp: Self.nonEmpty(expectedApp) ?? prior?.expectedApp,
                foregroundApp: Self.nonEmpty(foregroundApp),
                foregroundWindowTitle: Self.nonEmpty(foregroundWindowTitle),
                launchError: Self.nonEmpty(launchError) ?? prior?.launchError,
                updatedAt: ContinuousClock.now
            )
        }
    }

    /// Best-effort throttled foreground query used during background live previews
    /// on targets where `autoInspection == false` (Windows `ssh-win-agent` and bare-metal Linux).
    func refreshForegroundIfStale(_ live: LiveSession, minInterval: Duration = .seconds(10)) {
        guard live.platform == .windows || live.platform == .linux,
              let desktopDriver = driver(live) as? DesktopObservationDriver else {
            return
        }
        let now = ContinuousClock.now
        let isFresh = foregroundStates.withLock { map -> Bool in
            guard let existing = map[live.sessionId] else { return false }
            return existing.updatedAt.duration(to: now) < minInterval
        }
        guard !isFresh else { return }
        if let info = desktopDriver.foregroundWindowInfo(live) {
            recordForegroundObservation(
                sessionId: live.sessionId,
                expectedApp: Self.expectedApp(from: live),
                foregroundApp: info.foregroundApp,
                foregroundWindowTitle: info.foregroundWindowTitle,
                launchError: Self.launchError(from: live)
            )
        } else {
            // Preserve prior values on transient failure while still throttling retries.
            foregroundStates.withLock { map in
                let prior = map[live.sessionId]
                map[live.sessionId] = SessionForegroundState(
                    expectedApp: prior?.expectedApp ?? Self.expectedApp(from: live),
                    foregroundApp: prior?.foregroundApp,
                    foregroundWindowTitle: prior?.foregroundWindowTitle,
                    launchError: prior?.launchError ?? Self.launchError(from: live),
                    updatedAt: now
                )
            }
        }
    }

    static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func expectedApp(from live: LiveSession) -> String? {
        nonEmpty(live.metadata["bundleId"])
            ?? nonEmpty(live.metadata["process"])
            ?? nonEmpty(live.metadata["app"])
    }

    static func launchError(from live: LiveSession) -> String? {
        nonEmpty(live.metadata["launchError"])
            ?? nonEmpty(live.metadata["linuxLaunchError"])
    }

    static func extractForeground(
        from nodes: [InspectNode],
        evidence: NativeObservationMetadata?,
        platform: FaberPlatform
    ) -> (app: String?, windowTitle: String?) {
        let ignored: Set<String> = [
            "desktop", "taskbar", "program manager", "explorer", "finder", "dock",
            "window server", "gnome shell", "plasmashell", "shell", "start", "search",
            "notification center", "system tray", "control center", "untitled",
        ]
        func clean(_ raw: String?) -> String? {
            guard let value = nonEmpty(raw), !ignored.contains(value.lowercased()) else { return nil }
            return value
        }

        var app: String?
        var windowTitle: String?

        if platform == .macos, let identity = evidence?.processIdentity {
            let meta = MacOSLiveAdapter.foregroundMetadata(from: identity)
            app = clean(meta.app)
            windowTitle = clean(meta.windowTitle)
        }

        let appRoles: Set<String> = ["application", "axapplication", "app"]
        let windowRoles: Set<String> = ["window", "axwindow", "frame", "dialog"]

        let rootNodes = nodes.filter { $0.parentRef == nil }
        for node in rootNodes + nodes {
            let role = node.role.lowercased().filter(\.isLetter)
            if app == nil && appRoles.contains(role), let name = clean(node.name) {
                app = name
            }
            if windowTitle == nil && windowRoles.contains(role), let name = clean(node.name) {
                windowTitle = name
            }
            if app != nil && windowTitle != nil {
                break
            }
        }
        return (app, windowTitle)
    }

    func takePersistBuffer(session: String, snapshot: String) -> PersistBuffer? {
        persistBuffers.withLock { $0.removeValue(forKey: "\(session)|\(snapshot)") }
    }

    init(store: ArtifactStore, mobile: any NativeObservationDriver, desktop: any NativeObservationDriver,
         windows: LocalVMManager? = nil,
         rfbTunnelRegistry: RealMachineRFBTunnelRegistry = RealMachineRFBTunnelRegistry()) {
        self.windows = windows
        self.store = store
        self.rfbTunnelRegistry = rfbTunnelRegistry
        self.mobile = mobile
        self.desktop = desktop
    }

    struct EnforcedSceneObservation: Sendable {
        let observation: InspectObservation
        let report: NativeSceneReport
    }

    func latestSceneReport(for sessionId: String) -> NativeSceneReport? {
        sceneReports.withLock { $0[sessionId] }
    }

    func cleanLaunch(
        _ live: LiveSession,
        appPath: String,
        expectedSHA256: String? = nil,
        previousPID: Int32? = nil,
        sceneID: String? = nil,
        fixtureAppName: String? = nil,
        fixtureAppearance: String? = nil,
        launchArguments: [String] = []
    ) throws -> GuestProcessIdentity {
        guard let desktopDriver = driver(live) as? DesktopObservationDriver else {
            throw JSONRPCError.offline("Clean launch requires DesktopObservationDriver on macOS.")
        }
        bindings.withLock { $0[live.sessionId] = nil }
        sceneReports.withLock { $0[live.sessionId] = nil }
        return try desktopDriver.cleanLaunch(
            live,
            appPath: appPath,
            expectedSHA256: expectedSHA256,
            previousPID: previousPID,
            sceneID: sceneID,
            fixtureAppName: fixtureAppName,
            fixtureAppearance: fixtureAppearance,
            launchArguments: launchArguments
        )
    }

    func cleanQuit(_ live: LiveSession, expectedPID: Int32? = nil) throws -> [Int32] {
        guard let desktopDriver = driver(live) as? DesktopObservationDriver else {
            throw JSONRPCError.offline("Clean quit requires DesktopObservationDriver on macOS.")
        }
        bindings.withLock { $0[live.sessionId] = nil }
        sceneReports.withLock { $0[live.sessionId] = nil }
        return try desktopDriver.cleanQuit(live, expectedPID: expectedPID)
    }

    private func driver(_ live: LiveSession) -> any NativeObservationDriver {
        [.ios, .android, .harmony].contains(live.platform) ? mobile : desktop
    }

    func resetVideo(_ live: LiveSession) {
        driver(live).close(live)
    }

    func close(_ live: LiveSession) throws {
        bindings.withLock { $0[live.sessionId] = nil }
        tails.withLock { $0[live.sessionId] = nil }
        sceneReports.withLock { $0[live.sessionId] = nil }
        foregroundStates.withLock { $0[live.sessionId] = nil }
        if live.platform == .macos,
           live.metadata["cleanQuitOnClose"] == "1",
           let desktopDriver = driver(live) as? DesktopObservationDriver {
            _ = try desktopDriver.cleanQuit(live, expectedPID: live.metadata["expectedPID"].flatMap(Int32.init))
        }
        driver(live).close(live)
    }

    private func logs(_ cursor: InspectRequest.LogCursor, live: LiveSession) throws -> InspectLogs {
        // Logcat, hilog and journalctl expose rolling windows. Remove only the
        // suffix/prefix overlap. Repeated messages within a tail are real lines.
        let lines = try driver(live).logs(live).suffix(2_000)
        let keys = lines.map { ArtifactStore.sha256(Data(($0.level + "\0" + $0.message).utf8)) }
        return try tails.withLock { tails in
            var tail = tails.removeValue(forKey: live.sessionId) ?? Tail()
            defer { tails[live.sessionId] = tail }
            var overlap = min(keys.count, tail.previous.count)
            while overlap > 0 && !tail.previous.suffix(overlap).elementsEqual(keys.prefix(overlap)) {
                overlap -= 1
            }
            for line in lines.dropFirst(overlap) {
                tail.ring.append(level: line.level, message: line.message)
            }
            if !keys.isEmpty { tail.previous = keys }
            return try tail.ring.page(after: cursor.after ?? 0, limit: cursor.limit)
        }
    }

    struct Sample {
        let frame: NativeFrame
        let px: [Int]
        let nodes: [InspectNode]
        let bracketed: Bool
        let skewMs: UInt
        let stable: Bool
        let ticking: Bool
        let routeObserved: String?
        let evidence: NativeObservationMetadata?
    }

    private func dimensions(_ frame: NativeFrame) throws -> [Int] {
        guard frame.scale.isFinite, frame.scale > 0, frame.png.count <= MediaFrameHeader.maxPayloadSize,
              let size = RasterImageCodec.rasterDimensions(from: frame.png),
              (1...65535).contains(size.width), (1...65535).contains(size.height), size.width * size.height <= 33_554_432 else {
            throw JSONRPCError.offline("Invalid native frame or display scale.")
        }
        return [Int(size.width), Int(size.height)]
    }

    private static func tickIgnoreRegions(
        for nodes: [RawAccessibilityNode],
        scale: Double,
        width: Int,
        height: Int
    ) -> [IgnoreRegion] {
        guard scale.isFinite, scale > 0 else { return [] }
        return nodes.compactMap { node in
            guard node.x.isFinite, node.y.isFinite, node.width.isFinite, node.height.isFinite,
                  node.width > 0, node.height > 0 else {
                return nil
            }
            let minX = max(0, Int(floor(node.x * scale)))
            let minY = max(0, Int(floor(node.y * scale)))
            let maxX = min(width, Int(ceil((node.x + node.width) * scale)))
            let maxY = min(height, Int(ceil((node.y + node.height) * scale)))
            guard maxX > minX, maxY > minY else { return nil }
            return IgnoreRegion(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }

    func similar(
        _ first: Data,
        _ second: Data,
        px: [Int],
        scale: Double = 1.0,
        tickingNodes: [RawAccessibilityNode]? = nil,
        extraIgnoreRegions: [SettleIgnoreRegion] = [],
        structuralStable: Bool = false
    ) throws -> (stable: Bool, usedTickFallback: Bool) {
        if first == second { return (true, false) }
        let a = try RasterImageCodec.cgImage(from: first)
        let b = try RasterImageCodec.cgImage(from: second)
        let w = px[0], h = px[1]
        let lhs = try VisualDiffEngine.renderRGBA(image: a, canvasWidth: w, canvasHeight: h)
        let rhs = try VisualDiffEngine.renderRGBA(image: b, canvasWidth: w, canvasHeight: h)
        let combinedIgnores: [IgnoreRegion] = {
            var regions = tickingNodes.map { Self.tickIgnoreRegions(for: $0, scale: scale, width: w, height: h) } ?? []
            regions.append(contentsOf: extraIgnoreRegions.map { IgnoreRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height) })
            return regions
        }()
        if !extraIgnoreRegions.isEmpty || (structuralStable && tickingNodes == nil) {
            let settleIgnores = combinedIgnores.map { SettleIgnoreRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
            let verdict = SettleStabilityEvaluator.evaluateRGBA(
                beforeRGBA: lhs,
                afterRGBA: rhs,
                width: w,
                height: h,
                ignoreRegions: settleIgnores,
                structuralStable: structuralStable
            )
            // Never fall through to global SSIM after explicit ignore-region / localized-tick rejection.
            return (verdict.isStable, verdict.usedTickFallback)
        }
        guard let tickingNodes else {
            let ok = VisualDiffEngine.computeSSIM(beforeRGBA: lhs, afterRGBA: rhs, width: w, height: h, ignoreRegions: combinedIgnores) >= 0.995
            return (ok, !combinedIgnores.isEmpty && ok)
        }
        let tickRegions = Self.tickIgnoreRegions(for: tickingNodes, scale: scale, width: w, height: h) + extraIgnoreRegions.map { IgnoreRegion(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        let tolerance = Int(VisualDiffEngine.defaultChannelTolerance)
        var evaluatedOutside = 0
        for y in 0..<h {
            let rowBase = y * w
            for x in 0..<w {
                if tickRegions.contains(where: { x >= $0.x && x < $0.x + $0.width && y >= $0.y && y < $0.y + $0.height }) {
                    continue
                }
                evaluatedOutside += 1
                let offset = (rowBase + x) * 4
                if abs(Int(lhs[offset]) - Int(rhs[offset])) > tolerance
                    || abs(Int(lhs[offset + 1]) - Int(rhs[offset + 1])) > tolerance
                    || abs(Int(lhs[offset + 2]) - Int(rhs[offset + 2])) > tolerance
                    || abs(Int(lhs[offset + 3]) - Int(rhs[offset + 3])) > tolerance {
                    return (false, false)
                }
            }
        }
        guard evaluatedOutside > 0 else { return (false, false) }
        let ok = VisualDiffEngine.computeSSIM(
            beforeRGBA: lhs,
            afterRGBA: rhs,
            width: w,
            height: h,
            ignoreRegions: tickRegions
        ) >= 0.995
        return (ok, ok)
    }

    static func isDynamicTickText(_ oldText: String, _ newText: String) -> Bool {
        guard oldText != newText else { return false }
        let patterns = [
            #/^\s*\d{1,2}:\d{2}(?::\d{2})?(?:\s*[APap][Mm])?\s*$/#,
            #/(?i)^\s*\d{1,3}\s*(?:s|sec|secs)\s*$/#,
            #/(?i)^\s*(?:expires?|refreshes?|resets?|valid for|next code)\s+(?:in\s+)?\d{1,3}\s*(?:s|sec|secs)\s*$/#,
            #/^\s*(?:\d{3}\s\d{3}|\d{4}\s\d{4}|\d{6}|\d{8})\s*$/#,
        ]
        return patterns.contains { pattern in
            oldText.wholeMatch(of: pattern) != nil && newText.wholeMatch(of: pattern) != nil
        }
    }

    private static func isDynamicTickRawNode(_ old: RawAccessibilityNode, _ now: RawAccessibilityNode) -> Bool {
        let protectedIDs: Set<String> = ["faber.route", "route.observed", "faber.fixture", "export.subtitle"]
        let containerRoles: Set<String> = ["window", "axwindow", "application", "axapplication", "frame", "dialog"]
        let normalizedRole = old.role.lowercased().filter(\.isLetter)
        guard !old.interactive, !now.interactive,
              old.children.isEmpty, now.children.isEmpty,
              !protectedIDs.contains(old.nativeId ?? ""),
              !protectedIDs.contains(now.nativeId ?? ""),
              !containerRoles.contains(normalizedRole),
              old.role == now.role,
              old.x == now.x, old.y == now.y, old.width == now.width, old.height == now.height,
              old.hitX == now.hitX, old.hitY == now.hitY, old.hitWidth == now.hitWidth, old.hitHeight == now.hitHeight,
              old.enabled == now.enabled,
              old.visible == now.visible,
              old.decorative == now.decorative,
              old.truncated == now.truncated,
              old.toggleState == now.toggleState,
              old.rowGroup == now.rowGroup,
              old.container == now.container,
              old.overflowX == now.overflowX, old.overflowY == now.overflowY,
              old.isInline == now.isInline else {
            return false
        }
        // WDA falls back to element name as automationId when identifier is absent.
        if old.nativeId != now.nativeId {
            guard let oldID = old.nativeId, let newID = now.nativeId,
                  oldID == old.name, newID == now.name,
                  isDynamicTickText(oldID, newID) else {
                return false
            }
        }
        var sawTick = false
        if old.name != now.name {
            guard isDynamicTickText(old.name, now.name) else { return false }
            sawTick = true
        }
        if old.text != now.text {
            guard let o = old.text, let n = now.text, isDynamicTickText(o, n) else { return false }
            sawTick = true
        }
        if old.fullText != now.fullText {
            guard let o = old.fullText, let n = now.fullText, isDynamicTickText(o, n) else { return false }
            sawTick = true
        }
        return sawTick && old.fontSizePt == now.fontSizePt && old.lineHeightPt == now.lineHeightPt
            && old.fgColor == now.fgColor && old.bgColor == now.bgColor
            && old.scrollWidth == now.scrollWidth && old.clientWidth == now.clientWidth
            && old.scrollHeight == now.scrollHeight && old.clientHeight == now.clientHeight
            && old.isLargeText == now.isLargeText && old.isUIComponent == now.isUIComponent
            && old.fontCJKVerified == now.fontCJKVerified
    }

    static func dynamicTickBounds(_ lhs: [RawAccessibilityNode], _ rhs: [RawAccessibilityNode]) -> [RawAccessibilityNode]? {
        guard lhs.count == rhs.count else { return nil }
        var changed: [RawAccessibilityNode] = []
        for (old, now) in zip(lhs, rhs) {
            if old == now { continue }
            if old.children.isEmpty && now.children.isEmpty {
                guard isDynamicTickRawNode(old, now) else { return nil }
                changed.append(now)
                continue
            }
            var oldNoChildren = old
            var nowNoChildren = now
            oldNoChildren.children = []
            nowNoChildren.children = []
            guard oldNoChildren == nowNoChildren,
                  let childTicks = dynamicTickBounds(old.children, now.children) else {
                return nil
            }
            changed.append(contentsOf: childTicks)
        }
        return changed
    }

    static func semanticallyEquivalentIgnoringDynamicTicks(_ lhs: [RawAccessibilityNode], _ rhs: [RawAccessibilityNode]) -> Bool {
        dynamicTickBounds(lhs, rhs) != nil
    }

    /// Take two semantic reads between frames. Matching AX and SSIM establish
    /// settle. Only identical frame hashes qualify for bracketed measurements.
    /// In `fast` mode, executes a single frame+tree pass and marks `bracketed = false`.
    private func sample(_ live: LiveSession, until deadline: ContinuousClock.Instant, retry: Bool, fastMode: Bool = false) throws -> Sample {
        let source = driver(live)
        if fastMode {
            let began = DispatchTime.now().uptimeNanoseconds
            let frame = try source.inspectionFrame(live)
            let px = try dimensions(frame)
            let rawTree = try source.tree(live)
            guard !rawTree.isEmpty else { throw JSONRPCError.offline("Native accessibility tree is empty.") }
            let skew = DispatchTime.now().uptimeNanoseconds - began
            let normalizedNodes = try AXNormalizer.normalize(rawTree)
            let routeObserved = AXNormalizer.extractObservedRoute(from: normalizedNodes)
            return Sample(frame: frame, px: px, nodes: normalizedNodes, bracketed: false,
                          skewMs: UInt((skew + 999_999) / 1_000_000), stable: true, ticking: false,
                          routeObserved: routeObserved, evidence: nil)
        }
        let clock = ContinuousClock()
        let configuredIgnores = SettleStabilityEvaluator.parseIgnoreRegions(from: live.metadata["settleIgnoreRegions"])
        let allowLocalizedTick = live.metadata["settleAllowLocalizedTick"] == "1"
        var began = DispatchTime.now().uptimeNanoseconds
        var first = try source.inspectionFrame(live)
        var firstSize = try dimensions(first)
        var tree = try source.tree(live)
        while true {
            let next = try source.tree(live)
            guard !next.isEmpty else { throw JSONRPCError.offline("Native accessibility tree is empty.") }
            let beforeFrame = DispatchTime.now().uptimeNanoseconds
            let last = try source.inspectionFrame(live)
            let px = try dimensions(last)
            let skew = DispatchTime.now().uptimeNanoseconds - began
            let sameGeometry = faber_observe_sample_geometry_v1(px == firstSize, first.scale == last.scale, first.captureKind == last.captureKind)
            let exactSemantic = tree == next
            let tickNodes = exactSemantic ? nil : Self.dynamicTickBounds(tree, next)
            let optInStructural = (!configuredIgnores.isEmpty || allowLocalizedTick)
                ? SettleStabilityEvaluator.isStructurallyEquivalent(tree, next)
                : false
            let semantic = exactSemantic || tickNodes != nil || optInStructural
            let exact = sameGeometry && exactSemantic && first.png == last.png
            let similarity: (stable: Bool, usedTickFallback: Bool) = sameGeometry && semantic
                ? try similar(
                    first.png,
                    last.png,
                    px: px,
                    scale: last.scale,
                    tickingNodes: tickNodes,
                    extraIgnoreRegions: configuredIgnores,
                    structuralStable: optInStructural
                )
                : (false, false)
            let pixels = similarity.stable
            let now = clock.now
            let stable = faber_observe_sample_stable_v1(sameGeometry, semantic, pixels, now <= deadline)
            let settled = faber_observe_scene_frame_v1(stable, !exact)
            let tickingOnly = pixels && ((semantic && !exactSemantic) || similarity.usedTickFallback)
            if faber_observe_sample_finish_v1(retry, (live.platform == .linux && !tickingOnly) ? settled : stable, now >= deadline) {
                let normalizedNodes = try AXNormalizer.normalize(next)
                let rawEvidence: NativeObservationMetadata?
                if let desktopDriver = source as? DesktopObservationDriver {
                    rawEvidence = try desktopDriver.observedEvidence(live, normalizedNodes: normalizedNodes)
                } else {
                    rawEvidence = try source.observedEvidence(live)
                }
                // Strictly derive routeObserved and fixtureObserved from independent guest/AX observation —
                // never copy dispatched route/fixture parameters from LiveSession metadata.
                let routeObserved = rawEvidence?.routeObserved ?? AXNormalizer.extractObservedRoute(from: normalizedNodes)
                let fixtureObserved = rawEvidence?.fixtureObserved ?? AXNormalizer.extractObservedFixture(from: normalizedNodes)
                let evidence = rawEvidence.map { ev in
                    NativeObservationMetadata(
                        routeObserved: routeObserved,
                        fixtureObserved: fixtureObserved,
                        processIdentity: ev.processIdentity,
                        occluded: ev.occluded,
                        helperProtocolVersion: ev.helperProtocolVersion,
                        fieldEvidence: ev.fieldEvidence
                    )
                }
                let captured = live.platform == .linux && settled && last.captureKind == .sampledPreview
                    ? NativeFrame(png: last.png, scale: last.scale, captureKind: .settledStill) : last
                return Sample(frame: captured, px: px, nodes: normalizedNodes, bracketed: exact,
                              skewMs: UInt((skew + 999_999) / 1_000_000), stable: stable, ticking: tickingOnly,
                              routeObserved: routeObserved, evidence: evidence)
            }
            began = beforeFrame
            first = last
            firstSize = px
            tree = next
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    private func observation(_ sample: Sample, request: InspectRequest, live: LiveSession) throws -> InspectObservation {
        guard let platform = FaberPlatform(rawValue: live.platform.rawValue), platform != .web,
              request.session == live.sessionId else { throw JSONRPCError.invalid() }
        let unit: InspectFrame.Unit = switch platform {
        case .ios, .macos: .pt
        case .windows, .linux: .dip
        case .android: .dp
        case .harmony: .vp
        case .web: .csspx
        }
        let scale = sample.frame.scale
        let transform: [Double] = [scale, 0, 0, scale, 0, 0]
        let px = sample.px
        let cleanSHA256 = ArtifactStore.sha256(sample.frame.png)
        let clean = try store.url(for: store.put(sample.frame.png, knownDigest: cleanSHA256))
        // Apply filters after assigning refs so the same preorder walk can
        // revalidate an action without retaining request options out-of-band.
        let nodes = AXNormalizer.filtered(sample.nodes, for: request)
        var som: InspectImage?
        var somBytes: Data?
        var somSHA256: String?
        if request.som == true && !nodes.isEmpty {
            let marked = try SetOfMarkRenderer().render(cleanPNG: sample.frame.png, nodes: nodes, toPx: transform)
            let digest = ArtifactStore.sha256(marked.png)
            somBytes = marked.png
            somSHA256 = digest
            som = try InspectImage(image: store.url(for: store.put(marked.png, knownDigest: digest)).path, px: px)
        }
        let frame = try InspectFrame(clean: .init(image: clean.path, px: px), som: som,
                                     unit: unit, toPx: transform, captureKind: sample.frame.captureKind)
        let page = try request.logs.map { try logs($0, live: live) }
        let revision = DispatchTime.now().uptimeNanoseconds
        let snapshotId = "p\(revision)"
        let consistency: InspectObservation.Consistency = sample.bracketed
            ? .bracketed
            : ((request.mode == "fast" || (sample.stable && sample.ticking)) ? .instrumented : .unstable)
        let expected = Self.expectedApp(from: live)
        let extractedFG = Self.extractForeground(from: sample.nodes, evidence: sample.evidence, platform: platform)
        let fgApp = extractedFG.app ?? Self.nonEmpty(live.metadata["foregroundApp"])
        let fgTitle = extractedFG.windowTitle ?? Self.nonEmpty(live.metadata["foregroundWindowTitle"])
        let launchErr = Self.launchError(from: live)
        if fgApp != nil || fgTitle != nil || launchErr != nil || expected != nil {
            recordForegroundObservation(
                sessionId: live.sessionId,
                expectedApp: expected,
                foregroundApp: fgApp,
                foregroundWindowTitle: fgTitle,
                launchError: launchErr
            )
        }
        let result = try InspectObservation(session: request.session, epoch: request.epoch, snapshot: snapshotId,
            revision: revision, platform: platform, routeObserved: sample.routeObserved, frame: frame, nodes: nodes,
            consistency: consistency, settle: sample.stable ? .stable : .timeout,
            viewport: AgentRect(x: 0, y: 0, width: Double(px[0]) / scale, height: Double(px[1]) / scale),
            skewBoundMs: sample.bracketed ? sample.skewMs : nil, logs: page,
            expectedApp: expected, foregroundApp: fgApp, foregroundWindowTitle: fgTitle, launchError: launchErr)
        persistBuffers.withLock { map in
            if map.count > 16 { map.removeAll(keepingCapacity: true) }
            map["\(request.session)|\(snapshotId)"] = PersistBuffer(
                clean: sample.frame.png,
                cleanSHA256: cleanSHA256,
                som: somBytes,
                somSHA256: somSHA256,
                px: px
            )
        }
        let index = AXIdentityIndex(sample.nodes)
        bindings.withLock { $0[live.sessionId] = (result.snapshot, index, sample.nodes) }
        return result
    }

    /// Fast AX-only inspection (`includeImage: false`) avoiding screenshot capture and artifact storage.
    func inspectTreeOnly(_ request: InspectRequest, live: LiveSession) throws -> (
        snapshot: String,
        epoch: UInt64,
        revision: UInt64,
        routeObserved: String?,
        settle: ActReceipt.Settle,
        nodes: [InspectNode],
        logs: InspectLogs?
    ) {
        guard request.session == live.sessionId else { throw JSONRPCError.invalid() }
        let source = driver(live)
        let rawTree = try source.tree(live)
        guard !rawTree.isEmpty else { throw JSONRPCError.offline("Native accessibility tree is empty.") }
        let normalizedNodes = try AXNormalizer.normalize(rawTree)
        let nodes = AXNormalizer.filtered(normalizedNodes, for: request)
        let page = try request.logs.map { try logs($0, live: live) }
        let revision = DispatchTime.now().uptimeNanoseconds
        let snapshotId = "p\(revision)"
        bindings.withLock { $0[live.sessionId] = (snapshotId, AXIdentityIndex(normalizedNodes), normalizedNodes) }
        let routeObserved = AXNormalizer.extractObservedRoute(from: normalizedNodes)
        return (snapshotId, request.epoch, revision, routeObserved, .stable, nodes, page)
    }

    func inspect(_ request: InspectRequest, live: LiveSession) throws -> InspectObservation {
        // Check mandatory enforcement flag BEFORE decoding/falling back so missing or malformed
        // expectations immediately return MISSING_EVIDENCE instead of falling back to plain observation.
        let enforced = DesktopObservationDriver.isSceneEvidenceEnforced(metadata: live.metadata)
        let resolution = DesktopObservationDriver.resolveSceneExpectation(metadata: live.metadata)
        let expectation: NativeSceneExpectation?
        if enforced {
            switch resolution {
            case .valid(let decoded):
                expectation = decoded
            case .absent:
                throw JSONRPCError.offline(
                    "MISSING_EVIDENCE: Mandatory native scene enforcement is enabled, but scene expectation is missing."
                )
            case .malformed(let detail):
                throw JSONRPCError.offline(
                    "MISSING_EVIDENCE: Mandatory native scene enforcement is enabled, but scene expectation is malformed (\(detail))."
                )
            }
        } else {
            if case .valid(let decoded) = resolution {
                expectation = decoded
            } else {
                expectation = nil
            }
        }

        let start = ContinuousClock.now
        let deadline = start.advanced(by: .milliseconds(Int(clamping: request.timeoutMs)))
        let fastMode = (request.mode == "fast") && !enforced
        var sampled = try sample(live, until: deadline, retry: false, fastMode: fastMode)
        // A route transition may overlap the first inspection. Take at most one
        // more complete frame/tree bracket within the original time budget.
        let now = ContinuousClock.now
        if !fastMode && !faber_observe_sample_finish_v1(true, sampled.stable && sampled.bracketed,
                                           now.advanced(by: start.duration(to: now)) >= deadline) {
            sampled = try sample(live, until: deadline, retry: false)
        }
        let observed = try observation(sampled, request: request, live: live)
        if let expectation {
            let report = evaluateSample(sampled, observed: observed, sessionId: live.sessionId, expectation: expectation)
            if enforced && !report.isPass {
                let details = report.incomparableReasons.map(\.rawValue) + report.failureReasons
                let suffix = details.isEmpty ? report.verdict.rawValue : details.joined(separator: ",")
                let prefix = report.verdict == .incomparable ? "MISSING_EVIDENCE: " : ""
                throw JSONRPCError.offline("\(prefix)Native scene evidence \(report.verdict.rawValue): \(suffix)")
            }
        }
        return observed
    }

    /// Runs an enforced native scene inspection and returns both the observation and the recorded `latestSceneReport`.
    func inspectEnforcedScene(_ request: InspectRequest, live: LiveSession) throws -> EnforcedSceneObservation {
        var metadata = live.metadata
        if !DesktopObservationDriver.isSceneEvidenceEnforced(metadata: metadata) {
            metadata["enforceSceneEvidence"] = "1"
        }
        let enforcedLive = LiveSession(
            sessionId: live.sessionId,
            platform: live.platform,
            device: live.device,
            posture: live.posture,
            host: live.host,
            status: live.status,
            startedAt: live.startedAt,
            metadata: metadata
        )
        let obs = try inspect(request, live: enforcedLive)
        guard let report = latestSceneReport(for: live.sessionId) else {
            throw JSONRPCError.offline("MISSING_EVIDENCE: Enforced native scene inspection did not record a scene report.")
        }
        return EnforcedSceneObservation(observation: obs, report: report)
    }

    private func evaluateSample(
        _ sampled: Sample,
        observed: InspectObservation,
        sessionId: String,
        expectation: NativeSceneExpectation
    ) -> NativeSceneReport {
        let report = NativeSceneEvidenceEvaluator.evaluate(
            observation: observed,
            evidence: sampled.evidence,
            expectation: expectation,
            unfilteredNodes: sampled.nodes
        )
        sceneReports.withLock { $0[sessionId] = report }
        return report
    }

    /// Decodes an optional `NativeSceneExpectation` from `LiveSession.metadata` so production
    /// `inspect` calls automatically evaluate native scene evidence via `evaluateScene`.
    static func sceneExpectation(from live: LiveSession) -> NativeSceneExpectation? {
        if case .valid(let expectation) = DesktopObservationDriver.resolveSceneExpectation(metadata: live.metadata) {
            return expectation
        }
        return nil
    }

    /// Evaluates a native scene against `expectation` using strictly independent observations.
    /// Transport failures, missing signals, or ambiguous identity always yield `.incomparable`
    /// with a structured `IncomparableReason` (never upgrading unknown to pass).
    func evaluateScene(
        _ request: InspectRequest,
        live: LiveSession,
        expectation: NativeSceneExpectation
    ) -> NativeSceneReport {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(clamping: request.timeoutMs)))
        do {
            let sampled = try sample(live, until: deadline, retry: false)
            let observed = try observation(sampled, request: request, live: live)
            return evaluateSample(sampled, observed: observed, sessionId: live.sessionId, expectation: expectation)
        } catch let error as LiveRuntimeError {
            let desc = error.localizedDescription.lowercased()
            let reason: IncomparableReason
            if desc.contains("ambiguous_pid") {
                reason = .ambiguousPID
            } else if desc.contains("stale_helper") {
                reason = .staleHelper
            } else if desc.contains("stale_process") {
                reason = .staleProcess
            } else if desc.contains("timeout") || desc.contains("lost") || desc.contains("no response") {
                reason = .lostResponse
            } else {
                reason = .guestUnavailable
            }
            let report = NativeSceneEvidenceEvaluator.evaluate(
                observation: nil,
                evidence: nil,
                expectation: expectation,
                transportFailure: reason
            )
            sceneReports.withLock { $0[live.sessionId] = report }
            return report
        } catch {
            let report = NativeSceneEvidenceEvaluator.evaluate(
                observation: nil,
                evidence: nil,
                expectation: expectation,
                transportFailure: .guestUnavailable
            )
            sceneReports.withLock { $0[live.sessionId] = report }
            return report
        }
    }

    func sendPreviewInput(_ live: LiveSession, width: Int, height: Int,
                          command: (Double) throws -> LiveInputAction) throws {
        if live.metadata["transport"] == RealMachineRFBClient.transportTag {
            let endpoint = try RealMachineRFBClient.endpoint(from: live)
            _ = try RealMachineRFBClient(tunnelRegistry: rfbTunnelRegistry).exchange(
                endpoint: endpoint,
                sessionId: live.sessionId,
                width: width,
                height: height,
                action: command(1),
                keychainHost: live.metadata["sshTunnelHost"],
                keychainPort: live.metadata["sshRemotePort"].flatMap(Int.init)
            )
            return
        }
        let source = driver(live)
        if live.metadata["transport"] == "qemu-rfb" {
            guard let windows else { throw JSONRPCError.offline("Missing Windows console manager.") }
            _ = try windows.consoleFrame(live, width: width, height: height, action: command(1))
            return
        }
        let frame = try (source as? DesktopObservationDriver)?.frame(live, allowWindowFallback: false)
            ?? source.frame(live)
        guard try dimensions(frame) == [width, height] else {
            throw JSONRPCError.offline("Preview size changed or the frame is cropped. Refresh the full guest display.")
        }
        try source.send(command(frame.scale), session: live)
    }

    func preview(_ live: LiveSession) throws -> NativeFrame {
        if live.metadata["transport"] == RealMachineRFBClient.transportTag {
            let endpoint = try RealMachineRFBClient.endpoint(from: live)
            return try RealMachineRFBClient(tunnelRegistry: rfbTunnelRegistry).exchange(
                endpoint: endpoint,
                sessionId: live.sessionId,
                keychainHost: live.metadata["sshTunnelHost"],
                keychainPort: live.metadata["sshRemotePort"].flatMap(Int.init)
            ).frame
        }
        if live.metadata["transport"] == "qemu-rfb" {
            guard let windows else { throw JSONRPCError.offline("Missing Windows console manager.") }
            return try windows.consoleFrame(live)
        }
        let source = driver(live)
        let frame = try source.frame(live)
        let size = try dimensions(frame)
        guard live.platform == .linux, frame.captureKind == .sampledPreview else { return frame }
        // A visual preview can precede accessibility readiness. Require two
        // separate acquisitions, never two decodes of the same PNG.
        let next = try source.frame(live)
        let geometry = try faber_observe_sample_geometry_v1(size == dimensions(next),
            frame.scale == next.scale, frame.captureKind == next.captureKind)
        guard faber_observe_scene_frame_v1(geometry, frame.png != next.png) else { return next }
        return NativeFrame(png: next.png, scale: next.scale, captureKind: .settledStill)
    }

    func act(_ request: ActRequest, previous: InspectObservation, live: LiveSession) throws -> ActReceipt {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(Int(clamping: request.timeoutMs)))
        let stale = AgentFailure(code: .staleRef, message: "The guest, viewport or element changed. Inspect again.",
                                 actionId: request.actionId)
        guard faber_observe_activity_epoch_v1(live.sessionId == request.session && previous.session == request.session,
                  previous.epoch == request.epoch, previous.snapshot == request.snapshot, previous.platform.rawValue == live.platform.rawValue),
              let viewport = previous.viewport else { throw stale }
        func receipt(_ dispatch: ActReceipt.Dispatch, _ sample: Sample? = nil, effectOutcome: String? = nil) throws -> ActReceipt {
            var result: InspectObservation?
            var effect: ActReceipt.Effect = .unverified
            if let sample, request.thenInspect == true {
                let priorUnfiltered = bindings.withLock { map -> [InspectNode]? in
                    guard let entry = map[live.sessionId], entry.snapshot == previous.snapshot else { return nil }
                    return entry.nodes
                }
                result = try observation(sample, request: InspectRequest(session: request.session, epoch: request.epoch,
                    timeoutMs: request.timeoutMs, mode: request.mode), live: live)
                if dispatch == .sent {
                    let routeChanged = previous.routeObserved != nil
                        && sample.routeObserved.map { !$0.isEmpty && $0 != previous.routeObserved } ?? false
                    func isClockTick(_ old: InspectNode, _ now: InspectNode) -> Bool {
                        guard !old.interactive, !now.interactive,
                              old.role == now.role,
                              old.enabled == now.enabled, old.visible == now.visible, old.toggleState == now.toggleState,
                              old.bounds == now.bounds, old.name != now.name else { return false }
                        if old.nativeId != now.nativeId {
                            guard let oldID = old.nativeId, let newID = now.nativeId,
                                  oldID == old.name, newID == now.name else { return false }
                        }
                        return NativeObservations.isDynamicTickText(old.name, now.name)
                    }
                    func meaningfulDiff(_ old: InspectNode, _ now: InspectNode) -> Bool {
                        if isClockTick(old, now) { return false }
                        if old.role != now.role || old.name != now.name || old.nativeId != now.nativeId
                            || old.enabled != now.enabled || old.visible != now.visible || old.toggleState != now.toggleState {
                            return true
                        }
                        return abs(old.bounds.x - now.bounds.x) > 2.0
                            || abs(old.bounds.y - now.bounds.y) > 2.0
                            || abs(old.bounds.width - now.bounds.width) > 2.0
                            || abs(old.bounds.height - now.bounds.height) > 2.0
                    }
                    let nodesChanged: Bool
                    if let priorUnfiltered {
                        if priorUnfiltered.count != sample.nodes.count {
                            nodesChanged = true
                        } else {
                            let currentByRef = Dictionary(uniqueKeysWithValues: sample.nodes.map { ($0.ref, $0) })
                            nodesChanged = priorUnfiltered.contains { old in
                                guard let now = currentByRef[old.ref] else { return true }
                                return meaningfulDiff(old, now)
                            }
                        }
                    } else {
                        // Without the unfiltered baseline (e.g. after daemon restart), avoid false
                        // positives when `previous.nodes` may have come from a filtered inspect.
                        let currentByRef = Dictionary(uniqueKeysWithValues: sample.nodes.map { ($0.ref, $0) })
                        nodesChanged = previous.nodes.contains { old in
                            guard let now = currentByRef[old.ref] else { return true }
                            return meaningfulDiff(old, now)
                        }
                    }
                    let settledStable = sample.stable && request.mode != "fast"
                    if let expected = request.expect?.route {
                        if let observed = sample.routeObserved, settledStable {
                            effect = (observed == expected) ? .verified : .failed
                        }
                    } else if settledStable && (routeChanged || nodesChanged) {
                        effect = .verified
                    }
                }
            }
            return try ActReceipt(session: request.session, epoch: request.epoch, snapshot: request.snapshot,
                actionId: request.actionId, dispatch: dispatch, effect: effect,
                settle: sample?.stable == true ? .stable : .timeout, observation: result,
                effectOutcome: effectOutcome)
        }

        func convertRawToLiveAX(_ raw: [RawAccessibilityNode]) -> LiveAXNode? {
            guard !raw.isEmpty else { return nil }
            func toNode(_ n: RawAccessibilityNode) -> LiveAXNode {
                LiveAXNode(
                    automationId: n.nativeId ?? "",
                    name: n.name,
                    controlType: n.role,
                    bounds: LiveAXBounds(x: Int(n.x.rounded()), y: Int(n.y.rounded()), width: Int(max(0, n.width).rounded()), height: Int(max(0, n.height).rounded())),
                    isEnabled: n.enabled,
                    hasKeyboardFocus: n.hasKeyboardFocus ?? false,
                    isOffscreen: n.visible.map { !$0 },
                    isInteractive: n.interactive,
                    rowGroup: n.rowGroup,
                    fgColor: n.fgColor,
                    bgColor: n.bgColor,
                    fontSizePt: n.fontSizePt,
                    fontCJKVerified: n.fontCJKVerified,
                    toggleState: n.toggleState,
                    children: n.children.map(toNode)
                )
            }
            if raw.count == 1 { return toNode(raw[0]) }
            return LiveAXNode(
                automationId: "faber.synthetic-root",
                name: "root",
                controlType: "root",
                bounds: LiveAXBounds(x: 0, y: 0, width: Int(viewport.width.rounded()), height: Int(viewport.height.rounded())),
                isEnabled: true,
                hasKeyboardFocus: false,
                children: raw.map(toNode)
            )
        }

        let action = request.action
        guard faber_observe_duration_v1(UInt64(action.durationMs ?? 0), UInt64(request.timeoutMs)) else { return try receipt(.rejected) }
        let w = viewport.width, h = viewport.height
        let sx = 1 / previous.frame.toPx[0]
        func clamp(_ x: Double, _ y: Double) -> [Double] {
            [faber_observe_position_v1(x, w, sx, true), faber_observe_position_v1(y, h, sx, true)]
        }
        func inside(_ p: [Double]) -> Bool {
            p.count == 2 && faber_observe_position_v1(p[0], w, sx, false) >= 0 && faber_observe_position_v1(p[1], h, sx, false) >= 0
        }
        var point = action.xy ?? action.norm.map { clamp($0[0] * w, $0[1] * h) }
        let source = driver(live)
        var capturedBeforeRaw: [RawAccessibilityNode]?
        if let ref = action.ref ?? action.target {
            let binding = bindings.withLock { $0[live.sessionId] }
            let identities = binding?.snapshot == previous.snapshot ? binding?.index : AXIdentityIndex(previous.nodes)
            let bound = previous.nodes.filter { action.ref != nil ? $0.ref == ref : $0.nativeId == ref || $0.name == ref }
            guard let old = bound.first, faber_observe_activity_binding_v1(bound.count == 1, old.interactive, old.enabled, old.visible != false),
                  let raw = try? source.tree(live), let current = try? AXNormalizer.normalize(raw),
                  let node = current.first(where: { $0.ref == old.ref }),
                  faber_observe_activity_binding_v1(identities?.matchesPath(to: node, in: AXIdentityIndex(current)) == true,
                    node.interactive, node.enabled, node.visible != false) else { throw stale }
            capturedBeforeRaw = raw
            let hit = node.hit ?? node.bounds
            func near(_ a: AgentRect, _ b: AgentRect) -> Bool {
                faber_observe_near_v1(a.x - b.x, a.y - b.y, a.width - b.width, a.height - b.height)
            }
            guard faber_observe_activity_hit_v1(near(node.bounds, old.bounds), near(hit, old.hit ?? old.bounds),
                  hit.width > 0, hit.height > 0) else { throw stale }
            point = [hit.x + hit.width / 2, hit.y + hit.height / 2]
        }
        let fastMode = request.mode == "fast"
        if !fastMode && (point != nil || action.op == .scroll) {
            guard let frame = try? source.frame(live), (try? dimensions(frame)) == previous.frame.clean.px,
                  frame.scale == previous.frame.toPx[0] else { throw stale }
        }
        guard faber_observe_activity_inside_v1(point.map(inside) != false, action.endXY.map(inside) != false) else { return try receipt(.rejected) }
        let commands: [LiveInputAction]
        switch action.op {
        case .tap:
            guard let point else { return try receipt(.rejected) }
            commands = [.tap(x: point[0], y: point[1], target: nil)]
        case .type:
            let focus: [LiveInputAction] = point.map { [.tap(x: $0[0], y: $0[1], target: nil)] } ?? []
            commands = focus + [.type(text: action.text!, target: nil)]
        case .swipe:
            guard let p = point, let q = action.endXY else { return try receipt(.rejected) }
            commands = [.swipe(x1: p[0], y1: p[1], x2: q[0], y2: q[1], durationMs: action.durationMs.map { Int($0) })]
        case .scroll:
            let p = point ?? [w / 2, h / 2]
            let delta = action.delta!
            let q = clamp(p[0] - delta[0], p[1] - delta[1])
            guard p != q else { return try receipt(.rejected) }
            commands = [.swipe(x1: p[0], y1: p[1], x2: q[0], y2: q[1], durationMs: 250)]
        case .key: commands = [.key(name: action.key!)]
        case .back: commands = [.key(name: "back")]
        case .wait: commands = [.wait(durationMs: Int(action.durationMs!))]
        }
        guard ContinuousClock.now < deadline else { return try receipt(.rejected) }
        let reconcileDesktopTap = action.op == .tap && (live.platform == .macos || live.platform == .linux)
        if reconcileDesktopTap && capturedBeforeRaw == nil {
            capturedBeforeRaw = try? source.tree(live)
        }
        // Re-check deadline immediately after pre-action AX capture before dispatching input.
        guard ContinuousClock.now < deadline else { return try receipt(.rejected) }
        var dispatched = false
        do {
            for command in commands {
                if case .wait(let ms) = command { Thread.sleep(forTimeInterval: Double(ms) / 1_000) }
                else { try source.send(command, session: live) }
            }
            dispatched = true
            let sampled = try sample(live, until: deadline, retry: true, fastMode: fastMode)
            var reconciledOutcome: String?
            if reconcileDesktopTap {
                if let beforeRaw = capturedBeforeRaw, let beforeNode = convertRawToLiveAX(beforeRaw) {
                    let result = PostActionReconciler.reconcile(
                        before: beforeNode,
                        observeAfter: {
                            let afterRaw = try source.tree(live)
                            guard let afterNode = convertRawToLiveAX(afterRaw) else {
                                throw LiveRuntimeError.ioFailed("Post-action accessibility tree was empty.")
                            }
                            return afterNode
                        }
                    )
                    reconciledOutcome = result.outcome.rawValue
                } else {
                    reconciledOutcome = PostActionEffectOutcome.outcomeUnknown.rawValue
                }
            }
            return try receipt(.sent, sampled, effectOutcome: reconciledOutcome)
        } catch {
            if dispatched {
                let fallbackOutcome: String?
                if reconcileDesktopTap {
                    if let beforeRaw = capturedBeforeRaw, let beforeNode = convertRawToLiveAX(beforeRaw) {
                        fallbackOutcome = PostActionReconciler.reconcile(
                            before: beforeNode,
                            observeAfter: {
                                let afterRaw = try source.tree(live)
                                guard let afterNode = convertRawToLiveAX(afterRaw) else {
                                    throw LiveRuntimeError.ioFailed("Post-action accessibility tree was empty.")
                                }
                                return afterNode
                            }
                        ).outcome.rawValue
                    } else {
                        fallbackOutcome = PostActionEffectOutcome.outcomeUnknown.rawValue
                    }
                } else {
                    fallbackOutcome = nil
                }
                return try receipt(.sent, nil, effectOutcome: fallbackOutcome)
            }
            throw AgentFailure(code: .outcomeUnknown, message: "Input or follow-up observation was not acknowledged.",
                               actionId: request.actionId)
        }
    }
}
