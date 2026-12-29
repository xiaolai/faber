import FaberRust
import FaberProtocol
import Foundation
import Synchronization

/// Resolution result when decoding a `NativeSceneExpectation` from `LiveSession.metadata`.
public enum NativeSceneExpectationResolution: Equatable, Sendable {
    case absent
    case valid(NativeSceneExpectation)
    case malformed(String)
}

/// Native inspect/act transport. All three guests use screen coordinates, so
/// observation must never use the legacy app-window crops or re-open a route
/// while trying to capture it. These one-shot images are sampled previews.
public struct DesktopObservationDriver: NativeObservationDriver {
    public static let canonicalExportSheetSceneID = "icon-studio.export-sheet"
    public static let canonicalExportFixtureAppName = "Faber Export Fixture"
    public static let acceptedExportSheetSceneIDs: Set<String> = [
        canonicalExportSheetSceneID,
        "studio.export-sheet",
        "export-sheet",
    ]
    public static let acceptedFixtureAppearances: Set<String> = [
        "default-light",
        "light",
        "dark",
        "clear",
        "tinted",
    ]

    private final class DPICache: Sendable {
        struct Entry: Sendable {
            let endpointKey: String
            let scale: Double
        }
        private let entries = Mutex<[String: Entry]>([:])

        func get(sessionId: String, endpointKey: String) -> Double? {
            entries.withLock { map in
                guard let entry = map[sessionId], entry.endpointKey == endpointKey else { return nil }
                return entry.scale
            }
        }

        func set(sessionId: String, endpointKey: String, scale: Double) {
            entries.withLock { $0[sessionId] = Entry(endpointKey: endpointKey, scale: scale) }
        }

        func invalidate(sessionId: String) {
            _ = entries.withLock { $0.removeValue(forKey: sessionId) }
        }
    }

    private let executor: any RuntimeCommandExecutor
    private let dpiCache = DPICache()
    private let macOSWarmPool: MacOSGuestDaemonPool
    private let windowsWarmPool: WindowsAgentPipePool

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        macOSWarmPool: MacOSGuestDaemonPool = .shared,
        windowsWarmPool: WindowsAgentPipePool = .shared
    ) {
        self.executor = executor
        self.macOSWarmPool = macOSWarmPool
        self.windowsWarmPool = windowsWarmPool
    }

    public func close(_ session: LiveSession) {
        dpiCache.invalidate(sessionId: session.sessionId)
    }

    public func invalidateMetadata(sessionId: String) {
        dpiCache.invalidate(sessionId: sessionId)
    }

    public func frame(_ session: LiveSession) throws -> NativeFrame {
        try frame(session, allowWindowFallback: true)
    }

    /// Remote screencapture may return a bundle window or Retina pixels without
    /// a display origin. Only the guest helper guarantees display coordinates.
    package func frame(_ session: LiveSession, allowWindowFallback: Bool) throws -> NativeFrame {
        let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
        guard meta.observationDriver == .desktop else { throw unsupported(session) }
        let command: RuntimeCommandSpec
        let scale: Double
        switch session.platform {
        case .macos:
            if let warmPNG = tryMacOSWarmCapture(session) {
                return NativeFrame(png: warmPNG, scale: 1, captureKind: .sampledPreview)
            }
            let macCommand = try mac(session, ["capture", "--backend", "screencapturekit", "--output", "-"])
            if remoteHost(session) != nil {
                let png: Data
                if let guestOutput = try? run(macCommand),
                   guestOutput.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
                    png = guestOutput
                } else {
                    guard allowWindowFallback else {
                        throw LiveRuntimeError.ioFailed("Direct input requires a full-display frame from the macOS guest helper.")
                    }
                    let tempURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent("faber-remote-macos-frame-\(UUID().uuidString).png")
                    defer { try? FileManager.default.removeItem(at: tempURL) }
                    _ = try MacOSLiveAdapter(executor: executor).capture(outputPath: tempURL.path, session: session)
                    png = try Data(contentsOf: tempURL)
                }
                guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                    throw LiveRuntimeError.ioFailed("Desktop guest did not return a PNG frame.")
                }
                return NativeFrame(png: png, scale: 1, captureKind: .sampledPreview)
            }
            command = macCommand
            scale = 1 // The guest explicitly sizes the stream to display points.
        case .linux:
            if let host = remoteHost(session), LinuxLiveAdapter.isBareMetalSSH(metadata: session.metadata) {
                command = try LinuxLiveAdapter().buildBareMetalCaptureCommand(
                    waylandDisplay: session.metadata["waylandDisplay"],
                    host: host,
                    logicalSize: true
                )
            } else {
                command = try LinuxLiveAdapter().buildHeadlessCaptureCommand(
                    instance: lima(session), waylandDisplay: session.metadata["waylandDisplay"],
                    host: remoteHost(session), logicalSize: true)
            }
            scale = 1 // grim -s 1 matches AT-SPI layout coordinates.
        case .windows:
            if let warmPNG = tryWindowsWarmCapture(session) {
                let target = try windows(session)
                let winScale = try dpi(target, session: session)
                return NativeFrame(png: warmPNG, scale: winScale, captureKind: .sampledPreview)
            }
            let target = try windows(session)
            scale = try dpi(target, session: session)
            command = try WindowsLiveAdapter().buildCaptureCommand(
                host: target.host, port: target.port, proxyJump: target.proxyJump)
        default: throw unsupported(session)
        }
        let output: Data
        do {
            output = try run(command, operation: "capture")
        } catch {
            dpiCache.invalidate(sessionId: session.sessionId)
            throw error
        }
        let png = session.platform == .windows ? try WindowsLiveAdapter.decodeCapturedPNG(output) : output
        guard png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw LiveRuntimeError.ioFailed("Desktop guest did not return a PNG frame.")
        }
        return NativeFrame(png: png, scale: scale, captureKind: .sampledPreview)
    }

    public func tree(_ session: LiveSession) throws -> [RawAccessibilityNode] {
        let root: LiveAXNode
        let scale: Double
        let process = session.metadata["process"] ?? session.metadata["bundleId"]
        let title = session.metadata["windowTitle"]
        switch session.platform {
        case .macos:
            if let warmTree = tryMacOSWarmTree(session, maxDepth: 16) {
                root = warmTree
                scale = 1
                break
            }
            let command = try mac(session, ["ax-tree", "--max-depth", "16"] + bundleArguments(session))
            if remoteHost(session) != nil {
                if let guestOutput = try? run(command),
                   let parsed = try? MacOSLiveAdapter.parseAXTreeJSON(guestOutput, maxDepth: 16) {
                    root = parsed
                } else {
                    let receipt = try MacOSLiveAdapter(executor: executor).axTree(
                        bundleId: session.metadata["bundleId"],
                        title: title,
                        maxDepth: 16,
                        session: session
                    )
                    root = receipt.tree
                }
            } else {
                root = try MacOSLiveAdapter.parseAXTreeJSON(run(command, operation: "ax-tree"), maxDepth: 16)
            }
            scale = 1
        case .linux:
            let command: RuntimeCommandSpec
            if let host = remoteHost(session), LinuxLiveAdapter.isBareMetalSSH(metadata: session.metadata) {
                command = try LinuxLiveAdapter().buildBareMetalAXTreeCommand(
                    process: process, title: title, maxDepth: 16, host: host
                )
            } else {
                command = try LinuxLiveAdapter().buildAXTreeCommand(
                    instance: lima(session), process: process, title: title, maxDepth: 16, host: remoteHost(session))
            }
            root = try LinuxLiveAdapter.parseAXTreeJSON(run(command, operation: "ax-tree"), maxDepth: 16)
            scale = 1
            // The guest synthesizes a desktop container in multi-app mode.
            // Its bounds are not measured and must never acquire an @e ref.
            let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
            if root.automationId == meta.syntheticRootAutomationId, root.controlType == "desktop" {
                return root.children.map { node($0, scale: scale, fontCJKVerified: root.fontCJKVerified) }
            }
        case .windows:
            if let warmTree = tryWindowsWarmTree(session, process: process, title: title, maxDepth: 16) {
                let target = try windows(session)
                scale = try dpi(target, session: session)
                root = warmTree
                break
            }
            let target = try windows(session)
            scale = try dpi(target, session: session)
            let command = try WindowsLiveAdapter().buildAXTreeCommand(
                process: process, title: title, maxDepth: 16,
                host: target.host, port: target.port, proxyJump: target.proxyJump)
            do {
                root = try WindowsLiveAdapter.parseAXTreeJSON(run(command, operation: "ax-tree"))
            } catch {
                dpiCache.invalidate(sessionId: session.sessionId)
                throw error
            }
        default: throw unsupported(session)
        }
        return [node(root, scale: scale)]
    }

    public func logs(_ session: LiveSession) throws -> [WebConsoleLine] {
        let command: RuntimeCommandSpec
        switch session.platform {
        case .macos:
            command = try mac(session, ["logs"] + bundleArguments(session))
        case .linux:
            if let host = remoteHost(session), LinuxLiveAdapter.isBareMetalSSH(metadata: session.metadata) {
                command = try LinuxLiveAdapter().buildBareMetalLogsCommand(host: host)
            } else {
                let journal = try RuntimeCommandSpec(executable: "limactl", arguments: [
                    "shell", lima(session), "--", "journalctl", "--user", "--no-pager", "--no-hostname",
                    "--output=short-iso-precise", "--lines=2000", "--quiet"
                ])
                command = try SSHCommandBuilder.wrap(journal, host: remoteHost(session))
            }
        case .windows:
            let target = try windows(session)
            command = try WindowsLiveAdapter().buildAgentCommand(
                args: ["logs"], host: target.host, port: target.port, proxyJump: target.proxyJump)
        default: throw unsupported(session)
        }
        let text = String(decoding: try run(command, operation: "logs"), as: UTF8.self)
        let redactor = SecretRedactor()
        return text.split(whereSeparator: \.isNewline).suffix(2_000).map {
            WebConsoleLine(level: "info", message: redactor.logField(String($0)))
        }
    }

    public func send(_ action: LiveInputAction, session: LiveSession) throws {
        let meta = PlatformCapabilityMetadata.descriptor(for: session.platform)
        guard meta.observationDriver == .desktop else { throw unsupported(session) }
        let mappedAction = meta.resolvedBackKey(for: action)
        let command: RuntimeCommandSpec
        switch session.platform {
        case .macos:
            if try tryMacOSWarmSend(action, session: session) {
                return
            }
            let payload = try macInput(action)
            command = try mac(session, ["input", payload] + bundleArguments(session))
            if let host = remoteHost(session) {
                let output: RuntimeCommandOutput
                do {
                    output = try executor.execute(command.redactingFailures(as: "desktop guest command"))
                } catch let cancellation as CancellationError {
                    throw cancellation
                } catch {
                    dpiCache.invalidate(sessionId: session.sessionId)
                    throw LiveRuntimeError.ioFailed("Could not execute desktop guest input command. Check the guest connection and agent.")
                }
                if output.exitCode == 127 || output.exitCode == 126 {
                    // Guest helper is missing or non-executable (zero dispatch guaranteed);
                    // fall back cleanly to a single remote MacOSLiveAdapter input invocation,
                    // preserving foreground bundle isolation when bundleId is specified.
                    let localClick = try MacOSLiveAdapter(executor: executor).buildInputCommand(
                        action: scaled(mappedAction, by: 1),
                        host: nil
                    )
                    let fallback: RuntimeCommandSpec
                    if let rawBundle = session.metadata["bundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !rawBundle.isEmpty {
                        let safeBundle = try RuntimeInputSanitizer.validateBundleIdentifier(rawBundle)
                        let cliclickCmd = ([localClick.executable] + localClick.arguments)
                            .map(SSHCommandBuilder.shellQuote)
                            .joined(separator: " ")
                        let needle = SSHCommandBuilder.shellQuote("bundleID=\"\(safeBundle)\"")
                        var boundsCheck = ""
                        let pointsToVerify: [(Double, Double)]
                        switch try scaled(mappedAction, by: 1) {
                        case .tap(let tx?, let ty?, _):
                            pointsToVerify = [(tx, ty)]
                        case .swipe(let x1, let y1, let x2, let y2, _):
                            pointsToVerify = [(x1, y1), (x2, y2)]
                        default:
                            pointsToVerify = []
                        }
                        if !pointsToVerify.isEmpty {
                            let pointPairs = pointsToVerify.map { "\($0.0),\($0.1)" }.joined(separator: ";")
                            let swiftBoundsCheck = """
                            import AppKit
                            import CoreGraphics
                            import Foundation
                            let bid = ProcessInfo.processInfo.environment["FABER_TARGET_BUNDLE_ID"] ?? ""
                            let rawPts = (ProcessInfo.processInfo.environment["FABER_TAP_POINTS"] ?? "").split(separator: ";")
                            let pts = rawPts.compactMap { part -> CGPoint? in
                                let xy = part.split(separator: ",")
                                guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else { return nil }
                                return CGPoint(x: x, y: y)
                            }
                            let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: bid).map(\\.processIdentifier))
                            guard !pts.isEmpty,
                                  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
                                  let topWin = list.first(where: { ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0 }),
                                  let topPID = (topWin[kCGWindowOwnerPID as String] as? NSNumber).map({ pid_t($0.int32Value) }),
                                  pids.contains(topPID),
                                  let b = topWin[kCGWindowBounds as String] as? [String: NSNumber],
                                  let x = b["X"]?.doubleValue, let y = b["Y"]?.doubleValue,
                                  let w = b["Width"]?.doubleValue, let h = b["Height"]?.doubleValue,
                                  w > 10, h > 10 else { exit(76) }
                            let rect = CGRect(x: x, y: y, width: w, height: h)
                            exit(pts.allSatisfy { rect.contains($0) } ? 0 : 76)
                            """
                            boundsCheck = "FABER_TARGET_BUNDLE_ID=\(SSHCommandBuilder.shellQuote(safeBundle)) FABER_TAP_POINTS=\(SSHCommandBuilder.shellQuote(pointPairs)) /usr/bin/swift -e \(SSHCommandBuilder.shellQuote(swiftBoundsCheck)) || exit 76; "
                        }
                        let guardScript = "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; "
                            + "front=\"$(/usr/bin/lsappinfo front 2>/dev/null)\" || exit 75; "
                            + "bid_line=\"$(/usr/bin/lsappinfo info -only bundleid \"$front\" 2>/dev/null)\" || exit 75; "
                            + "case \"$bid_line\" in *\(needle)*) ;; *) echo 'foreground_mismatch' >&2; exit 75 ;; esac; "
                            + boundsCheck
                            + "exec \(cliclickCmd)"
                        fallback = try SSHCommandBuilder.wrap(
                            RuntimeCommandSpec(executable: "/bin/sh", arguments: ["-c", guardScript]),
                            host: host
                        )
                    } else {
                        let cliclickCmd = ([localClick.executable] + localClick.arguments)
                            .map(SSHCommandBuilder.shellQuote)
                            .joined(separator: " ")
                        fallback = try SSHCommandBuilder.wrap(
                            RuntimeCommandSpec(
                                executable: "/bin/sh",
                                arguments: ["-c", "export PATH=\"/opt/homebrew/bin:/usr/local/bin:$PATH\"; exec \(cliclickCmd)"]
                            ),
                            host: host
                        )
                    }
                    let fbOutput: RuntimeCommandOutput
                    do {
                        fbOutput = try executor.execute(fallback.redactingFailures(as: "desktop guest command"))
                    } catch let cancellation as CancellationError {
                        throw cancellation
                    } catch {
                        dpiCache.invalidate(sessionId: session.sessionId)
                        throw LiveRuntimeError.ioFailed("Could not execute macOS remote input fallback. Check cliclick and permissions.")
                    }
                    guard fbOutput.exitCode == 0 else {
                        dpiCache.invalidate(sessionId: session.sessionId)
                        if fbOutput.exitCode == 75 {
                            throw LiveRuntimeError.ioFailed("macOS remote input fallback refused: foreground app did not match target bundle.")
                        }
                        if fbOutput.exitCode == 76 {
                            throw LiveRuntimeError.ioFailed("macOS remote input fallback refused: tap coordinates fall outside target app window.")
                        }
                        throw LiveRuntimeError.ioFailed("macOS remote input fallback failed (exit \(fbOutput.exitCode)). Check cliclick and permissions.")
                    }
                    return
                }
                guard output.exitCode == 0 else {
                    dpiCache.invalidate(sessionId: session.sessionId)
                    throw LiveRuntimeError.ioFailed("Desktop guest command failed [input] (exit \(output.exitCode)). Check its agent and permissions.")
                }
                guard String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "ok" else {
                    throw LiveRuntimeError.ioFailed("No input acknowledgement from the macOS guest. Check the installed helper.")
                }
                return
            }
        case .linux:
            if let host = remoteHost(session), LinuxLiveAdapter.isBareMetalSSH(metadata: session.metadata) {
                command = try LinuxLiveAdapter().buildBareMetalInputCommand(
                    action: scaled(mappedAction, by: 1), host: host
                )
            } else {
                command = try LinuxLiveAdapter().buildInputCommand(
                    instance: lima(session), action: scaled(mappedAction, by: 1), host: remoteHost(session))
            }
        case .windows:
            if try tryWindowsWarmSend(mappedAction, session: session) {
                return
            }
            let target = try windows(session)
            let scale: Double
            switch mappedAction {
            case .tap, .swipe: scale = try dpi(target, session: session)
            case .posture:
                dpiCache.invalidate(sessionId: session.sessionId)
                scale = 1
            default: scale = 1
            }
            command = try WindowsLiveAdapter().buildInputCommand(
                action: scaled(mappedAction, by: scale), process: session.metadata["process"] ?? session.metadata["bundleId"],
                host: target.host, port: target.port, proxyJump: target.proxyJump)
        default: throw unsupported(session)
        }
        let result: Data
        do {
            result = try run(command, includeRedactedStderr: false, operation: "input")
        } catch {
            dpiCache.invalidate(sessionId: session.sessionId)
            throw error
        }
        if session.platform == .macos, String(decoding: result, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) != "ok" {
            throw LiveRuntimeError.ioFailed("No input acknowledgement from the macOS guest. Check the installed helper.")
        }
    }

    public func observedEvidence(_ session: LiveSession) throws -> NativeObservationMetadata? {
        try observedEvidence(session, normalizedNodes: nil)
    }

    /// Queries the isolated macOS guest helper for process/window identity and combines it with
    /// independently observed AX route/fixture markers (never copying dispatched session metadata).
    /// Enabled by default on macOS observation sessions unless explicitly disabled (`observeIdentity == "0"`).
    public func observedEvidence(
        _ session: LiveSession,
        normalizedNodes: [InspectNode]?
    ) throws -> NativeObservationMetadata? {
        guard faber_observe_identity_required_v1(session.platform == .macos, session.metadata["observeIdentity"] != "0",
            session.metadata["mode"] == "remote-host", session.metadata["enforceSceneEvidence"] == "1") else { return nil }
        let identity = try verifyIdentity(session)
        if let pid = session.metadata["expectedPID"], Int32(pid) != identity.pid {
            throw LiveRuntimeError.ioFailed("MISSING_EVIDENCE: guest PID changed during inspection.")
        }
        if let generation = session.metadata["expectedLaunchGeneration"], generation != identity.launchGeneration {
            throw LiveRuntimeError.ioFailed("MISSING_EVIDENCE: guest process restarted during inspection.")
        }
        let routeObserved = normalizedNodes.flatMap { AXNormalizer.extractObservedRoute(from: $0) }
        let fixtureObserved = normalizedNodes.flatMap { AXNormalizer.extractObservedFixture(from: $0) }

        let foregroundKnown = identity.foregroundWindowOwnerPID != nil && identity.foregroundWindowID != nil
        let isClear = faber_observe_foreground_v1(identity.isFrontmost, identity.foregroundWindowOwnerPID == identity.pid, foregroundKnown)
        let occluded = !isClear

        let pid = faber_observe_identity_pid_v1(identity.matchingPIDs.count > 1,
            identity.pid > 0 && !identity.matchingPIDs.isEmpty, identity.matchingPIDs == [identity.pid], false)
        let pidExact = pid == 0
        let pidReason: IncomparableReason? = pid == 1 ? .ambiguousPID : (pidExact ? nil : .unverifiedCleanLaunch)

        let launchGen = identity.launchGeneration.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLaunchGen = !launchGen.isEmpty
        let hasValidSHA = !identity.binarySHA256.utf8.contains(0) && faber_observe_text_v1(identity.binarySHA256, 4) == 1

        return NativeObservationMetadata(
            routeObserved: routeObserved,
            fixtureObserved: fixtureObserved,
            processIdentity: identity,
            occluded: occluded,
            helperProtocolVersion: identity.protocolVersion,
            fieldEvidence: [
                ObservedFieldEvidence(
                    field: "processPID",
                    requested: session.metadata["bundleId"],
                    observed: identity.pid > 0 ? "\(identity.pid)" : nil,
                    verified: pidExact,
                    reason: pidReason
                ),
                ObservedFieldEvidence(
                    field: "launchGeneration",
                    requested: "non-empty",
                    observed: hasLaunchGen ? launchGen : nil,
                    verified: hasLaunchGen,
                    reason: hasLaunchGen ? nil : .unverifiedCleanLaunch
                ),
                ObservedFieldEvidence(
                    field: "binarySHA256",
                    requested: "64-hex",
                    observed: hasValidSHA ? identity.binarySHA256 : nil,
                    verified: hasValidSHA,
                    reason: hasValidSHA ? nil : .unverifiedCleanLaunch
                ),
                ObservedFieldEvidence(
                    field: "occlusion",
                    requested: "unoccluded",
                    observed: foregroundKnown ? (isClear ? "clear" : "occluded") : nil,
                    verified: isClear,
                    reason: isClear ? nil : .occluded
                ),
            ]
        )
    }

    /// Queries the isolated macOS guest helper for strict process, binary SHA-256,
    /// launch generation, foreground window, and sheet ownership verification.
    public func verifyIdentity(
        _ session: LiveSession,
        expectedPID: Int32? = nil,
        expectedBinaryPath: String? = nil,
        expectedSHA256: String? = nil,
        expectedWindowTitle: String? = nil,
        requireSheet: Bool = false
    ) throws -> GuestProcessIdentity {
        guard session.platform == .macos else { throw unsupported(session) }
        var args = ["identity"] + (try bundleArguments(session))
        if let expectedPID { args += ["--expected-pid", "\(expectedPID)"] }
        if let expectedBinaryPath { args += ["--expected-binary-path", expectedBinaryPath] }
        if let expectedSHA256 { args += ["--expected-sha256", expectedSHA256] }
        if let expectedWindowTitle { args += ["--expected-window-title", expectedWindowTitle] }
        if requireSheet { args += ["--require-sheet", "true"] }
        let output = try executor.execute(try mac(session, args))
        return try MacOSLiveAdapter.parseIdentityJSON(output.stdout, exitCode: output.exitCode)
    }

    /// Builds canonical CLI launch arguments for a design scene/fixture launch, rejecting unknown
    /// scene IDs or appearance values explicitly rather than silently falling back.
    public static func canonicalDesignLaunchArguments(
        sceneID: String,
        fixtureAppName: String? = nil,
        fixtureAppearance: String? = nil
    ) throws -> [String] {
        let trimmedScene = sceneID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedScene.isEmpty, acceptedExportSheetSceneIDs.contains(trimmedScene.lowercased()) else {
            throw LiveRuntimeError.invalidInput(
                "Unknown design scene/fixture '\(sceneID)'. Expected '\(canonicalExportSheetSceneID)'."
            )
        }
        var result = ["--design-scene", canonicalExportSheetSceneID]
        let trimmedName = fixtureAppName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (trimmedName?.isEmpty == false) ? trimmedName! : canonicalExportFixtureAppName
        result += ["--design-fixture-app-name", resolvedName]
        if let rawAppearance = fixtureAppearance?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawAppearance.isEmpty {
            let normalized = rawAppearance.lowercased()
            guard acceptedFixtureAppearances.contains(normalized) else {
                throw LiveRuntimeError.invalidInput(
                    "Unknown design fixture appearance '\(rawAppearance)'."
                )
            }
            result += ["--design-fixture-appearance", normalized]
        }
        return result
    }

    /// Returns `true` when `metadata` enables mandatory native scene evidence enforcement.
    public static func isSceneEvidenceEnforced(metadata: [String: String]) -> Bool {
        let raw = metadata["enforceSceneEvidence"] ?? ""
        let mode = metadata["sceneEnforcement"] ?? ""
        return faber_observe_scene_enforce_v1(!raw.utf8.contains(0) && faber_observe_text_v1(raw, 2) == 1,
                                              !mode.utf8.contains(0) && faber_observe_text_v1(mode, 3) == 1)
    }

    /// Resolves a `NativeSceneExpectation` from `LiveSession.metadata`, distinguishing
    /// `.absent` from `.malformed` so mandatory enforcement never falls back to plain observation.
    public static func resolveSceneExpectation(metadata: [String: String]) -> NativeSceneExpectationResolution {
        if let rawJSON = metadata["sceneExpectation"] {
            let trimmed = rawJSON.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
                return .malformed("sceneExpectation is empty")
            }
            do {
                let decoded = try JSONDecoder().decode(NativeSceneExpectation.self, from: data)
                return .valid(decoded)
            } catch {
                return .malformed("invalid sceneExpectation JSON")
            }
        }

        let rawRoute = metadata["expectedRoute"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawFixture = metadata["expectedFixture"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPartialFlatFields = (rawRoute?.isEmpty == false) || (rawFixture?.isEmpty == false)
        guard let expectedRoute = rawRoute, !expectedRoute.isEmpty,
              let expectedFixture = rawFixture, !expectedFixture.isEmpty,
              let expectedBundleID = metadata["bundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedBundleID.isEmpty else {
            return hasPartialFlatFields
                ? .malformed("incomplete expectedRoute/expectedFixture/bundleId metadata")
                : .absent
        }

        let itemIDs = (metadata["expectedItemIDs"] ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let selectedIDs = Set(
            (metadata["expectedSelectedIDs"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        return .valid(NativeSceneExpectation(
            expectedRoute: expectedRoute,
            expectedFixture: expectedFixture,
            expectedBundleID: expectedBundleID,
            expectedBinaryPath: metadata["expectedBinaryPath"],
            expectedBinarySHA256: metadata["expectedBinarySHA256"],
            previousPID: metadata["previousPID"].flatMap(Int32.init),
            expectedWindowTitle: metadata["expectedWindowTitle"],
            requireSheet: metadata["requireSheet"] != "0",
            expectedViewport: nil,
            expectedItemIDs: itemIDs,
            expectedSelectedIDs: selectedIDs,
            minimumHelperProtocolVersion: metadata["minimumHelperProtocolVersion"].flatMap(Int.init) ?? 2
        ))
    }

    /// Checks the mandatory enforcement flag BEFORE decoding expectations.
    /// When enforcement is enabled and the expectation payload is missing or malformed,
    /// immediately throws `MISSING_EVIDENCE` (never falling back to plain observation).
    public static func requireMandatorySceneExpectation(metadata: [String: String]) throws -> NativeSceneExpectation? {
        let enforced = isSceneEvidenceEnforced(metadata: metadata)
        let resolution = resolveSceneExpectation(metadata: metadata)
        if enforced {
            switch resolution {
            case .valid(let expectation):
                return expectation
            case .absent:
                throw LiveRuntimeError.invalidInput(
                    "MISSING_EVIDENCE: Mandatory native scene enforcement is enabled, but scene expectation is missing."
                )
            case .malformed(let detail):
                throw LiveRuntimeError.invalidInput(
                    "MISSING_EVIDENCE: Mandatory native scene enforcement is enabled, but scene expectation is malformed (\(detail))."
                )
            }
        }
        if case .valid(let expectation) = resolution {
            return expectation
        }
        return nil
    }

    /// Performs a verified clean launch of a whitelisted app bundle inside the isolated macOS guest,
    /// refusing stale PIDs, dual PIDs, or binary digest mismatches, and forwarding canonical scene/fixture launch args.
    public func cleanLaunch(
        _ session: LiveSession,
        appPath: String,
        expectedSHA256: String? = nil,
        previousPID: Int32? = nil,
        sceneID: String? = nil,
        fixtureAppName: String? = nil,
        fixtureAppearance: String? = nil,
        launchArguments: [String] = []
    ) throws -> GuestProcessIdentity {
        guard session.platform == .macos else { throw unsupported(session) }
        var args = ["clean-launch"] + (try bundleArguments(session)) + ["--app-path", appPath]
        if let expectedSHA256 { args += ["--expected-sha256", expectedSHA256] }
        if let previousPID { args += ["--previous-pid", "\(previousPID)"] }

        let resolvedScene = sceneID
            ?? session.metadata["designScene"]
            ?? session.metadata["sceneID"]
            ?? session.metadata["designFixture"]
        let resolvedAppName = fixtureAppName
            ?? session.metadata["designFixtureAppName"]
            ?? session.metadata["syntheticAppName"]
        let resolvedAppearance = fixtureAppearance
            ?? session.metadata["designFixtureAppearance"]
            ?? session.metadata["appearance"]

        var forwardedArgs: [String] = []
        if let resolvedScene {
            forwardedArgs += try Self.canonicalDesignLaunchArguments(
                sceneID: resolvedScene,
                fixtureAppName: resolvedAppName,
                fixtureAppearance: resolvedAppearance
            )
        }
        forwardedArgs += launchArguments
        for launchArg in forwardedArgs {
            args += ["--launch-arg", launchArg]
        }

        let output = try executor.execute(try mac(session, args))
        return try MacOSLiveAdapter.parseIdentityJSON(output.stdout, exitCode: output.exitCode)
    }

    /// Cleanly terminates the target app inside the isolated macOS guest and verifies the old PID exited.
    public func cleanQuit(_ session: LiveSession, expectedPID: Int32? = nil) throws -> [Int32] {
        guard session.platform == .macos else { throw unsupported(session) }
        var args = ["clean-quit"] + (try bundleArguments(session))
        if let expectedPID { args += ["--expected-pid", "\(expectedPID)"] }
        if session.metadata["cleanQuitOnClose"] == "1" {
            guard let generation = session.metadata["expectedLaunchGeneration"], !generation.isEmpty,
                  expectedPID != nil else { throw LiveRuntimeError.invalidInput("Missing fixture launch identity.") }
            args += ["--launch-generation", generation]
        }
        let output = try executor.execute(try mac(session, args))
        return try MacOSLiveAdapter.parseCleanQuitJSON(output.stdout, exitCode: output.exitCode)
    }

    /// Guest failures must not echo input text, host addresses, or the encoded
    /// command back into daemon error receipts. Guest stderr is redacted and
    /// truncated so agent errors (e.g. PowerShell/UIAutomation failures) stay diagnosable.
    private func run(
        _ command: RuntimeCommandSpec,
        includeRedactedStderr: Bool = true,
        operation: String? = nil
    ) throws -> Data {
        let opTag = operation.map { " [\($0)]" } ?? ""
        let output: RuntimeCommandOutput
        do {
            output = try executor.execute(command.redactingFailures(as: "desktop guest command"))
        } catch let cancellation as CancellationError {
            throw cancellation
        } catch {
            let opPhrase = operation.map { " \($0)" } ?? ""
            throw LiveRuntimeError.ioFailed("Could not execute desktop guest\(opPhrase) command. Check the guest connection and agent.")
        }
        guard output.exitCode == 0 else {
            if includeRedactedStderr {
                let rawStderr = output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                let echoesCommand = !command.displayString.isEmpty && rawStderr.contains(command.displayString)
                if !echoesCommand {
                    let redacted = SecretRedactor().logField(rawStderr, maxBytes: 1024)
                    if !redacted.isEmpty {
                        throw LiveRuntimeError.ioFailed("Desktop guest command failed\(opTag) (exit \(output.exitCode)): \(redacted)")
                    }
                }
            }
            throw LiveRuntimeError.ioFailed("Desktop guest command failed\(opTag) (exit \(output.exitCode)). Check its agent and permissions.")
        }
        return output.stdout
    }

    private func mac(_ session: LiveSession, _ args: [String]) throws -> RuntimeCommandSpec {
        guard faber_observe_desktop_mac_v1(session.metadata["allowHostWindow"] == "1", session.metadata["mode"] == "local-window") else {
            throw LiveRuntimeError.invalidInput("Desktop inspection requires an isolated macOS guest.")
        }
        if let host = remoteHost(session) {
            // Explicit remote runner. Never resolve an empty host to local execution.
            let guest = RuntimeCommandSpec(executable: QualifiedDesktopDrivers.guestBinary, arguments: args)
            return try SSHCommandBuilder.wrap(guest, host: host)
        }
        let name = try RuntimeInputSanitizer.validateDeviceIdentifier(
            session.metadata["vmName"] ?? session.device ?? MacOSLiveAdapter.defaultVMName)
        return RuntimeCommandSpec(executable: "tart", arguments: ["exec", name, QualifiedDesktopDrivers.guestBinary] + args)
    }

    private func bundleArguments(_ session: LiveSession) throws -> [String] {
        guard let id = session.metadata["bundleId"] else { return [] }
        return ["--bundle-id", try RuntimeInputSanitizer.validateBundleIdentifier(id)]
    }

    private func remoteHost(_ session: LiveSession) -> String? {
        let host = session.host.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty || host == "local" ? nil : host
    }

    private func lima(_ session: LiveSession) throws -> String {
        try RuntimeInputSanitizer.validateDeviceIdentifier(
            session.device ?? session.metadata["instance"] ?? LinuxLiveAdapter.defaultInstanceName)
    }

    private func windows(_ session: LiveSession) throws -> SSHConnectionSpec {
        // WindowsLiveAdapter records the QEMU forwarded port as a real SSH
        // endpoint. Refuse its legacy "local" pwsh fallback on the user's Mac.
        guard let host = remoteHost(session) else {
            throw LiveRuntimeError.invalidInput("Windows inspection requires the guest agent over SSH.")
        }
        let port = session.metadata["port"].flatMap(Int.init)
        let jump = session.metadata["proxyJump"]
        let target = try session.windowsToolHost(host, port: port, proxyJump: jump) ?? host
        return try SSHConnectionSpec.parse(target, explicitPort: port, explicitProxyJump: jump)
    }

    private func dpi(_ target: SSHConnectionSpec, session: LiveSession) throws -> Double {
        let key = "\(target.canonicalHostString)|\(target.proxyJump ?? "")"
        if let cached = dpiCache.get(sessionId: session.sessionId, endpointKey: key) {
            return cached
        }
        let command = try WindowsLiveAdapter().buildHealthCommand(
            host: target.host, port: target.port, proxyJump: target.proxyJump)
        let health = try WindowsLiveAdapter.parseHealthJSON(run(command, operation: "health"))
        guard health.ok, (0.5...8).contains(health.dpiScale) else {
            dpiCache.invalidate(sessionId: session.sessionId)
            throw LiveRuntimeError.ioFailed("The guest did not report a valid display scale.")
        }
        dpiCache.set(sessionId: session.sessionId, endpointKey: key, scale: health.dpiScale)
        return health.dpiScale
    }

    private func scaled(_ action: LiveInputAction, by scale: Double) throws -> LiveInputAction {
        func coord(_ value: Double) throws -> Double {
            let result = faber_observe_coord_v1(value, scale)
            guard result >= 0 else {
                throw LiveRuntimeError.invalidInput("Invalid desktop coordinate.")
            }
            return result
        }
        switch action {
        case .tap(let x?, let y?, _):
            return try .tap(x: coord(x), y: coord(y), target: nil)
        case .swipe(let x1, let y1, let x2, let y2, let ms):
            return try .swipe(x1: coord(x1), y1: coord(y1), x2: coord(x2), y2: coord(y2), durationMs: ms)
        case .type(let text, nil): return .type(text: try RuntimeInputSanitizer.validateTextInput(text), target: nil)
        case .key(let name): return .key(name: try RuntimeInputSanitizer.validateKeyName(name))
        default: throw LiveRuntimeError.invalidInput("Resolve desktop input to coordinates or focused text before dispatch.")
        }
    }

    private func macInput(_ action: LiveInputAction) throws -> String {
        let resolved = try scaled(action, by: 1)
        var data = ["action": resolved.actionName]
        switch resolved {
        case .tap(let x?, let y?, _):
            data["x"] = String(x)
            data["y"] = String(y)
        case .type(let text, _): data["text"] = text
        case .key(let name): data["key"] = name
        case .swipe(let x1, let y1, let x2, let y2, let duration):
            data["x1"] = String(x1)
            data["y1"] = String(y1)
            data["x2"] = String(x2)
            data["y2"] = String(y2)
            data["durationMs"] = String(duration ?? 200)
        default: throw LiveRuntimeError.invalidInput("Unsupported macOS guest input.")
        }
        return try JSONEncoder().encode(data).base64EncodedString()
    }

    private func node(_ item: LiveAXNode, scale: Double, fontCJKVerified: Bool? = nil) -> RawAccessibilityNode {
        // The guest probe belongs to the frame, including filtered interactive-only snapshots.
        let verified = item.fontCJKVerified ?? fontCJKVerified
        let rect = item.bounds
        let visible = rect.isVisible && item.isOffscreen != true
        let name = item.controlType.lowercased().filter(\.isLetter)
        let role = name.hasPrefix("ax") ? String(name.dropFirst(2)) : name
        let interactive = [
            "button", "pushbutton", "radiobutton", "togglebutton", "checkbox", "switch", "link", "hyperlink",
            "textfield", "textarea", "textentry", "edit", "entry", "securetextfield", "combobox", "slider",
            "tab", "tabitem", "pagetab", "menuitem", "menu", "popupbutton", "listitem", "cell", "row",
            "disclosuretriangle", "spinbutton", "stepper", "toolbarbutton", "scrollbar"
        ].contains(role)
        let resolvedToggleState: ToggleState? = item.toggleState
            ?? (AXNormalizer.isToggleRole(item.controlType) ? .unknown : nil)
        return RawAccessibilityNode(
            role: item.controlType, name: item.name, nativeId: item.automationId.isEmpty ? nil : item.automationId,
            x: Double(rect.x) / scale, y: Double(rect.y) / scale,
            width: Double(max(0, rect.width)) / scale, height: Double(max(0, rect.height)) / scale,
            interactive: (item.isInteractive ?? interactive) && visible, enabled: item.isEnabled,
            children: item.children.map { node($0, scale: scale, fontCJKVerified: verified) },
            rowGroup: item.rowGroup, visible: visible, fontSizePt: item.fontSizePt,
            fgColor: item.fgColor, bgColor: item.bgColor, fontCJKVerified: verified,
            toggleState: resolvedToggleState, hasKeyboardFocus: item.hasKeyboardFocus)
    }

    // MARK: - Opt-In Warm Guest Fast Paths (Phase 2 #356)

    private func windowsWarmEndpoint(for session: LiveSession) throws -> WindowsAgentEndpoint? {
        if let sock = session.metadata["winAgentSocket"]?.trimmingCharacters(in: .whitespacesAndNewlines), !sock.isEmpty {
            return .namedPipe(path: sock)
        }
        if let portRaw = session.metadata["winAgentPort"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !portRaw.isEmpty,
           let port = UInt16(portRaw), port > 0 {
            let host = session.metadata["winAgentHost"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "127.0.0.1"
            guard WarmGuestPOSIX.isLoopbackHost(host) else {
                throw WarmGuestError(
                    code: .hostIsolationRefused,
                    platform: .windows,
                    message: "Refused non-loopback winAgentHost '\(host)'."
                )
            }
            return .tcpLoopback(host: host, port: port)
        }
        return nil
    }

    private func tryMacOSWarmCapture(_ session: LiveSession) -> Data? {
        guard let sock = session.metadata["guestSocket"], !sock.isEmpty else { return nil }
        guard faber_observe_desktop_mac_v1(session.metadata["allowHostWindow"] == "1", session.metadata["mode"] == "local-window") else {
            return nil
        }
        do {
            let mode = try MacOSGuestDaemonPool.resolveTransport(for: session)
            let (resp, _) = try macOSWarmPool.call(mode: mode, method: "capture", timeout: 10.0, mutating: false)
            guard let b64 = resp.result?.objectValue?["base64"]?.stringValue,
                  let png = Data(base64Encoded: b64),
                  png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                macOSWarmPool.recordFallback(reason: "Warm macOS capture returned invalid PNG payload.")
                return nil
            }
            return png
        } catch let err as WarmGuestError {
            macOSWarmPool.recordFallback(reason: err.message)
            return nil
        } catch {
            macOSWarmPool.recordFallback(reason: error.localizedDescription)
            return nil
        }
    }

    private func tryMacOSWarmTree(_ session: LiveSession, maxDepth: Int) -> LiveAXNode? {
        guard let sock = session.metadata["guestSocket"], !sock.isEmpty else { return nil }
        guard faber_observe_desktop_mac_v1(session.metadata["allowHostWindow"] == "1", session.metadata["mode"] == "local-window") else {
            return nil
        }
        do {
            let mode = try MacOSGuestDaemonPool.resolveTransport(for: session)
            var params: [String: WarmGuestJSONValue] = ["maxDepth": .init(.int(Int64(maxDepth)))]
            if let bid = session.metadata["bundleId"], !bid.isEmpty {
                params["bundleId"] = .init(.string(try RuntimeInputSanitizer.validateBundleIdentifier(bid)))
            }
            let (resp, _) = try macOSWarmPool.call(mode: mode, method: "ax-tree", params: params, timeout: 10.0, mutating: false)
            guard let treeVal = resp.result?.objectValue?["tree"] ?? resp.result else {
                macOSWarmPool.recordFallback(reason: "Warm macOS ax-tree missing tree payload.")
                return nil
            }
            return try MacOSLiveAdapter.parseAXTreeJSON(treeVal.dataRepresentation(), maxDepth: maxDepth)
        } catch let err as WarmGuestError {
            macOSWarmPool.recordFallback(reason: err.message)
            return nil
        } catch {
            macOSWarmPool.recordFallback(reason: error.localizedDescription)
            return nil
        }
    }

    private func tryMacOSWarmSend(_ action: LiveInputAction, session: LiveSession) throws -> Bool {
        guard let sock = session.metadata["guestSocket"], !sock.isEmpty else { return false }
        guard faber_observe_desktop_mac_v1(session.metadata["allowHostWindow"] == "1", session.metadata["mode"] == "local-window") else {
            throw LiveRuntimeError.invalidInput("Desktop inspection requires an isolated macOS guest.")
        }
        let resolved = try scaled(action, by: 1)
        var params: [String: WarmGuestJSONValue] = ["action": .init(.string(resolved.actionName))]
        switch resolved {
        case .tap(let x?, let y?, _):
            params["x"] = .init(.string(String(x)))
            params["y"] = .init(.string(String(y)))
        case .type(let text, _):
            params["text"] = .init(.string(text))
        case .key(let name):
            params["key"] = .init(.string(name))
        case .swipe(let x1, let y1, let x2, let y2, let duration):
            params["x1"] = .init(.string(String(x1)))
            params["y1"] = .init(.string(String(y1)))
            params["x2"] = .init(.string(String(x2)))
            params["y2"] = .init(.string(String(y2)))
            params["durationMs"] = .init(.string(String(duration ?? 200)))
        default:
            throw LiveRuntimeError.invalidInput("Unsupported macOS guest input.")
        }
        if let bid = session.metadata["bundleId"], !bid.isEmpty {
            params["bundleId"] = .init(.string(try RuntimeInputSanitizer.validateBundleIdentifier(bid)))
        }
        let mode = try MacOSGuestDaemonPool.resolveTransport(for: session)
        do {
            _ = try macOSWarmPool.call(mode: mode, method: "input", params: params, timeout: 10.0, mutating: true)
            return true
        } catch let err as WarmGuestError {
            // Never fall back or retry once a mutating frame might have reached the guest.
            if err.code == .helperUnavailable {
                macOSWarmPool.recordFallback(reason: err.message)
                return false
            }
            throw err
        }
    }

    private func tryWindowsWarmCapture(_ session: LiveSession) -> Data? {
        guard let endpoint = try? windowsWarmEndpoint(for: session) else { return nil }
        do {
            let (resp, _) = try windowsWarmPool.call(endpoint: endpoint, method: "capture", timeout: 10.0, mutating: false)
            guard let b64 = resp.result?.objectValue?["base64"]?.stringValue,
                  let png = Data(base64Encoded: b64),
                  png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                windowsWarmPool.recordFallback(reason: "Warm Windows capture returned invalid PNG payload.")
                return nil
            }
            return png
        } catch let err as WarmGuestError {
            windowsWarmPool.recordFallback(reason: err.message)
            return nil
        } catch {
            windowsWarmPool.recordFallback(reason: error.localizedDescription)
            return nil
        }
    }

    private func tryWindowsWarmTree(_ session: LiveSession, process: String?, title: String?, maxDepth: Int) -> LiveAXNode? {
        guard let endpoint = try? windowsWarmEndpoint(for: session) else { return nil }
        do {
            var params: [String: WarmGuestJSONValue] = ["maxDepth": .init(.int(Int64(maxDepth)))]
            if let process, !process.isEmpty { params["process"] = .init(.string(process)) }
            if let title, !title.isEmpty { params["title"] = .init(.string(title)) }
            let (resp, _) = try windowsWarmPool.call(endpoint: endpoint, method: "ax-tree", params: params, timeout: 10.0, mutating: false)
            guard let result = resp.result else {
                windowsWarmPool.recordFallback(reason: "Warm Windows ax-tree missing payload.")
                return nil
            }
            return try WindowsLiveAdapter.parseAXTreeJSON(result.dataRepresentation())
        } catch let err as WarmGuestError {
            windowsWarmPool.recordFallback(reason: err.message)
            return nil
        } catch {
            windowsWarmPool.recordFallback(reason: error.localizedDescription)
            return nil
        }
    }

    private func tryWindowsWarmSend(_ action: LiveInputAction, session: LiveSession) throws -> Bool {
        guard let endpoint = try windowsWarmEndpoint(for: session) else { return false }
        let target = try windows(session)
        let winScale: Double
        switch action {
        case .tap, .swipe: winScale = try dpi(target, session: session)
        case .posture:
            dpiCache.invalidate(sessionId: session.sessionId)
            return false
        default: winScale = 1
        }
        let resolved = try scaled(action, by: winScale)
        let method: String
        var params: [String: WarmGuestJSONValue] = [:]
        switch resolved {
        case .tap(let x?, let y?, _):
            method = "tap"
            params["x"] = .init(.int(Int64(x.rounded())))
            params["y"] = .init(.int(Int64(y.rounded())))
        case .type(let text, _):
            method = "type"
            params["text"] = .init(.string(text))
        case .key(let name):
            method = "key"
            params["name"] = .init(.string(name))
        default:
            return false
        }
        do {
            _ = try windowsWarmPool.call(endpoint: endpoint, method: method, params: params, timeout: 10.0, mutating: true)
            return true
        } catch let err as WarmGuestError {
            if err.code == .helperUnavailable {
                windowsWarmPool.recordFallback(reason: err.message)
                return false
            }
            throw err
        }
    }

    /// Best-effort foreground app/window query for live preview sessions where `autoInspection == false`.
    /// Returns `nil` when unsupported or unreachable so callers never interrupt video preview streaming.
    public func foregroundWindowInfo(
        _ session: LiveSession
    ) -> (foregroundApp: String?, foregroundWindowTitle: String?)? {
        switch session.platform {
        case .windows:
            guard session.metadata["transport"] == "ssh-win-agent" else { return nil }
            if let endpoint = try? windowsWarmEndpoint(for: session),
               let (resp, _) = try? windowsWarmPool.call(endpoint: endpoint, method: "foreground", timeout: 3.0, mutating: false),
               let obj = resp.result?.objectValue {
                let rawApp = obj["foregroundApp"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTitle = obj["foregroundWindowTitle"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                return ((rawApp?.isEmpty == false) ? rawApp : nil, (rawTitle?.isEmpty == false) ? rawTitle : nil)
            }
            guard let info = try? WindowsLiveAdapter(executor: executor).foregroundWindow(session: session),
                  info.ok else {
                return nil
            }
            let rawApp = info.foregroundApp?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTitle = info.foregroundWindowTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ((rawApp?.isEmpty == false) ? rawApp : nil, (rawTitle?.isEmpty == false) ? rawTitle : nil)
        case .linux:
            guard let host = remoteHost(session), LinuxLiveAdapter.isBareMetalSSH(metadata: session.metadata) else {
                return nil
            }
            return try? LinuxLiveAdapter(executor: executor).foregroundWindow(host: host)
        default:
            return nil
        }
    }

    private func unsupported(_ session: LiveSession) -> LiveRuntimeError {
        .adapterNotImplemented(platform: session.platform, note: "Not a desktop session.")
    }
}
