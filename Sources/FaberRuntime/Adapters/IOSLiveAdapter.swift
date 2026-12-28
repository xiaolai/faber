import FaberProtocol
#if canImport(ApplicationServices) && canImport(AppKit)
import AppKit
import ApplicationServices
#endif
import Foundation
import Synchronization

/// Tier 1 iOS / iPadOS Simulator live surface adapter using `xcrun simctl`,
/// optional Facebook `idb`, and optional headless XCUITest/WebDriverAgent (`FABER_IOS_WDA_URL`)
/// for tap/type/swipe/AX inspection without hard `idb` coupling,
/// with graceful SSH remote-host delegation (`--host <ssh-alias>`).
public struct IOSLiveAdapter: LiveSurfaceAdapter, MobileStartupAdapter {
    public typealias WDATransport = @Sendable (_ method: String, _ url: URL, _ body: Data?) throws -> (statusCode: Int, body: Data)

    private final class WDASessionCache: Sendable {
        private let sessions = Mutex<[String: URL]>([:])

        func get(_ key: String) -> URL? {
            sessions.withLock { $0[key] }
        }

        func set(_ key: String, sessionBase: URL) {
            sessions.withLock { $0[key] = sessionBase }
        }

        func remove(key: String, matching expected: URL? = nil) -> URL? {
            sessions.withLock { map in
                if let expected, map[key] != expected { return nil }
                return map.removeValue(forKey: key)
            }
        }

        func removeAll(matchingSession sessionBase: URL) {
            sessions.withLock { map in
                let keys = map.compactMap { $0.value == sessionBase ? $0.key : nil }
                for key in keys { map.removeValue(forKey: key) }
            }
        }

        func takeAll() -> [URL] {
            sessions.withLock { map in
                let values = Array(map.values)
                map.removeAll()
                return values
            }
        }
    }

    public let platform: LivePlatform = .ios
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let wdaTransport: WDATransport?
    public let alertPollAttempts: Int
    public let alertPollIntervalMilliseconds: Int
    private let wdaSessionCache = WDASessionCache()

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        alertPollAttempts: Int = 3,
        alertPollIntervalMilliseconds: Int = 200,
        wdaTransport: WDATransport? = nil
    ) {
        self.executor = executor
        self.alertPollAttempts = max(1, alertPollAttempts)
        self.alertPollIntervalMilliseconds = max(0, alertPollIntervalMilliseconds)
        self.wdaTransport = wdaTransport
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let simctlProbe = probeSimctl(host: host)
        let devicectlProbe = probeDevicectl(host: host)
        let idbProbe = prober.probeTool("idb", versionArgs: ["--version"], host: host)
        let wdaURL = resolvedWDAURL(session: nil, host: host)
        let wdaReady = (wdaURL != nil) && checkWDAStatus(baseURL: wdaURL!)
        var devices = simctlProbe.available ? discoverSimulators(host: host) : []
        let physicalDevices = devicectlProbe.available ? discoverPhysicalDevices(host: host) : []
        devices.append(contentsOf: physicalDevices.map { "physical:\($0.name) (\($0.udid))" })
        var tools = [simctlProbe, devicectlProbe, idbProbe]
        tools.append(LiveToolProbe(tool: "wda", available: wdaReady, path: wdaURL?.absoluteString))
        let note: String = {
            if !simctlProbe.available && !devicectlProbe.available {
                return "Install Xcode Command Line Tools / CoreSimulator (or specify --host <remote-mac>)."
            }
            if !simctlProbe.available && devicectlProbe.available {
                return "Physical iOS device discovery (xcrun devicectl) ready (\(physicalDevices.count) paired)."
            }
            if idbProbe.available && wdaReady {
                return "CoreSimulator (simctl) + idb + XCUITest/WDA input & AX ready."
            }
            if idbProbe.available {
                return "CoreSimulator (simctl) + idb HID & AX ready."
            }
            if wdaReady {
                return "CoreSimulator (simctl) + XCUITest/WDA headless input & AX ready (no idb required)."
            }
            return "CoreSimulator (simctl) ready for iPhone/iPad boot/route/appearance/screenshot; configure `idb` or `FABER_IOS_WDA_URL` for HID/AX input."
        }()
        return LiveCapabilityStatus(
            platform: .ios,
            tier: platform.tier,
            available: simctlProbe.available || devicectlProbe.available,
            implemented: true,
            host: hostLabel,
            tools: tools,
            devices: devices,
            notes: note
        )
    }

    public func start(options: LiveStartOptions) throws -> LiveSession {
        let startup = MobileGuestStartup()
        do { return try start(options: options, startup: startup) }
        catch { throw startup.rollback(error) }
    }

    func start(options: LiveStartOptions, startup: MobileGuestStartup) throws -> LiveSession {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let bundle = try options.bundleId.map(RuntimeInputSanitizer.validateBundleIdentifier)
        let launchArgs = try options.launchArgs.map(RuntimeInputSanitizer.validateLaunchArguments) ?? []
        let rawRequested = options.device?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isExplicitPhysical = rawRequested.hasPrefix("physical:")
        let machinesDoc = MachinesRegistry.loadOrDefault().document
        let activeIOSMode = machinesDoc.platformConfig(for: .ios).activeMode
        if isExplicitPhysical || activeIOSMode == .physicalDevice {
            let requested: String?
            if isExplicitPhysical {
                let stripped = String(rawRequested.dropFirst("physical:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                requested = stripped.isEmpty ? nil : stripped
            } else if !rawRequested.isEmpty && rawRequested != "booted" {
                requested = rawRequested
            } else {
                requested = machinesDoc.resolvedDeviceSerial(for: .ios)
            }
            let physicalDevices = discoverPhysicalDevices(host: host)
            let isConnectedState: (String) -> Bool = { state in
                let lower = state.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return lower != "disconnected" && lower != "unavailable"
            }
            guard let requested,
                  let physical = physicalDevices.first(where: {
                      ($0.udid.caseInsensitiveCompare(requested) == .orderedSame
                          || $0.hardwareUDID?.caseInsensitiveCompare(requested) == .orderedSame)
                          && isConnectedState($0.connectionState)
                  }) else {
                let availableSummary = physicalDevices.isEmpty
                    ? "none discovered"
                    : physicalDevices.map { "\($0.hardwareUDID ?? $0.udid) (\($0.connectionState))" }.joined(separator: ", ")
                let label = requested ?? "<unspecified>"
                throw LiveRuntimeError.unavailable(
                    "Physical iOS device '\(label)' is not connected via xcrun devicectl (available: \(availableSummary)). Refusing to fall back to Simulator in physical_device mode. Connect/unlock the device or run 'faber machines use ios --mode local_native'."
                )
            }
            let safeUDID = try RuntimeInputSanitizer.validateDeviceIdentifier(physical.hardwareUDID ?? physical.udid)
            var commands: [String] = []
            if let bundle {
                let launchSpec = try buildPhysicalLaunchCommand(udid: safeUDID, bundleId: bundle, host: host, launchArgs: launchArgs)
                let recordedCommand: String
                if launchArgs.isEmpty {
                    recordedCommand = launchSpec.displayString
                } else {
                    let baseSpec = try buildPhysicalLaunchCommand(udid: safeUDID, bundleId: bundle, host: host)
                    recordedCommand = baseSpec.displayString + " -- [REDACTED]"
                }
                commands.append(recordedCommand)
                try executor.executeChecked(launchSpec)
            } else if !launchArgs.isEmpty {
                throw LiveRuntimeError.invalidInput("iOS custom launchArgs require a target bundle identifier.")
            }
            var metadata: [String: String] = [
                "deviceTransport": DeviceTransport.devicectl.rawValue,
                "connectionMode": MachineConnectionMode.physicalDevice.rawValue,
                "physicalDeviceName": physical.name,
                "deviceUDID": safeUDID,
            ]
            metadata["bundleId"] = bundle
            if let last = commands.last { metadata["launchCommand"] = last }
            if let wdaURL = ProcessInfo.processInfo.environment["FABER_IOS_WDA_URL"]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !wdaURL.isEmpty {
                metadata["wdaURL"] = wdaURL
            }
            return LiveSession(
                sessionId: "ios-dev-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .ios,
                device: safeUDID,
                posture: options.posture ?? .phone,
                host: hostLabel,
                status: "running",
                startedAt: ISO8601DateFormatter().string(from: Date()),
                metadata: metadata
            )
        }
        var executedCommands: [String] = []
        guard launchArgs.isEmpty else {
            throw LiveRuntimeError.invalidInput("iOS Simulator custom launchArgs must be forwarded via simctl launch after boot.")
        }
        let targetDevice = try ensureBootedSimulator(
            requestedDevice: options.device,
            posture: options.posture,
            host: host,
            commands: &executedCommands, startup: startup
        )

        var metadata: [String: String] = ["simulator": targetDevice]
        metadata["bundleId"] = bundle
        if host == nil { metadata["installationAgent"] = (try? MobileTargetInstallation.load(platform: .ios))?.agent }
        if let firstCmd = executedCommands.last {
            metadata["bootCommand"] = firstCmd
        }
        if let wdaURL = ProcessInfo.processInfo.environment["FABER_IOS_WDA_URL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !wdaURL.isEmpty {
            metadata["wdaURL"] = wdaURL
        }

        return LiveSession(
            sessionId: "ios-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .ios,
            device: targetDevice,
            posture: options.posture ?? .phone,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        closeCachedWDASessions()
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let spec = try buildShutdownCommand(device: "booted", host: cleanHost)
        let out = try executor.execute(spec)
        if out.exitCode != 0 && !out.stderrString.localizedCaseInsensitiveContains("Shutdown") {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .ios,
            sessionId: sessionId,
            action: "stop",
            detail: "Stopped iOS Simulator session '\(sessionId)'.",
            commands: [spec.displayString]
        )
    }

    public func navigate(
        route: RouteDefinition,
        deepLink: String,
        fixture: String?,
        theme: LiveTheme?,
        session: LiveSession?
    ) throws -> LiveActionReceipt {
        let host = sessionHost(session)
        var executed: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            host: host,
            commands: &executed
        )

        if let theme {
            let themeSpec = try buildAppearanceCommand(device: device, theme: theme, host: host)
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let openSpec = try buildOpenURLCommand(device: device, url: deepLink, host: host)
        executed.append(openSpec.displayString)
        try executor.executeChecked(openSpec)

        let acceptedAlert = try dismissSpringBoardOpenInAlertIfPresent(
            device: device,
            host: host,
            session: session,
            commands: &executed
        )
        let alertSuffix = acceptedAlert ? " (accepted SpringBoard confirmation alert)" : ""

        return LiveActionReceipt(
            ok: true,
            platform: .ios,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened '\(deepLink)' on iOS simulator '\(device)' (route=\(route.id))\(alertSuffix).",
            commands: executed
        )
    }

    /// Matches iOS SpringBoard custom-scheme confirmation alerts such as `Open in "App"?`
    /// or `Open this page in “App”?` while rejecting unrelated permission/destructive prompts.
    public static func isSpringBoardOpenInAlert(_ text: String) -> Bool {
        let firstLine = text
            .split(whereSeparator: \.isNewline)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized = firstLine
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
        return normalized.range(
            of: #"(?i)^open(?:\s+this\s+page)?\s+in\s+["']?[^?]+?["']?\s*\?$"#,
            options: .regularExpression
        ) != nil
    }

    private func resolvedBoundWDAURL(device: String, session: LiveSession?, host: String?) -> URL? {
        guard let url = resolvedWDAURL(session: session, host: host) else { return nil }
        let boundUDID = (session?.metadata["wdaUDID"] ?? ProcessInfo.processInfo.environment["FABER_IOS_WDA_UDID"])?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let boundUDID, !boundUDID.isEmpty,
              boundUDID.caseInsensitiveCompare(device) == .orderedSame else {
            return nil
        }
        return url
    }

    private static func isNoSuchAlertResponse(statusCode: Int32, stderr: String) -> Bool {
        guard statusCode == 404 else { return false }
        if let obj = try? JSONSerialization.jsonObject(with: Data(stderr.utf8)) as? [String: Any],
           let value = obj["value"] as? [String: Any],
           let err = value["error"] as? String {
            return err.caseInsensitiveCompare("no such alert") == .orderedSame
        }
        return stderr.localizedCaseInsensitiveContains("no such alert")
    }

    private static func isInvalidWDASessionResponse(statusCode: Int32, stderr: String) -> Bool {
        guard statusCode == 404 else { return false }
        if let obj = try? JSONSerialization.jsonObject(with: Data(stderr.utf8)) as? [String: Any],
           let value = obj["value"] as? [String: Any],
           let err = value["error"] as? String {
            let lower = err.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "stale element reference" { return false }
            if lower == "invalid session id" || lower == "no such session" { return true }
        }
        let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()
        return lower.contains("invalid session")
            || lower.contains("no such session")
            || lower.contains("session does not exist")
    }

    private func dismissSpringBoardOpenInAlertIfPresent(
        device: String,
        host: String?,
        session: LiveSession?,
        commands: inout [String]
    ) throws -> Bool {
        if let wdaBaseURL = resolvedBoundWDAURL(device: device, session: session, host: host),
           wdaTransport != nil || checkWDAStatus(baseURL: wdaBaseURL) {
            let sessionBase: URL
            do {
                sessionBase = try startWDASession(wdaBaseURL)
            } catch {
                throw LiveRuntimeError.ioFailed(
                    "Unable to inspect iOS SpringBoard URL confirmation alert via WDA: \(error.localizedDescription)"
                )
            }
            defer { _ = closeWDASession(sessionBase) }
            let textURL = sessionBase.appendingPathComponent("alert/text")
            var alertText: String?
            for attempt in 0..<alertPollAttempts {
                let alertData: Data
                do {
                    alertData = try performWDARequest(method: "GET", url: textURL)
                } catch LiveRuntimeError.commandFailed(_, let statusCode, let stderr)
                    where Self.isNoSuchAlertResponse(statusCode: statusCode, stderr: stderr) {
                    if attempt + 1 < alertPollAttempts && alertPollIntervalMilliseconds > 0 {
                        Thread.sleep(forTimeInterval: Double(alertPollIntervalMilliseconds) / 1000.0)
                    }
                    continue
                } catch {
                    throw LiveRuntimeError.ioFailed(
                        "Failed querying iOS SpringBoard alert text via WDA: \(error.localizedDescription)"
                    )
                }
                let text = ((try? JSONSerialization.jsonObject(with: alertData) as? [String: Any])?["value"] as? String) ?? ""
                alertText = text
                break
            }
            guard let alertText, Self.isSpringBoardOpenInAlert(alertText) else { return false }
            let acceptURL = sessionBase.appendingPathComponent("alert/accept")
            commands.append("POST \(acceptURL.absoluteString)")
            do {
                _ = try performWDARequest(method: "POST", url: acceptURL, body: Data("{}".utf8))
            } catch {
                throw LiveRuntimeError.ioFailed(
                    "Failed to accept iOS SpringBoard URL confirmation alert '\(alertText)': \(error.localizedDescription)"
                )
            }
            return true
        }

        let prober = ToolProber(executor: executor)
        guard prober.probeTool("idb", versionArgs: ["--version"], host: host).available,
              let axSpec = try? buildIDBAXTreeCommand(device: device, host: host) else {
            return false
        }
        var openButton: LiveAXNode?
        for attempt in 0..<alertPollAttempts {
            if let axOut = try? executor.execute(axSpec),
               axOut.exitCode == 0,
               let tree = try? Self.parseIDBAXJSON(axOut.stdout, maxDepth: 64),
               let matched = Self.findSpringBoardOpenButton(in: tree) {
                openButton = matched
                break
            }
            if attempt + 1 < alertPollAttempts && alertPollIntervalMilliseconds > 0 {
                Thread.sleep(forTimeInterval: Double(alertPollIntervalMilliseconds) / 1000.0)
            }
        }
        guard let openButton else { return false }
        commands.append(axSpec.displayString)
        let center = openButton.bounds.centerPoint
        let tapSpec = try buildIDBInputCommand(
            device: device,
            action: .tap(x: center.x, y: center.y, target: nil),
            host: host
        )
        commands.append(tapSpec.displayString)
        do {
            try executor.executeChecked(tapSpec)
        } catch {
            throw LiveRuntimeError.ioFailed(
                "Failed to accept iOS SpringBoard URL confirmation alert via idb: \(error.localizedDescription)"
            )
        }
        return true
    }

    private static func findSpringBoardOpenButton(in root: LiveAXNode) -> LiveAXNode? {
        func isAlertContainer(_ node: LiveAXNode) -> Bool {
            node.controlType.lowercased().contains("alert")
        }
        func hasOpenInText(_ node: LiveAXNode) -> Bool {
            isSpringBoardOpenInAlert(node.name) || node.children.contains { child in
                !isAlertContainer(child) && hasOpenInText(child)
            }
        }
        func findOpenButton(_ node: LiveAXNode) -> LiveAXNode? {
            let role = node.controlType.lowercased()
            if role.contains("button"),
               node.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("Open") == .orderedSame,
               node.isEnabled,
               node.bounds.isVisible {
                return node
            }
            for child in node.children where !isAlertContainer(child) {
                if let match = findOpenButton(child) { return match }
            }
            return nil
        }
        // Strictly scope prompt text + Open button to the same alert container (innermost match first).
        func findInAlert(_ node: LiveAXNode) -> LiveAXNode? {
            for child in node.children {
                if let match = findInAlert(child) { return match }
            }
            if isAlertContainer(node),
               hasOpenInText(node),
               let button = findOpenButton(node) {
                return button
            }
            return nil
        }
        return findInAlert(root)
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let host = sessionHost(session)

        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "iOS simulator")
        }

        if case .posture(let posture) = action {
            let deviceLabel = (try? resolveDevice(session)) ?? "booted"
            return LiveActionReceipt(
                ok: true,
                platform: .ios,
                sessionId: session?.sessionId,
                action: "posture",
                detail: "Recorded iOS/iPadOS posture '\(posture.rawValue)' on '\(deviceLabel)'.",
                commands: []
            )
        }

        var commands: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            posture: session?.posture,
            host: host,
            commands: &commands
        )
        let prober = ToolProber(executor: executor)
        let idbAvailable = prober.probeTool("idb", versionArgs: ["--version"], host: host).available
        if !idbAvailable, let wdaBaseURL = resolvedWDAURL(session: session, host: host) {
            let wdaMethod = try executeWDAInput(action: action, baseURL: wdaBaseURL)
            commands.append(wdaMethod)
            return LiveActionReceipt(
                ok: true,
                platform: .ios,
                sessionId: session?.sessionId,
                action: action.actionName,
                detail: "Executed iOS '\(action.actionName)' via XCUITest/WDA on '\(device)'.",
                commands: commands
            )
        }
        guard idbAvailable else {
            throw LiveRuntimeError.missingTool(
                platform: .ios,
                tool: "idb",
                detail: "Neither `idb` nor XCUITest/WebDriverAgent (`FABER_IOS_WDA_URL`) is available for iOS '\(action.actionName)' on '\(device)'."
            )
        }
        let spec = try buildIDBInputCommand(device: device, action: action, host: host)
        commands.append(spec.displayString)
        try executor.executeChecked(spec)
        return LiveActionReceipt(
            ok: true,
            platform: .ios,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed iOS '\(action.actionName)' via idb on '\(device)'.",
            commands: commands
        )
    }

    /// Queries structured accessibility hierarchy for the active iOS/iPadOS Simulator via `idb`,
    /// WebDriverAgent (`FABER_IOS_WDA_URL`), or explicit `--allow-host-window` Simulator AX inspection.
    public func axTree(
        maxDepth: Int? = nil,
        allowHostWindow: Bool = false,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let host = sessionHost(session)
        var commands: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            posture: session?.posture,
            host: host,
            commands: &commands
        )
        let depth = max(1, min(16, maxDepth ?? 8))
        let prober = ToolProber(executor: executor)
        if prober.probeTool("idb", versionArgs: ["--version"], host: host).available {
            let spec = try buildIDBAXTreeCommand(device: device, host: host)
            commands.append(spec.displayString)
            let out = try executor.executeChecked(spec)
            let tree = try Self.parseIDBAXJSON(out.stdout, maxDepth: depth)
            return LiveAXTreeReceipt(
                ok: true,
                platform: .ios,
                host: normalizedHostLabel(host),
                process: device,
                title: session?.metadata["routeId"],
                tree: tree,
                commands: commands
            )
        }

        if let wdaURL = resolvedWDAURL(session: session, host: host) {
            let data = try performWDARequest(method: "GET", url: wdaURL.appendingPathComponent("source"), query: "format=json", body: nil)
            commands.append("GET \(wdaURL.appendingPathComponent("source").absoluteString)?format=json")
            let tree = try Self.parseWDASourceJSON(data, maxDepth: depth)
            return LiveAXTreeReceipt(
                ok: true,
                platform: .ios,
                host: normalizedHostLabel(host),
                process: device,
                title: session?.metadata["routeId"],
                tree: tree,
                commands: commands
            )
        }

        // T2-3 op:0: host-window access requires explicit per-request consent; NEVER fall back to sticky session metadata.
        let hostDecision = SessionAuthorityKernel.hostAuthorityDecision(
            opMutates: false,
            targetKind: host != nil ? .remote : (allowHostWindow ? .hostBound : .guest),
            sessionMetaAllowHost: session?.metadata["allowHostWindow"] == "1",
            reqExplicitHostConsent: allowHostWindow
        )
        if host == nil && hostDecision == .host,
           let nativeTree = Self.nativeSimulatorWindowAXTree(maxDepth: depth) {
            commands.append("AXUIElementCopyAttributeValue(com.apple.iphonesimulator)")
            return LiveAXTreeReceipt(
                ok: true,
                platform: .ios,
                host: "local",
                process: device,
                title: session?.metadata["routeId"],
                tree: nativeTree,
                commands: commands
            )
        }

        throw LiveRuntimeError.missingTool(
            platform: .ios,
            tool: "idb",
            detail: "iOS `live ax-tree` requires `idb` (`idb ui describe-all`), an active WebDriverAgent endpoint (`FABER_IOS_WDA_URL`), or `--allow-host-window`."
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let host = sessionHost(session)
        var commands: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: session?.device,
            host: host,
            commands: &commands
        )
        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let targetPath = host == nil ? outputPath : "-"
        let explicitDisplay = session?.metadata["display"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialDisplay = (explicitDisplay?.isEmpty == false) ? explicitDisplay : nil
        var activeDisplay = initialDisplay

        var spec = try buildScreenshotCommand(
            device: device,
            outputPath: targetPath,
            display: activeDisplay,
            host: host
        )
        commands.append(spec.displayString)
        var out = try executor.execute(spec)

        // Multi-display simulators (e.g. iPhone Duo on iOS 27.2+ with LCD primary + LCD-1 primary-1,
        // or simulators with an external display attached) fail with EINVAL (exit 22):
        // "Cannot choose between 2 displays. Specify one with --display: ..."
        if out.exitCode != 0, activeDisplay == nil,
           let fallbackDisplay = Self.selectPreferredDisplay(
               fromScreenshotError: out.stderrString,
               posture: session?.posture
           ) {
            activeDisplay = fallbackDisplay
            spec = try buildScreenshotCommand(
                device: device,
                outputPath: targetPath,
                display: fallbackDisplay,
                host: host
            )
            commands.append(spec.displayString)
            out = try executor.execute(spec)
        }

        if out.exitCode != 0 {
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }

        let displaySuffix = activeDisplay.map { " (display=\($0))" } ?? ""
        if let host {
            // Stream PNG directly over SSH stdout (`xcrun simctl io <dev> screenshot -`) to avoid leaving remote temp files.
            do {
                try out.stdout.write(to: outURL, options: .atomic)
            } catch {
                throw LiveRuntimeError.ioFailed("Failed writing remote iOS screenshot to '\(outputPath)': \(error.localizedDescription)")
            }
            return LiveCaptureReceipt(
                ok: true,
                platform: .ios,
                routeId: session?.metadata["routeId"],
                theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
                fixture: session?.metadata["fixture"],
                outputPath: outputPath,
                bytes: out.stdout.count,
                commands: commands,
                note: "Captured iOS simulator '\(device)'\(displaySuffix) over SSH '\(host)'."
            )
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: outputPath)
        let bytes = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        return LiveCaptureReceipt(
            ok: true,
            platform: .ios,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: bytes,
            commands: commands,
            note: "Captured iOS simulator '\(device)'\(displaySuffix)."
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    public func buildListBootedDevicesCommand(host: String?) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "list", "devices", "booted", "-j"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildListAvailableDevicesCommand(host: String?) throws -> RuntimeCommandSpec {
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "list", "devices", "available", "-j"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildListPhysicalDevicesCommand(outputPath: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanPath = try RuntimeInputSanitizer.validateArtifactPath(outputPath)
        let local = RuntimeCommandSpec(
            executable: "xcrun",
            arguments: ["devicectl", "list", "devices", "--json-output", cleanPath]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildPhysicalLaunchCommand(udid: String, bundleId: String, host: String?, launchArgs: [String] = []) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(udid)
        let safeBundle = try RuntimeInputSanitizer.validateBundleIdentifier(bundleId)
        let validArgs = try RuntimeInputSanitizer.validateLaunchArguments(launchArgs)
        var arguments = ["devicectl", "device", "process", "launch", "--device", safeDevice, safeBundle]
        if !validArgs.isEmpty {
            arguments.append("--")
            arguments.append(contentsOf: validArgs)
        }
        let local = RuntimeCommandSpec(
            executable: "xcrun",
            arguments: arguments
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildBootCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "boot", safeDevice])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildBootStatusCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "bootstatus", safeDevice, "-b"])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildShutdownCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "shutdown", safeDevice])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildAppearanceCommand(device: String, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "ui", safeDevice, "appearance", theme.rawValue])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildOpenURLCommand(device: String, url: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "openurl", safeDevice, safeURL])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildScreenshotCommand(
        device: String,
        outputPath: String,
        display: String? = nil,
        host: String?
    ) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        var args = ["simctl", "io", safeDevice, "screenshot"]
        if let rawDisplay = display?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDisplay.isEmpty {
            guard rawDisplay.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9_-]*/) != nil else {
                throw LiveRuntimeError.invalidInput("Invalid iOS simulator display identifier '\(rawDisplay)'.")
            }
            args.append("--display=\(rawDisplay)")
        }
        args.append(outputPath)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: args)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    /// Parses `xcrun simctl io <udid> screenshot` multi-display EINVAL (exit 22) stderr and selects
    /// the preferred `--display=<id>` token (e.g. `1` / `(primary)` on dual-display `iPhone Duo`,
    /// `3` / `(primary-1)` when unfolded, or `internal` on legacy dual-display simulators).
    public static func selectPreferredDisplay(
        fromScreenshotError stderr: String,
        posture: DevicePosture? = nil
    ) -> String? {
        let lower = stderr.lowercased()
        guard lower.contains("--display"),
              lower.contains("cannot choose between")
                || lower.contains("specify one with --display")
                || lower.contains("multiple displays") else {
            return nil
        }

        struct Candidate {
            let token: String
            let lowerContext: String
        }
        var candidates: [Candidate] = []
        for rawLine in stderr.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            var searchStart = line.startIndex
            var foundOnLine = false
            while let range = line.range(of: "--display=", range: searchStart..<line.endIndex) {
                foundOnLine = true
                let suffix = line[range.upperBound...]
                let token = String(suffix.prefix { ch in
                    ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
                })
                let tokenEnd = line.index(range.upperBound, offsetBy: token.count)
                let nextRange = line.range(of: "--display=", range: tokenEnd..<line.endIndex)
                let contextEnd = nextRange?.lowerBound ?? line.endIndex
                let context = String(line[range.lowerBound..<contextEnd]).lowercased()
                if !token.isEmpty {
                    candidates.append(Candidate(token: token, lowerContext: context))
                }
                searchStart = nextRange?.lowerBound ?? line.endIndex
            }
            if !foundOnLine, let colonRange = line.range(of: "--display:", options: .caseInsensitive) {
                let tail = line[colonRange.upperBound...]
                for part in tail.split(whereSeparator: { $0 == "," || $0 == ";" }) {
                    let cleaned = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    let token = String(cleaned.prefix { ch in
                        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_" || ch == "-")
                    })
                    if !token.isEmpty {
                        candidates.append(Candidate(token: token, lowerContext: cleaned.lowercased()))
                    }
                }
            }
        }

        if posture == .unfolded {
            if let secondary = candidates.first(where: { $0.lowerContext.contains("(primary-1)") }) {
                return secondary.token
            }
            if let external = candidates.first(where: { $0.token.lowercased() == "external" || $0.lowerContext.contains("external") }) {
                return external.token
            }
        }
        if let primary = candidates.first(where: { $0.lowerContext.contains("(primary)") }) {
            return primary.token
        }
        if let internalDisplay = candidates.first(where: { $0.token.lowercased() == "internal" || $0.lowerContext.contains("internal") }) {
            return internalDisplay.token
        }
        if let displayOne = candidates.first(where: { $0.token == "1" }) {
            return displayOne.token
        }
        return candidates.first?.token ?? (posture == .unfolded ? "external" : "internal")
    }

    public func buildInstallCommand(device: String, appPath: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        let cleanAppPath = try RuntimeInputSanitizer.validateArtifactPath(appPath)
        let local = RuntimeCommandSpec(executable: "xcrun", arguments: ["simctl", "install", safeDevice, cleanAppPath])
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildIDBInputCommand(device: String, action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        var args = ["ui"]
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("iOS idb tap requires numeric --x and --y coordinates.")
            }
            args += ["tap", "\(Int(x.rounded()))", "\(Int(y.rounded()))"]
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            args += ["text", clean]
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            // Support Apple Watch (crownUp/crownDown/sideButton) & Apple TV Siri Remote focus keys.
            switch clean.lowercased() {
            case "crownup", "crown-up":
                args += ["swipe", "100", "160", "100", "60"]
            case "crowndown", "crown-down":
                args += ["swipe", "100", "60", "100", "160"]
            case "sidebutton", "side-button":
                args += ["button", "SIDE_BUTTON"]
            case "select", "remote-select":
                args += ["key", "return"]
            case "menu", "remote-menu":
                args += ["button", "HOME"]
            case "playpause", "play-pause":
                args += ["key", "space"]
            case "remote-up":
                args += ["key", "up"]
            case "remote-down":
                args += ["key", "down"]
            case "remote-left":
                args += ["key", "left"]
            case "remote-right":
                args += ["key", "right"]
            default:
                args += ["key", clean]
            }
        case .swipe(let x1, let y1, let x2, let y2, _):
            args += [
                "swipe",
                "\(Int(x1.rounded()))", "\(Int(y1.rounded()))",
                "\(Int(x2.rounded()))", "\(Int(y2.rounded()))",
            ]
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("Action '\(action.actionName)' is not an idb HID command.")
        }
        if safeDevice != "booted" {
            args += ["--udid", safeDevice]
        }
        let local = RuntimeCommandSpec(executable: "idb", arguments: args)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildIDBAXTreeCommand(device: String, host: String?) throws -> RuntimeCommandSpec {
        let safeDevice = try RuntimeInputSanitizer.validateDeviceIdentifier(device)
        var args = ["ui", "describe-all", "--json", "--nested"]
        if safeDevice != "booted" {
            args += ["--udid", safeDevice]
        }
        let local = RuntimeCommandSpec(executable: "idb", arguments: args)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    private static func firstNonEmpty(_ candidates: Any?...) -> String? {
        for raw in candidates {
            if let str = raw as? String, !str.isEmpty {
                return str
            }
        }
        return nil
    }

    private static func coordinate(_ raw: Any?) -> Int {
        guard let value = (raw as? NSNumber)?.doubleValue,
              let bounded = Int32(exactly: value.rounded()) else { return 0 }
        return Int(bounded)
    }

    public static func parseIDBAXJSON(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        let raw = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            throw LiveRuntimeError.ioFailed("iOS idb describe-all returned empty AX output.")
        }

        func convert(_ item: [String: Any]) -> LiveAXNode {
            let frame = item["frame"] as? [String: Any] ?? [:]
            let x = Self.coordinate(frame["x"])
            let y = Self.coordinate(frame["y"])
            let w = Self.coordinate(frame["width"])
            let h = Self.coordinate(frame["height"])
            let label = Self.firstNonEmpty(item["AXLabel"], item["AXValue"], item["title"]) ?? ""
            let id = Self.firstNonEmpty(item["AXUniqueId"], item["identifier"]) ?? ""
            let rawType = Self.firstNonEmpty(item["type"], item["role_description"], item["role"]) ?? "Element"
            let roleDesc = Self.firstNonEmpty(item["role_description"], item["role"])
            let role: String
            if let roleDesc,
               roleDesc.lowercased().contains("alert"),
               ["other", "group", "element"].contains(rawType.lowercased()) {
                role = "Alert"
            } else {
                role = rawType
            }
            let enabled = (item["enabled"] as? Bool) ?? ((item["enabled"] as? NSNumber)?.boolValue ?? true)
            let focused = (item["focused"] as? Bool) ?? ((item["focused"] as? NSNumber)?.boolValue ?? false)
            let rawChildren = (item["children"] as? [[String: Any]]) ?? []
            return LiveAXNode(
                automationId: id,
                name: label,
                controlType: role,
                bounds: LiveAXBounds(x: x, y: y, width: w, height: h),
                isEnabled: enabled,
                hasKeyboardFocus: focused,
                children: rawChildren.map(convert)
            )
        }

        // idb describe-all returns either a JSON array of flat nodes OR newline-delimited JSON objects OR a root dictionary.
        if let jsonObj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) {
            if let dict = jsonObj as? [String: Any] {
                return convert(dict).clipped(toMaxDepth: maxDepth)
            }
            if let array = jsonObj as? [[String: Any]] {
                if array.count == 1 {
                    return convert(array[0]).clipped(toMaxDepth: maxDepth)
                }
                return LiveAXNode(
                    automationId: "ios-root",
                    name: "Application",
                    controlType: "Application",
                    bounds: LiveAXBounds(x: 0, y: 0, width: 390, height: 844),
                    isEnabled: true,
                    hasKeyboardFocus: false,
                    children: array.map(convert)
                ).clipped(toMaxDepth: maxDepth)
            }
        }

        // NDJSON lines fallback
        var items: [LiveAXNode] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            if let lineData = line.data(using: .utf8),
               let dict = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] {
                items.append(convert(dict))
            }
        }
        guard !items.isEmpty else {
            throw LiveRuntimeError.ioFailed("Failed to decode iOS idb AX JSON.")
        }
        return LiveAXNode(
            automationId: "ios-root",
            name: "Application",
            controlType: "Application",
            bounds: LiveAXBounds(x: 0, y: 0, width: 390, height: 844),
            isEnabled: true,
            hasKeyboardFocus: false,
            children: items
        ).clipped(toMaxDepth: maxDepth)
    }

    public static func parseWDASourceJSON(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LiveRuntimeError.ioFailed("Failed to parse WebDriverAgent /source JSON payload.")
        }
        let rootDict = (obj["value"] as? [String: Any]) ?? obj
        func convert(_ item: [String: Any]) -> LiveAXNode {
            let rect = item["rect"] as? [String: Any] ?? [:]
            let x = Self.coordinate(rect["x"])
            let y = Self.coordinate(rect["y"])
            let w = Self.coordinate(rect["width"])
            let h = Self.coordinate(rect["height"])
            let name = (item["label"] as? String) ?? (item["name"] as? String) ?? (item["value"] as? String) ?? ""
            let id = (item["rawIdentifier"] as? String) ?? (item["identifier"] as? String) ?? (item["name"] as? String) ?? ""
            let role = (item["type"] as? String) ?? "XCUIElementTypeOther"
            let enabled = (item["isEnabled"] as? String).map { $0 != "0" && $0.lowercased() != "false" } ?? ((item["isEnabled"] as? Bool) ?? true)
            let focused = (item["isFocused"] as? Bool) ?? false
            let hidden = (item["isVisible"] as? String).map { $0 == "0" || $0.lowercased() == "false" }
                ?? (item["isVisible"] as? Bool).map { !$0 }
            let children = (item["children"] as? [[String: Any]]) ?? []
            return LiveAXNode(
                automationId: id,
                name: name,
                controlType: role,
                bounds: LiveAXBounds(x: x, y: y, width: w, height: h),
                isEnabled: enabled,
                hasKeyboardFocus: focused,
                isOffscreen: hidden,
                children: children.map(convert)
            )
        }
        return convert(rootDict).clipped(toMaxDepth: maxDepth)
    }

    // MARK: - Physical Device Discovery (`xcrun devicectl`)

    public struct PhysicalIOSDevice: Codable, Equatable, Hashable, Sendable {
        public let udid: String
        public let hardwareUDID: String?
        public let name: String
        public let model: String?
        public let osVersion: String?
        public let connectionState: String

        public init(
            udid: String,
            hardwareUDID: String? = nil,
            name: String,
            model: String? = nil,
            osVersion: String? = nil,
            connectionState: String = "available"
        ) {
            self.udid = udid
            self.hardwareUDID = hardwareUDID
            self.name = name
            self.model = model
            self.osVersion = osVersion
            self.connectionState = connectionState
        }
    }

    /// Parses `xcrun devicectl list devices --json-output <file>` JSON payload into physical iPhone/iPad records.
    public static func parseDevicectlDevices(from data: Data) -> [PhysicalIOSDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any],
              let rawDevices = result["devices"] as? [[String: Any]] else {
            return []
        }
        var found: [PhysicalIOSDevice] = []
        for entry in rawDevices {
            let hw = entry["hardwareProperties"] as? [String: Any] ?? [:]
            let dev = entry["deviceProperties"] as? [String: Any] ?? [:]
            let conn = entry["connectionProperties"] as? [String: Any] ?? [:]
            guard (hw["reality"] as? String)?.lowercased() == "physical" else {
                continue
            }
            if let transportType = (conn["transportType"] as? String)?.lowercased(), transportType == "samemachine" {
                continue
            }
            let platform = ((hw["platform"] as? String) ?? (dev["platform"] as? String) ?? "").lowercased()
            if !platform.isEmpty && !platform.contains("ios") && !platform.contains("ipados") && !platform.contains("iphone") && !platform.contains("ipad") {
                continue
            }
            let identifier = (entry["identifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let hwUDID = (hw["udid"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let id = (hwUDID?.isEmpty == false ? hwUDID : identifier), !id.isEmpty else { continue }
            let name = (dev["name"] as? String) ?? (hw["marketingName"] as? String) ?? id
            let model = (hw["marketingName"] as? String) ?? (hw["productType"] as? String)
            let osVer = (dev["osVersionNumber"] as? String) ?? (dev["osVersion"] as? String)
            let state = (conn["tunnelState"] as? String)
                ?? (conn["pairingState"] as? String)
                ?? "paired"
            found.append(PhysicalIOSDevice(
                udid: identifier ?? id,
                hardwareUDID: hwUDID,
                name: name,
                model: model,
                osVersion: osVer,
                connectionState: state
            ))
        }
        return found.sorted { $0.name < $1.name }
    }

    public func resolveCanonicalPhysicalUDID(_ rawSelector: String, host: String?) throws -> String {
        let trimmed = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawID = trimmed.hasPrefix("physical:")
            ? String(trimmed.dropFirst("physical:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            : trimmed
        guard !rawID.isEmpty else {
            throw LiveRuntimeError.invalidInput("Missing physical iOS device identifier.")
        }
        let discovered = try queryPhysicalDevices(host: host)
        let matches = discovered.filter {
            $0.udid.caseInsensitiveCompare(rawID) == .orderedSame ||
            $0.hardwareUDID?.caseInsensitiveCompare(rawID) == .orderedSame
        }
        guard matches.count == 1,
              let canonical = (matches[0].hardwareUDID ?? matches[0].udid)
                .trimmingCharacters(in: .whitespacesAndNewlines) as String?,
              !canonical.isEmpty else {
            let reason = matches.isEmpty
                ? "is not uniquely discovered via xcrun devicectl"
                : "matched multiple physical iOS devices (\(matches.count))"
            throw LiveRuntimeError.unavailable(
                "Physical iOS device '\(rawID)' \(reason). Refusing to reserve an unmapped identifier."
            )
        }
        return "physical:" + canonical.lowercased()
    }

    public func discoverPhysicalDevices(host: String?) -> [PhysicalIOSDevice] {
        (try? queryPhysicalDevices(host: host)) ?? []
    }

    package func queryPhysicalDevices(host: String?) throws -> [PhysicalIOSDevice] {
        guard host == nil else { return [] }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-devicectl-\(UUID().uuidString).json", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        let spec = try buildListPhysicalDevicesCommand(outputPath: tempURL.path, host: nil)
        let out = try executor.execute(spec)
        guard out.exitCode == 0 else {
            throw LiveRuntimeError.unavailable("xcrun devicectl device discovery failed (exit \(out.exitCode)).")
        }
        let data = try Data(contentsOf: tempURL)
        return Self.parseDevicectlDevices(from: data)
    }

    private func probeDevicectl(host: String?) -> LiveToolProbe {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "xcrun", arguments: ["--find", "devicectl"]),
                host: host
            )
            let out = try executor.execute(spec)
            let path = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard out.exitCode == 0, !path.isEmpty else {
                return LiveToolProbe(tool: "xcrun devicectl", available: false)
            }
            return LiveToolProbe(tool: "xcrun devicectl", available: true, path: path)
        } catch {
            return LiveToolProbe(tool: "xcrun devicectl", available: false)
        }
    }

    // MARK: - Simulator Discovery & Selection Helpers (Public for Unit Tests)

    public struct BootedSimulatorDevice: Equatable, Hashable, Sendable {
        public let udid: String
        public let name: String
        public let state: String
        public let isIPhone: Bool
        public let family: AppleSimulatorFamily

        public init(udid: String, name: String, state: String, isIPhone: Bool, family: AppleSimulatorFamily = .iphone) {
            self.udid = udid
            self.name = name
            self.state = state
            self.isIPhone = isIPhone
            self.family = family
        }
    }

    /// Parses `xcrun simctl list devices booted -j` output into structured booted simulator records.
    /// Includes iPhone, iPad, Apple Watch (`watchOS`), and Apple TV (`tvOS`) simulators.
    public static func parseBootedSimulators(from data: Data) -> [BootedSimulatorDevice] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devicesMap = obj["devices"] as? [String: [[String: Any]]] else {
            return []
        }
        var found: [BootedSimulatorDevice] = []
        for (runtimeKey, runtimeDevices) in devicesMap {
            let lowerRuntime = runtimeKey.lowercased()
            let isWatchOS = lowerRuntime.contains("watchos")
            let isTVOS = lowerRuntime.contains("tvos")
            let isXROS = lowerRuntime.contains("xros")
            for dev in runtimeDevices {
                guard let udid = dev["udid"] as? String, !udid.isEmpty else { continue }
                let state = (dev["state"] as? String) ?? "Booted"
                guard state.caseInsensitiveCompare("Shutdown") != .orderedSame else { continue }
                let name = (dev["name"] as? String) ?? udid
                let deviceType = (dev["deviceTypeIdentifier"] as? String) ?? ""
                let family: AppleSimulatorFamily
                if isWatchOS {
                    family = .watchos
                } else if isTVOS {
                    family = .tvos
                } else if !isXROS && (deviceType.localizedCaseInsensitiveContains("iPad") || name.localizedCaseInsensitiveContains("iPad")) {
                    family = .ipad
                } else if !isXROS && (deviceType.localizedCaseInsensitiveContains("iPhone") || name.localizedCaseInsensitiveContains("iPhone")) {
                    family = .iphone
                } else {
                    family = .none
                }
                let isIPhone = family == .iphone
                found.append(BootedSimulatorDevice(udid: udid, name: name, state: state, isIPhone: isIPhone, family: family))
            }
        }
        return found.sorted { lhs, rhs in
            if lhs.isIPhone != rhs.isIPhone { return lhs.isIPhone }
            return lhs.name < rhs.name
        }
    }

    /// Selects the newest available iPhone simulator UDID from `xcrun simctl list devices available -j`.
    public static func selectNewestAvailableIPhoneUDID(from data: Data) -> String? {
        selectNewestAvailableSimulatorUDID(from: data, family: .iphone)
    }

    /// Selects the newest available iPhone or iPad simulator UDID from `xcrun simctl list devices available -j`.
    public static func selectNewestAvailableSimulatorUDID(from data: Data, preferIPad: Bool = false) -> String? {
        selectNewestAvailableSimulatorUDID(from: data, family: preferIPad ? .ipad : .iphone)
    }

    /// Selects the newest available Apple simulator UDID for iPhone, iPad, Apple Watch (`watchOS`), or Apple TV (`tvOS`).
    public static func selectNewestAvailableSimulatorUDID(
        from data: Data,
        family: AppleSimulatorFamily,
        excluding excludedUDIDs: Set<String> = []
    ) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let devicesMap = obj["devices"] as? [String: [[String: Any]]] else {
            return nil
        }

        struct Candidate {
            let udid: String
            let runtimeVersion: [Int]
            let isSpecialtyRuntime: Bool
            let rank: AdapterWorkflow.SimulatorRank
            let isStandardName: Bool
            let name: String
            let index: Int
        }

        let effectiveFamily: AppleSimulatorFamily = (family == .iphoneDuo) ? .iphone : family
        var candidates: [Candidate] = []
        for (runtimeKey, runtimeDevices) in devicesMap {
            guard let parsedRuntime = parseAppleRuntimeVersion(runtimeKey, family: effectiveFamily) else { continue }
            for (idx, dev) in runtimeDevices.enumerated() {
                if let available = dev["isAvailable"] as? Bool, !available { continue }
                guard let udid = dev["udid"] as? String, !udid.isEmpty,
                      !excludedUDIDs.contains(udid) else { continue }
                let name = (dev["name"] as? String) ?? ""
                let deviceType = (dev["deviceTypeIdentifier"] as? String) ?? ""
                let state = (dev["state"] as? String) ?? ""
                let matchesTargetFamily: Bool
                let isStandardName: Bool
                switch effectiveFamily {
                case .ipad:
                    matchesTargetFamily = deviceType.localizedCaseInsensitiveContains("iPad")
                        || name.localizedCaseInsensitiveContains("iPad")
                    isStandardName = name.hasPrefix("iPad")
                case .watchos:
                    matchesTargetFamily = deviceType.localizedCaseInsensitiveContains("Watch")
                        || name.localizedCaseInsensitiveContains("Watch")
                    isStandardName = name.hasPrefix("Apple Watch")
                case .tvos:
                    matchesTargetFamily = deviceType.localizedCaseInsensitiveContains("Apple-TV")
                        || deviceType.localizedCaseInsensitiveContains("AppleTV")
                        || name.localizedCaseInsensitiveContains("Apple TV")
                    isStandardName = name.hasPrefix("Apple TV")
                case .iphone, .iphoneDuo, .none:
                    matchesTargetFamily = deviceType.localizedCaseInsensitiveContains("iPhone")
                        || name.localizedCaseInsensitiveContains("iPhone")
                    isStandardName = name.hasPrefix("iPhone")
                }
                candidates.append(Candidate(
                    udid: udid,
                    runtimeVersion: parsedRuntime.version,
                    isSpecialtyRuntime: parsedRuntime.isSpecialty,
                    rank: AdapterWorkflow.simulatorRank(
                        family: matchesTargetFamily, booted: state.caseInsensitiveCompare("Booted") == .orderedSame
                    ),
                    isStandardName: isStandardName,
                    name: name,
                    index: idx
                ))
            }
        }

        guard !candidates.isEmpty else { return nil }
        let sorted = candidates.sorted { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank.rawValue > rhs.rank.rawValue }
            if lhs.runtimeVersion != rhs.runtimeVersion {
                return compareVersions(lhs.runtimeVersion, rhs.runtimeVersion) > 0
            }
            if lhs.isSpecialtyRuntime != rhs.isSpecialtyRuntime { return !lhs.isSpecialtyRuntime }
            if lhs.isStandardName != rhs.isStandardName { return lhs.isStandardName }
            if lhs.index != rhs.index { return lhs.index < rhs.index }
            return lhs.udid < rhs.udid
        }
        return sorted.first?.udid
    }

    /// Selects two distinct available iPhone simulator UDIDs for `iPhone Duo` paired orchestration.
    public static func selectIPhoneDuoUDIDs(from data: Data) -> (primary: String, secondary: String)? {
        guard let primary = selectNewestAvailableSimulatorUDID(from: data, family: .iphone),
              let secondary = selectNewestAvailableSimulatorUDID(from: data, family: .iphone, excluding: [primary]),
              primary.caseInsensitiveCompare(secondary) != .orderedSame else {
            return nil
        }
        return (primary, secondary)
    }

    /// Boots/reuses a paired 2-simulator `iPhone Duo` session and returns the paired `LiveSession` + `IPhoneDuoBinding`.
    public func startIPhoneDuo(options: LiveStartOptions) throws -> (session: LiveSession, binding: IPhoneDuoBinding) {
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let bundle = try options.bundleId.map(RuntimeInputSanitizer.validateBundleIdentifier)
        var commands: [String] = []
        let listAvailSpec = try buildListAvailableDevicesCommand(host: host)
        commands.append(listAvailSpec.displayString)
        let availOut = try executor.executeChecked(listAvailSpec)
        guard let pair = Self.selectIPhoneDuoUDIDs(from: availOut.stdout) else {
            throw LiveRuntimeError.invalidInput(
                "iPhone Duo requires at least two distinct available iPhone simulators on host '\(hostLabel)'."
            )
        }
        let primary = try ensureBootedSimulator(
            requestedDevice: pair.primary,
            posture: .phone,
            family: .iphone,
            host: host,
            commands: &commands
        )
        let secondary = try ensureBootedSimulator(
            requestedDevice: pair.secondary,
            posture: .phone,
            family: .iphone,
            host: host,
            commands: &commands
        )
        let binding = IPhoneDuoBinding(primaryUDID: primary, secondaryUDID: secondary, bothRunning: true)
        guard binding.isReady else {
            throw LiveRuntimeError.invalidInput("Unable to bind two distinct iPhone simulators for iPhone Duo.")
        }
        var metadata: [String: String] = [
            "simulator": primary,
            "secondarySimulator": secondary,
            "surfaceProfile": FaberSurfaceID.iphoneDuo.wireKey,
            "duoViewport": binding.viewport.map(String.init).joined(separator: "x"),
        ]
        metadata["bundleId"] = bundle
        let session = LiveSession(
            sessionId: "ios-duo-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .ios,
            device: primary,
            posture: .phone,
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
        return (session, binding)
    }

    /// Starts an Apple Watch (`watchOS`) or Apple TV (`tvOS`) or `iPad` simulator session directly.
    public func startSurface(_ surface: FaberSurfaceID, options: LiveStartOptions) throws -> LiveSession {
        if surface == .iphoneDuo {
            return try startIPhoneDuo(options: options).session
        }
        let family = surface.profile.simulatorFamily
        guard family != .none else {
            throw LiveRuntimeError.invalidInput("Surface '\(surface.wireKey)' is not a CoreSimulator surface.")
        }
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let bundle = try options.bundleId.map(RuntimeInputSanitizer.validateBundleIdentifier)
        var commands: [String] = []
        let device = try ensureBootedSimulator(
            requestedDevice: options.device,
            posture: surface == .ipad ? .tablet : (options.posture ?? .phone),
            family: family,
            host: host,
            commands: &commands
        )
        var metadata: [String: String] = [
            "simulator": device,
            "surfaceProfile": surface.wireKey,
        ]
        metadata["bundleId"] = bundle
        return LiveSession(
            sessionId: "\(surface.wireKey)-\(UUID().uuidString.prefix(8).lowercased())",
            platform: .ios,
            device: device,
            posture: surface == .ipad ? .tablet : (options.posture ?? .phone),
            host: hostLabel,
            status: "running",
            startedAt: ISO8601DateFormatter().string(from: Date()),
            metadata: metadata
        )
    }

    private static func parseAppleRuntimeVersion(_ runtimeKey: String, family: AppleSimulatorFamily) -> (version: [Int], isSpecialty: Bool)? {
        guard let prefix = family.runtimePrefix,
              let range = runtimeKey.range(of: prefix, options: .caseInsensitive) else {
            return nil
        }
        let suffix = String(runtimeKey[range.upperBound...])
        let parts = suffix.split(separator: "-")
        var numbers: [Int] = []
        var specialty = false
        for part in parts {
            if !specialty, let num = Int(part) {
                numbers.append(num)
            } else {
                specialty = true
            }
        }
        guard !numbers.isEmpty else { return nil }
        return (numbers, specialty)
    }

    private static func compareVersions(_ a: [Int], _ b: [Int]) -> Int {
        let count = max(a.count, b.count)
        for i in 0..<count {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va < vb ? -1 : 1 }
        }
        return 0
    }

    // MARK: - Private Helpers

    /// Ensures a simulator is booted and ready (`boot` + `bootstatus -b`) before capture/navigation.
    private func ensureBootedSimulator(
        requestedDevice: String?,
        posture: DevicePosture? = nil,
        family: AppleSimulatorFamily? = nil,
        host: String?,
        commands: inout [String],
        startup: MobileGuestStartup? = nil
    ) throws -> String {
        let targetFamily: AppleSimulatorFamily = family ?? (posture == .tablet ? .ipad : .iphone)
        let trimmedRequested = requestedDevice?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitDevice: String? = try {
            guard let trimmedRequested, !trimmedRequested.isEmpty, trimmedRequested != "booted" else {
                return nil
            }
            return try RuntimeInputSanitizer.validateDeviceIdentifier(trimmedRequested)
        }()

        let listBootedSpec = try buildListBootedDevicesCommand(host: host)
        commands.append(listBootedSpec.displayString)
        let bootedOut = try executor.execute(listBootedSpec)
        let bootedDevices = (bootedOut.exitCode == 0) ? Self.parseBootedSimulators(from: bootedOut.stdout) : []

        let candidate: BootedSimulatorDevice?
        if let explicitDevice {
            candidate = bootedDevices.first { $0.udid.caseInsensitiveCompare(explicitDevice) == .orderedSame }
        } else {
            switch targetFamily {
            case .ipad:
                candidate = bootedDevices.first { $0.family == .ipad || $0.name.localizedCaseInsensitiveContains("iPad") }
            case .watchos:
                candidate = bootedDevices.first { $0.family == .watchos }
            case .tvos:
                candidate = bootedDevices.first { $0.family == .tvos }
            case .iphone, .iphoneDuo, .none:
                candidate = bootedDevices.first(where: { $0.isIPhone }) ?? bootedDevices.first
            }
        }
        let plan = AdapterWorkflow.simulatorStart(
            specified: explicitDevice != nil, known: candidate != nil,
            ready: candidate?.state.caseInsensitiveCompare("Booted") == .orderedSame
        )
        switch plan {
        case .wait, .reuse:
            guard let candidate else { throw LiveRuntimeError.ioFailed("Missing booted simulator.") }
            if plan == .wait {
                let statusSpec = try buildBootStatusCommand(device: candidate.udid, host: host)
                commands.append(statusSpec.displayString)
                try executor.executeChecked(statusSpec)
            }
            return candidate.udid
        case .boot:
            guard let explicitDevice else { throw LiveRuntimeError.ioFailed("Missing requested simulator.") }
            try bootAndAwait(device: explicitDevice, host: host, commands: &commands, startup: startup)
            return explicitDevice
        case .discover: break
        }

        // No matching simulator booted: discover newest available simulator for targetFamily and boot headlessly.
        let listAvailSpec = try buildListAvailableDevicesCommand(host: host)
        commands.append(listAvailSpec.displayString)
        let availOut = try executor.executeChecked(listAvailSpec)
        guard let targetUDID = Self.selectNewestAvailableSimulatorUDID(from: availOut.stdout, family: targetFamily) else {
            let label: String = switch targetFamily {
            case .ipad: "iPad"
            case .watchos: "Apple Watch (watchOS)"
            case .tvos: "Apple TV (tvOS)"
            case .iphone, .iphoneDuo, .none: "iPhone"
            }
            throw LiveRuntimeError.invalidInput(
                "No booted or available \(label) simulator found via 'xcrun simctl list devices available -j' on host '\(host ?? "local")'."
            )
        }
        try bootAndAwait(device: targetUDID, host: host, commands: &commands, startup: startup)
        return targetUDID
    }

    private func bootAndAwait(device: String, host: String?, commands: inout [String], startup: MobileGuestStartup?) throws {
        let bootSpec = try buildBootCommand(device: device, host: host)
        commands.append(bootSpec.displayString)
        let bootOut = try executor.execute(bootSpec)
        // simctl boot exits 149 when already booted — treat that as idempotent success.
        guard AdapterWorkflow.guestAck(success: bootOut.exitCode == 0, already: bootOut.stderrString.localizedCaseInsensitiveContains("Booted")) else {
            throw LiveRuntimeError.commandFailed(
                command: bootSpec.displayString,
                exitCode: bootOut.exitCode,
                stderr: bootOut.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }
        // An already-booted reply may be a concurrent attach. Never claim it.
        if bootOut.exitCode == 0, UUID(uuidString: device) != nil, let startup {
            let shutdown = try buildShutdownCommand(device: device, host: host)
            let inventory = try SSHCommandBuilder.wrap(.init(executable: "xcrun",
                arguments: ["simctl", "list", "devices", "-j"]), host: host)
            startup.simulatorBooted { [executor] in
                struct Inventory: Decodable {
                    struct Device: Decodable { let udid, state: String }
                    let devices: [String: [Device]]
                }
                guard (try? executor.executeChecked(shutdown)) != nil else { return false }
                for _ in 0..<30 {
                    guard let data = try? executor.executeChecked(inventory).stdout,
                          let listing = try? JSONDecoder().decode(Inventory.self, from: data) else { return false }
                    let matches = listing.devices.values.joined().filter { $0.udid.caseInsensitiveCompare(device) == .orderedSame }
                    guard matches.count == 1 else { return false }
                    if matches.first?.state == "Shutdown" { return true }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                return false
            }
        }

        let statusSpec = try buildBootStatusCommand(device: device, host: host)
        commands.append(statusSpec.displayString)
        try executor.executeChecked(statusSpec)
    }

    private func probeSimctl(host: String?) -> LiveToolProbe {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: "xcrun", arguments: ["--find", "simctl"]),
                host: host
            )
            let out = try executor.execute(spec)
            let path = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
            guard out.exitCode == 0, !path.isEmpty else {
                return LiveToolProbe(tool: "xcrun simctl", available: false)
            }
            return LiveToolProbe(tool: "xcrun simctl", available: true, path: path)
        } catch {
            return LiveToolProbe(tool: "xcrun simctl", available: false)
        }
    }

    private func discoverSimulators(host: String?) -> [String] {
        do {
            let spec = try buildListBootedDevicesCommand(host: host)
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return Self.parseBootedSimulators(from: out.stdout)
                .map { "\($0.name) (\($0.udid))" }
                .sorted()
        } catch {
            return []
        }
    }

    private func resolveDevice(_ session: LiveSession?) throws -> String {
        guard let dev = session?.device, !dev.isEmpty else { return "booted" }
        return try RuntimeInputSanitizer.validateDeviceIdentifier(dev)
    }

    private func resolvedWDAURL(session: LiveSession?, host: String?) -> URL? {
        guard host == nil else { return nil }
        let candidate = session?.metadata["wdaURL"]
            ?? ProcessInfo.processInfo.environment["FABER_IOS_WDA_URL"]
        guard let candidate else { return nil }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else { return nil }
        return url
    }

    private func checkWDAStatus(baseURL: URL) -> Bool {
        (try? performWDARequest(method: "GET", url: baseURL.appendingPathComponent("status"), query: nil, body: nil)) != nil
    }

    private final class WDANetworkDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let wdaNetwork: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        return URLSession(configuration: config, delegate: WDANetworkDelegate(), delegateQueue: nil)
    }()

    func performWDARequest(
        method: String,
        url: URL,
        query: String? = nil,
        body: Data? = nil
    ) throws -> Data {
        var finalURL = url
        if let query, !query.isEmpty, var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            comps.query = query
            if let composed = comps.url { finalURL = composed }
        }
        if let wdaTransport {
            let (code, data) = try wdaTransport(method, finalURL, body)
            guard (200..<300).contains(code) else {
                throw LiveRuntimeError.commandFailed(
                    command: "\(method) \(finalURL.absoluteString)",
                    exitCode: Int32(code),
                    stderr: String(data: data, encoding: .utf8) ?? ""
                )
            }
            return data
        }

        final class ResponseBox: @unchecked Sendable {
            var data = Data()
            var statusCode = 0
            var error: Error?
        }
        let box = ResponseBox()
        let sem = DispatchSemaphore(value: 0)
        // XCTest may still be attaching to a freshly booted simulator after
        // /status becomes ready. Allow the initial request to finish once.
        let timeout: TimeInterval = method == "POST" && finalURL.lastPathComponent == "session" ? 20 : 8
        var req = URLRequest(url: finalURL, timeoutInterval: timeout)
        req.httpMethod = method
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let task = Self.wdaNetwork.dataTask(with: req) { data, response, err in
            box.data = data ?? Data()
            box.statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            box.error = err
            sem.signal()
        }
        task.resume()
        guard sem.wait(timeout: .now() + timeout + 1) == .success else {
            task.cancel()
            throw LiveRuntimeError.ioFailed("WebDriverAgent request timed out.")
        }
        if let err = box.error {
            throw LiveRuntimeError.ioFailed("WebDriverAgent request failed: \(err.localizedDescription)")
        }
        guard (200..<300).contains(box.statusCode) else {
            throw LiveRuntimeError.commandFailed(
                command: "\(method) \(finalURL.absoluteString)",
                exitCode: Int32(box.statusCode),
                stderr: String(data: box.data, encoding: .utf8) ?? ""
            )
        }
        return box.data
    }

    private static func wdaCacheKey(_ baseURL: URL) -> String {
        baseURL.standardized.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    private func cachedOrStartWDASession(_ baseURL: URL) throws -> (sessionBase: URL, fromCache: Bool) {
        let key = Self.wdaCacheKey(baseURL)
        if let cached = wdaSessionCache.get(key) {
            return (cached, true)
        }
        let fresh = try startWDASession(baseURL)
        wdaSessionCache.set(key, sessionBase: fresh)
        return (fresh, false)
    }

    @discardableResult
    func closeWDASession(_ sessionBase: URL) -> Bool {
        wdaSessionCache.removeAll(matchingSession: sessionBase)
        do {
            _ = try performWDARequest(method: "DELETE", url: sessionBase)
            return true
        } catch {
            return false
        }
    }

    func closeCachedWDASessions(for baseURL: URL? = nil) {
        let sessions: [URL]
        if let baseURL {
            sessions = wdaSessionCache.remove(key: Self.wdaCacheKey(baseURL)).map { [$0] } ?? []
        } else {
            sessions = wdaSessionCache.takeAll()
        }
        for sessionBase in sessions {
            _ = try? performWDARequest(method: "DELETE", url: sessionBase)
        }
    }

    func withOneShotWDASession<T>(_ baseURL: URL, _ body: (URL) throws -> T) throws -> T {
        let sessionBase = try startWDASession(baseURL)
        defer { _ = closeWDASession(sessionBase) }
        return try body(sessionBase)
    }

    func executeWDAInput(action: LiveInputAction, baseURL: URL, sessionBase existing: URL? = nil) throws -> String {
        if let existing {
            return try sendWDAInput(action: action, sessionBase: existing)
        }
        let key = Self.wdaCacheKey(baseURL)
        let (sessionBase, fromCache) = try cachedOrStartWDASession(baseURL)
        do {
            return try sendWDAInput(action: action, sessionBase: sessionBase)
        } catch LiveRuntimeError.commandFailed(_, let statusCode, let stderr)
            where fromCache && Self.isInvalidWDASessionResponse(statusCode: statusCode, stderr: stderr) {
            _ = wdaSessionCache.remove(key: key, matching: sessionBase)
            let refreshed = try startWDASession(baseURL)
            wdaSessionCache.set(key, sessionBase: refreshed)
            return try sendWDAInput(action: action, sessionBase: refreshed)
        }
    }

    func wdaViewport(_ sessionBase: URL) throws -> (width: Double, height: Double) {
        struct Viewport: Decodable {
            struct Size: Decodable { let width, height: Double }
            let value: Size
        }
        let url = sessionBase.appending(path: "window/size")
        let data: Data
        do {
            data = try performWDARequest(method: "GET", url: url)
        } catch LiveRuntimeError.commandFailed(_, 404, let payload) {
            // A route change can invalidate the old application window. Retry
            // only the read and only for the W3C stale-element response.
            struct Response: Decodable {
                struct Value: Decodable { let error: String }
                let value: Value
            }
            guard (try? JSONDecoder().decode(Response.self, from: Data(payload.utf8)))?.value.error
                    == "stale element reference" else {
                throw LiveRuntimeError.commandFailed(command: "GET " + url.absoluteString, exitCode: 404, stderr: payload)
            }
            Thread.sleep(forTimeInterval: 0.25)
            data = try performWDARequest(method: "GET", url: url)
        }
        let size = try JSONDecoder().decode(Viewport.self, from: data).value
        guard (1...65535).contains(size.width), (1...65535).contains(size.height) else {
            throw LiveRuntimeError.ioFailed("Invalid WDA window size.")
        }
        return (size.width, size.height)
    }

    func startWDASession(_ baseURL: URL) throws -> URL {
        let sessionData = try performWDARequest(
            method: "POST",
            url: baseURL.appendingPathComponent("session"),
            body: Data(#"{"capabilities":{}}"#.utf8)
        )
        let sessionObj = try? JSONSerialization.jsonObject(with: sessionData) as? [String: Any]
        let sessionID = (sessionObj?["sessionId"] as? String)
            ?? ((sessionObj?["value"] as? [String: Any])?["sessionId"] as? String)
        guard let sessionID, UUID(uuidString: sessionID) != nil ||
                sessionID.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil else {
            throw LiveRuntimeError.ioFailed("WebDriverAgent returned no valid XCTest session.")
        }
        return baseURL.appendingPathComponent("session").appendingPathComponent(sessionID)
    }

    private func sendWDAInput(action: LiveInputAction, sessionBase: URL) throws -> String {
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("iOS WDA tap requires numeric --x and --y coordinates.")
            }
            let endpoint = sessionBase.appendingPathComponent("wda/tap")
            let body = try JSONSerialization.data(withJSONObject: ["x": x, "y": y])
            _ = try performWDARequest(method: "POST", url: endpoint, body: body)
            return "POST \(endpoint.absoluteString)"
        case .type(let text, _):
            let clean = try RuntimeInputSanitizer.validateTextInput(text)
            let endpoint = sessionBase.appendingPathComponent("wda/keys")
            let chars = clean.map { String($0) }
            let body = try JSONSerialization.data(withJSONObject: ["value": chars])
            _ = try performWDARequest(method: "POST", url: endpoint, body: body)
            return "POST \(endpoint.absoluteString)"
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateTextInput(name)
            // UINavigationController goes back with a leading-edge swipe.
            // XCUIDevice has no physical "back" button on iOS.
            if clean.lowercased() == "back" {
                let size = try wdaViewport(sessionBase)
                return try sendWDAInput(action: .swipe(x1: 0, y1: size.height / 2,
                    x2: size.width * 0.85, y2: size.height / 2, durationMs: 100), sessionBase: sessionBase)
            }
            let textKeys = ["return": "\n", "enter": "\n", "space": " ", "tab": "\t", "backspace": "\u{8}"]
            if let value = textKeys[clean.lowercased()] {
                let endpoint = sessionBase.appendingPathComponent("wda/keys")
                let body = try JSONSerialization.data(withJSONObject: ["value": [value]])
                _ = try performWDARequest(method: "POST", url: endpoint, body: body)
                return "POST \(endpoint.absoluteString)"
            }
            let endpoint = sessionBase.appendingPathComponent("wda/pressButton")
            let body = try JSONSerialization.data(withJSONObject: ["name": clean])
            _ = try performWDARequest(method: "POST", url: endpoint, body: body)
            return "POST \(endpoint.absoluteString)"
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            let endpoint = sessionBase.appendingPathComponent("wda/dragfromtoforduration")
            let sec = Double(max(50, durationMs ?? 300)) / 1000.0
            let body = try JSONSerialization.data(withJSONObject: [
                "fromX": x1, "fromY": y1, "toX": x2, "toY": y2, "duration": sec,
            ])
            _ = try performWDARequest(method: "POST", url: endpoint, body: body)
            return "POST \(endpoint.absoluteString)"
        case .posture, .wait:
            throw LiveRuntimeError.invalidInput("Action '\(action.actionName)' is handled natively without WDA.")
        }
    }

    private static func nativeSimulatorWindowAXTree(maxDepth: Int) -> LiveAXNode? {
        #if canImport(ApplicationServices) && canImport(AppKit)
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.iphonesimulator").first?.processIdentifier else {
            return nil
        }
        let appElem = AXUIElementCreateApplication(pid)
        return readAXElement(appElem, depth: 1, maxDepth: maxDepth)
        #else
        return nil
        #endif
    }

    #if canImport(ApplicationServices) && canImport(AppKit)
    private static func readAXElement(_ elem: AXUIElement, depth: Int, maxDepth: Int) -> LiveAXNode {
        func stringAttr(_ attr: CFString) -> String {
            var val: CFTypeRef?
            guard AXUIElementCopyAttributeValue(elem, attr, &val) == .success else { return "" }
            return (val as? String) ?? ""
        }
        var bounds = LiveAXBounds(x: 0, y: 0, width: 0, height: 0)
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &posRef) == .success,
           AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let posAX = posRef, CFGetTypeID(posAX) == AXValueGetTypeID(),
           let sizeAX = sizeRef, CFGetTypeID(sizeAX) == AXValueGetTypeID() {
            var pt = CGPoint.zero
            var sz = CGSize.zero
            AXValueGetValue(unsafeDowncast(posAX, to: AXValue.self), .cgPoint, &pt)
            AXValueGetValue(unsafeDowncast(sizeAX, to: AXValue.self), .cgSize, &sz)
            bounds = LiveAXBounds(x: Int(pt.x.rounded()), y: Int(pt.y.rounded()), width: Int(sz.width.rounded()), height: Int(sz.height.rounded()))
        }
        var enabled = true
        var enRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXEnabledAttribute as CFString, &enRef) == .success, let b = enRef as? Bool {
            enabled = b
        }
        var focused = false
        var focRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(elem, kAXFocusedAttribute as CFString, &focRef) == .success, let b = focRef as? Bool {
            focused = b
        }
        var childNodes: [LiveAXNode] = []
        if depth < maxDepth {
            var chRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXChildrenAttribute as CFString, &chRef) == .success,
               let arr = chRef as? [AXUIElement] {
                childNodes = arr.prefix(64).map { readAXElement($0, depth: depth + 1, maxDepth: maxDepth) }
            }
        }
        let title = stringAttr(kAXTitleAttribute as CFString)
        let desc = stringAttr(kAXDescriptionAttribute as CFString)
        let valStr = stringAttr(kAXValueAttribute as CFString)
        return LiveAXNode(
            automationId: stringAttr(kAXIdentifierAttribute as CFString),
            name: !title.isEmpty ? title : (!desc.isEmpty ? desc : valStr),
            controlType: stringAttr(kAXRoleAttribute as CFString),
            bounds: bounds,
            isEnabled: enabled,
            hasKeyboardFocus: focused,
            children: childNodes
        )
    }
    #endif
}
