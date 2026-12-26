import FaberProtocol
import FaberRust
import Darwin
import Foundation
import Synchronization

/// Multi-process-safe persistence and lookup store for active `LiveSession` records (`~/.faber/live-sessions.json`).
public final class LiveSessionStore: Sendable {
    public let sessionsFileURL: URL
    public let runnerRegistry: RunnerProfileRegistry
    private let sessionsLock = Mutex<Void>(())

    public init(sessionsFileURL: URL, runnerRegistry: RunnerProfileRegistry) {
        self.sessionsFileURL = sessionsFileURL.standardizedFileURL
        self.runnerRegistry = runnerRegistry
    }

    public func readActiveSessions() throws -> [LiveSession] { try loadSessions() }

    public func loadActiveSessions() -> [LiveSession] {
        (try? loadSessions()) ?? []
    }

    public func sessionsModificationToken() -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: sessionsFileURL.path) else {
            return nil
        }
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        return "\(mtime):\(size)"
    }

    package func loadSessions() throws -> [LiveSession] {
        try sessionsLock.withLock { _ in
            try withFileLock(exclusive: false) { try loadSessionsUnlocked() }
        }
    }

    public static let writerLockRefusalMessage =
        "Refused direct live-sessions.json write while faberd holds writer.lock; SQLiteLedger is the sole session source of truth."

    public static func isWriterLockRefusal(_ error: any Error) -> Bool {
        if let runtimeError = error as? LiveRuntimeError,
           case .ioFailed(let message) = runtimeError {
            return message == writerLockRefusalMessage
        }
        return (error as? LocalizedError)?.errorDescription == writerLockRefusalMessage
            || error.localizedDescription == writerLockRefusalMessage
    }

    public static func writerLockURLs(for sessionsFileURL: URL) -> [URL] {
        let stdSessions = sessionsFileURL.standardizedFileURL
        var urls = [
            stdSessions.deletingLastPathComponent()
                .appendingPathComponent("faber.db.writer.lock", isDirectory: false)
                .standardizedFileURL
        ]
        // Also check the active profile's canonical state/faber.db.writer.lock when
        // FABER_LIVE_SESSIONS_PATH relocates the shared session file away from state/.
        let env = FaberEnvironment.current
        if stdSessions == env.liveSessionsURL.standardizedFileURL {
            let canonical = FaberProcessLeases.writerLockURL(forDataRoot: env.dataDir)
            if !urls.contains(canonical) {
                urls.append(canonical)
            }
        }
        return urls
    }

    public static func isWriterLockHeld(sessionsFileURL: URL) -> Bool {
        writerLockURLs(for: sessionsFileURL).contains {
            FaberProcessLeases.isLeaseHeldByOtherProcess(at: $0)
        }
    }

    public func ensureDirectWriteAllowed() throws {
        if Self.isWriterLockHeld(sessionsFileURL: sessionsFileURL) {
            throw LiveRuntimeError.ioFailed(Self.writerLockRefusalMessage)
        }
    }

    package func mutateSessions(_ transform: ([LiveSession]) throws -> [LiveSession]) throws {
        try ensureDirectWriteAllowed()
        try sessionsLock.withLock { _ in
            try withFileLock(exclusive: true) {
                // Re-check inside the exclusive file lock to close the TOCTOU race with faberd startup.
                try ensureDirectWriteAllowed()
                let updated = try transform(loadSessionsUnlocked())
                try saveSessionsUnlocked(updated)
            }
        }
    }

    /// Merges field-level updates into a persisted session strictly by `sessionId` so concurrent
    /// `start()` calls, `posture` / `navigate` updates, and `stop()` calls never clobber
    /// or resurrect each other. Insertion is permitted only for newly synthesized sessions.
    package func updateExistingSession(
        sessionId: String,
        platform: LivePlatform,
        synthesizedFallback: LiveSession,
        allowInsert: Bool = false,
        merge: (LiveSession) -> LiveSession
    ) throws {
        try mutateSessions { current in
            let idx = current.firstIndex { $0.sessionId == sessionId && $0.platform == platform }
            let effect = faber_session_update_v1(idx != nil, current.contains { $0.sessionId == sessionId }, allowInsert)
            if effect == 1, let idx {
                var next = current
                next[idx] = merge(current[idx])
                return next
            }
            if effect == 2 {
                return current + [merge(synthesizedFallback)]
            }
            return current
        }
    }

    /// Replace the exact driver registration we verified before checkpointing.
    /// Never revive a session removed or rebound while the hypervisor was busy.
    package func recordCheckpoint(_ live: LiveSession, suspended: Bool, pid: pid_t? = nil) throws {
        try mutateSessions { current in
            guard let index = current.firstIndex(of: live) else {
                throw LiveRuntimeError.sessionNotFound(platform: live.platform)
            }
            var metadata = live.metadata
            if let pid { metadata["vmPID"] = String(pid) }
            var next = current
            next[index] = LiveSession(
                sessionId: live.sessionId, platform: live.platform, device: live.device,
                posture: live.posture, host: live.host, status: suspended ? "suspended" : "running",
                startedAt: live.startedAt, metadata: metadata
            )
            return next
        }
    }

    /// The daemon also calls this after the VM owner has verified shutdown.
    /// At that point the in-guest adapter is no longer reachable.
    package func forgetStoppedSession(platform: LivePlatform, sessionId: String) throws {
        try mutateSessions { current in
            current.filter { $0.platform != platform || $0.sessionId != sessionId }
        }
    }

    /// An acknowledgement for a previous registration cannot remove a replacement.
    package func forgetStoppedSession(_ expected: LiveSession) throws {
        try mutateSessions { current in
            guard let i = current.firstIndex(of: expected) else {
                throw LiveRuntimeError.sessionNotFound(platform: expected.platform)
            }
            var next = current
            next.remove(at: i)
            return next
        }
    }

    /// Older adapters can omit the id. Always pin subsequent flow actions to the
    /// selected session and reject a receipt that explicitly identifies a peer.
    package func checkedReceipt(
        _ receipt: LiveActionReceipt,
        for session: LiveSession,
        prefixCommands: [String] = []
    ) throws -> LiveActionReceipt {
        guard faber_session_owner_v1(receipt.platform == session.platform, receipt.sessionId != nil, receipt.sessionId == session.sessionId) else {
            throw LiveRuntimeError.invalidInput("Adapter acknowledged a different session.")
        }
        return LiveActionReceipt(
            ok: receipt.ok, platform: receipt.platform, sessionId: session.sessionId,
            action: receipt.action, detail: receipt.detail,
            commands: prefixCommands + receipt.commands, artifactPath: receipt.artifactPath
        )
    }

    /// An explicit id is never a hint. In particular, a stale id must never target a peer.
    package func selectedSession(
        in sessions: [LiveSession],
        platform: LivePlatform,
        sessionId: String?,
        host: String?,
        device: String? = nil
    ) throws -> LiveSession? {
        let requestedHost = try Self.normalizedExplicitHost(host)
        let requestedDevice = try Self.normalizedOptional(device).map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let matches = sessions.filter { session in
            AdapterWorkflow.sessionMatch(platform: session.platform == platform,
                identity: sessionId == nil || session.sessionId == sessionId,
                host: requestedHost == nil || session.host == requestedHost,
                device: requestedDevice == nil || session.device == requestedDevice)
        }
        let selection = faber_session_select_v1(matches.count, sessionId != nil,
                                                sessions.contains { $0.platform == platform })
        if selection == 3 {
            throw LiveRuntimeError.invalidInput("Multiple active \(platform.rawValue) sessions. Specify a session id.")
        }
        if selection == 2 {
            throw LiveRuntimeError.sessionNotFound(platform: platform)
        }
        return matches.first
    }

    package func effectiveSession(
        for platform: LivePlatform,
        sessionId: String? = nil,
        host: String?,
        device: String?,
        port: Int? = nil,
        proxyJump: String? = nil,
        allowHostWindow: Bool = false
    ) throws -> (session: LiveSession, isNewlySynthesized: Bool) {
        let existing = try selectedSession(
            in: loadSessions(), platform: platform, sessionId: sessionId, host: host, device: device
        )
        let resolvedHost: String = try {
            let source = faber_session_precedence_v1(Self.normalizedOptional(host) != nil, existing?.host.isEmpty == false)
            if source == 1, let host {
                return try runnerRegistry.resolvedHost(for: platform, explicitHost: host) ?? "local"
            }
            if source == 2, let existingHost = existing?.host {
                return existingHost
            }
            return try runnerRegistry.resolvedHost(for: platform, explicitHost: nil) ?? "local"
        }()
        let resolvedDevice: String? = try {
            let source = faber_session_precedence_v1(Self.normalizedOptional(device) != nil, existing?.device?.isEmpty == false)
            if source == 1, let device {
                return try RuntimeInputSanitizer.validateDeviceIdentifier(device)
            }
            if source == 2, let existingDevice = existing?.device {
                return existingDevice
            }
            return try runnerRegistry.resolvedDevice(for: platform, explicitDevice: nil)
        }()

        if let existing, existing.metadata["sshUser"] != nil {
            _ = try existing.windowsToolHost(resolvedHost, port: port ?? existing.metadata["port"].flatMap(Int.init),
                                             proxyJump: proxyJump)
        }
        var meta = existing?.metadata ?? [:]
        let prevAllowHost = existing?.metadata["allowHostWindow"] == "1"
        let nextAllowHost = SessionAuthorityKernel.nextSessionAllowHost(
            prevMetaAllowHost: prevAllowHost,
            reqExplicitHostConsent: allowHostWindow
        )
        let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
            opMutates: false,
            targetKind: nextAllowHost ? .hostBound : (resolvedHost == "local" ? .guest : .remote),
            sessionMetaAllowHost: prevAllowHost,
            reqExplicitHostConsent: allowHostWindow
        )
        if nextAllowHost && hostDecision == .host {
            meta["allowHostWindow"] = "1"
        } else {
            // Host-window consent is strictly per-request (T2-3 op:0/op:1); never persist or inherit sticky privilege.
            meta.removeValue(forKey: "allowHostWindow")
        }
        if let port {
            guard faber_session_limit_v1(true, Int64(port)) else {
                throw LiveRuntimeError.invalidInput("Invalid SSH port '\(port)': expected 1...65535.")
            }
            meta["port"] = "\(port)"
        }
        if let proxyJump, !proxyJump.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            meta["proxyJump"] = try RuntimeInputSanitizer.validateRemoteHost(proxyJump)
        }

        let session = LiveSession(
            sessionId: existing?.sessionId ?? "\(platform.rawValue)-ephemeral-\(UUID().uuidString.prefix(8).lowercased())",
            platform: platform,
            device: resolvedDevice,
            posture: existing?.posture,
            host: resolvedHost,
            status: existing?.status ?? "ephemeral",
            startedAt: existing?.startedAt ?? ISO8601DateFormatter().string(from: Date()),
            metadata: meta
        )
        return (session, existing == nil)
    }

    // MARK: - Workspace Sync

    package func openWorkspace(
        repoURL: URL,
        webBaseURL: String? = nil,
        bundleId: String? = nil,
        routeId: String? = nil,
        theme: LiveTheme? = nil,
        fixture: String? = nil,
        posture: DevicePosture? = nil,
        host: String? = nil,
        platforms: [LivePlatform]? = nil,
        allowHostWindow: Bool = false,
        source: String = "cli",
        liveWallStateStore: LiveWallStateStore
    ) throws -> LiveOpenWorkspaceReceipt {
        let location = LiveWallPolicy.location(repoURL)
        let resolvedRepoURL = location.root
        let manifestURL = location.source ?? RouteManifest.manifestURL(inRepo: location.root)

        do {
            let manifest = try RouteManifest.load(from: manifestURL)
            let resolvedRoute: RouteDefinition? = try {
                if let routeId = Self.normalizedOptional(routeId) {
                    guard let match = manifest.route(id: routeId) else { throw LiveRuntimeError.routeNotFound(routeId) }
                    return match
                }
                return manifest.routes.first
            }()
            let resolvedBaseURL = RouteManifest.normalizedWebBaseURL(webBaseURL) ?? manifest.effectiveDefaultWebBaseURL
            let resolvedBundleId = try Self.normalizedBundleId(bundleId) ?? manifest.effectiveDefaultMacOSBundleID
            let resolvedHostValue = try Self.normalizedExplicitHost(host)

            let existing = try liveWallStateStore.readIfPresent()
            let isSameRepo = existing?.matchesManifest(root: resolvedRepoURL, source: manifestURL) == true
            let routePlatforms = resolvedRoute?.platforms ?? manifest.routes.flatMap(\.platforms)
            let sourcePlan = faber_session_workspace_v1(false, platforms?.isEmpty == false,
                                                         !routePlatforms.isEmpty, isSameRepo)
            var seen = Set<LivePlatform>()
            let finalPlatforms: [LivePlatform] = switch sourcePlan {
            case 1: platforms ?? []
            case 2: routePlatforms.filter { seen.insert($0).inserted }
            default: LivePlatform.allCases
            }
            let writePlan = faber_session_workspace_v1(source == "studio", false, false, isSameRepo)
            var finalBaseURL = resolvedBaseURL ?? (isSameRepo ? existing?.webBaseURL : nil)
            var finalBundleId = resolvedBundleId ?? (isSameRepo ? existing?.targetBundleId : nil)
            if writePlan != 0 {
                let nextWallAllowHost = SessionAuthorityKernel.nextSessionAllowHost(
                    prevMetaAllowHost: existing?.allowHostWindow == true,
                    reqExplicitHostConsent: allowHostWindow
                )
                let wallUpdated = (try? liveWallStateStore.update { state in
                    let same = state.matchesManifest(root: resolvedRepoURL, source: manifestURL)
                    finalBaseURL = resolvedBaseURL ?? (same ? state.webBaseURL : nil)
                    finalBundleId = resolvedBundleId ?? (same ? state.targetBundleId : nil)
                    state.repoPath = resolvedRepoURL.path
                    state.manifestPath = manifestURL.path
                    state.selectedRouteId = resolvedRoute?.id
                    state.selectedFlowId = manifest.flows.first?.id
                    if let theme { state.appearance = theme }
                    if let fixture = Self.normalizedOptional(fixture) { state.fixture = fixture }
                    if let posture { state.posture = posture }
                    state.webBaseURL = finalBaseURL
                    state.targetBundleId = finalBundleId
                    if !same { state.remoteHost = nil }
                    state.allowHostWindow = nextWallAllowHost
                    if let resolvedHostValue { state.remoteHost = resolvedHostValue == "local" ? "" : resolvedHostValue }
                    state.activePlatforms = finalPlatforms
                    state.clearBannerErrorIfMatching(platform: nil)
                    state.lastActionMessage = "Opened workspace '\(manifest.app)' (\(manifest.routes.count) routes)"
                }) != nil
                // T2-3 op:5: wall JSON projection failure never rolls back an already-resolved workspace state.
                let projState = SessionAuthorityKernel.wallProjCommitState(
                    dbCommitted: true,
                    dbNextState: 3,
                    wallProjOk: wallUpdated
                )
                if projState == 0 {
                    throw LiveRuntimeError.ioFailed("Workspace projection state rejected by T2-3 authority kernel.")
                }
            }

            return LiveOpenWorkspaceReceipt(
                ok: true, repoPath: resolvedRepoURL.path, manifestPath: manifestURL.path, app: manifest.app,
                stateFilePath: liveWallStateStore.fileURL.path, selectedRouteId: resolvedRoute?.id,
                webBaseURL: finalBaseURL, targetBundleId: finalBundleId, platforms: finalPlatforms
            )
        } catch {
            if source != "studio" {
                _ = try? liveWallStateStore.update { state in
                    state.recordError(
                        platform: nil, source: source, action: "open",
                        message: error.localizedDescription, updateFrameError: false
                    )
                }
            }
            throw error
        }
    }

    // MARK: - Shared Normalization Helpers

    package static func normalizedOptional(_ raw: String?) -> String? {
        LiveWallPolicy.setting(raw)
    }

    package static func normalizedExplicitHost(_ raw: String?) throws -> String? {
        guard let trimmed = normalizedOptional(raw) else { return nil }
        if trimmed == "local" { return "local" }
        return try SSHConnectionSpec.parse(trimmed).canonicalHostString
    }

    package static func normalizedBundleId(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try RuntimeInputSanitizer.validateBundleIdentifier(trimmed)
    }

    package static func validatedSettleMs(_ raw: Int?) throws -> Int {
        guard let raw else { return 0 }
        guard faber_session_limit_v1(false, Int64(raw)) else {
            throw LiveRuntimeError.invalidInput("Invalid --settle-ms '\(raw)': expected an integer in 0...30000.")
        }
        return raw
    }

    package static func sessionWithBundleId(_ session: LiveSession, bundleId: String?) -> LiveSession {
        guard let bundleId else { return session }
        var meta = session.metadata
        meta["bundleId"] = bundleId
        return LiveSession(
            sessionId: session.sessionId,
            platform: session.platform,
            device: session.device,
            posture: session.posture,
            host: session.host,
            status: session.status,
            startedAt: session.startedAt,
            metadata: meta
        )
    }

    // MARK: - File Locking & IO

    private var atomicStore: AtomicLockedJSONStore<[LiveSession]> {
        AtomicLockedJSONStore<[LiveSession]>(
            fileURL: sessionsFileURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: false
        )
    }

    private func loadSessionsUnlocked() throws -> [LiveSession] {
        do {
            return try atomicStore.readUnlocked() ?? []
        } catch {
            throw LiveRuntimeError.ioFailed("Could not read the live session registry. Existing sessions were left intact.")
        }
    }

    private func saveSessionsUnlocked(_ sessions: [LiveSession]) throws {
        do {
            try atomicStore.writeUnlocked(sessions)
        } catch {
            throw LiveRuntimeError.ioFailed("Could not save the live session registry: \(error.localizedDescription)")
        }
    }

    private func withFileLock<T>(exclusive: Bool, _ body: () throws -> T) throws -> T {
        do {
            return try atomicStore.withLock(exclusive: exclusive, body)
        } catch let err as LiveRuntimeError {
            throw err
        } catch {
            throw LiveRuntimeError.ioFailed("Could not lock the live session registry: \(error.localizedDescription)")
        }
    }
}
