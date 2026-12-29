#if canImport(ApplicationServices)
import ApplicationServices
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Darwin
import FaberProtocol
import Foundation
import Synchronization

/// Tier 3 HarmonyOS NEXT live surface adapter using Huawei DevEco Studio 6.1+ Emulator CLI
/// (`Emulator -start <name>`, `Emulator -stop <name>`, `Emulator -list`) and `hdc`
/// (`aa start -U`, `uitest uiInput click/inputText`, `uitest screenCap -p`, dark mode setting),
/// with SSH remote-host delegation (`--host <ssh-alias>`).
public struct HarmonyOSLiveAdapter: LiveSurfaceAdapter, MobileStartupAdapter {
    public let platform: LivePlatform = .harmony
    public let isImplemented: Bool = true
    public let executor: any RuntimeCommandExecutor
    public let emulatorBootWaitMilliseconds: Int
    public let bootTimeoutSeconds: TimeInterval
    public let bootPollIntervalMilliseconds: Int

    public static let defaultEmulatorName = "Huawei_Phone"
    public static let emulatorLaunchEnvironment: [String: String] = [
        "QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM": "1"
    ]
    private static let remoteSnapshotPath = "/data/local/tmp/faber-harmony-capture.png"

    public init(
        executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
        emulatorBootWaitMilliseconds: Int = 2500,
        bootTimeoutSeconds: TimeInterval = 60.0,
        bootPollIntervalMilliseconds: Int = 500
    ) {
        self.executor = executor
        self.emulatorBootWaitMilliseconds = max(0, emulatorBootWaitMilliseconds)
        self.bootTimeoutSeconds = max(0.05, bootTimeoutSeconds)
        self.bootPollIntervalMilliseconds = max(5, bootPollIntervalMilliseconds)
    }

    private var installation: MobileTargetInstallation? {
        guard executor is ProcessCommandExecutor else { return nil }
        return try? MobileTargetInstallation.load(platform: .harmony)
    }

    private func tool(_ name: String, host: String?) -> String {
        guard host == nil, let installation else { return name }
        return (name == "hdc" ? installation.hdc : installation.emulator) ?? name
    }

    private func probeHDC(_ prober: ToolProber, host: String?) -> LiveToolProbe {
        let executable = tool("hdc", host: host)
        if executable == "hdc" { return prober.probeTool("hdc", versionArgs: ["-v"], host: host) }
        return LiveToolProbe(tool: "hdc", available: FileManager.default.isExecutableFile(atPath: executable), path: executable)
    }

    public func probe(host: String?) -> LiveCapabilityStatus {
        let prober = ToolProber(executor: executor)
        let hostLabel = normalizedHostLabel(host)
        let hdcProbe = probeHDC(prober, host: host)
        let emuInfo = inspectHarmonyEmulator(prober: prober, host: host)
        let emulatorProbe = emuInfo.toolProbe

        let hdcTargets = hdcProbe.available ? discoverHDCTargets(host: host) : []
        let emulators = (emulatorProbe.available && emuInfo.supportsHeadlessCLI)
            ? discoverEmulators(host: host)
            : discoverDeployedHVDs(host: host)
        var devices: [String] = hdcTargets
        devices.append(contentsOf: emulators.map { "emulator:\($0)" })

        let note: String = {
            if !hdcProbe.available && !emulatorProbe.available {
                return "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or delegate via --host <remote-host>."
            }
            if !hdcTargets.isEmpty {
                if hdcProbe.available && emulatorProbe.available && emuInfo.supportsHeadlessCLI {
                    return "DevEco Studio headless Emulator + HDC ready (targets: \(hdcTargets.joined(separator: ", ")))."
                }
                return "HDC ready for connected HarmonyOS NEXT targets (\(hdcTargets.joined(separator: ", ")))."
            }
            if emulatorProbe.available && !emuInfo.supportsHeadlessCLI {
                let verLabel = emuInfo.sdkPackageVersion ?? "pre-6.1"
                let imageNote = emuInfo.installedSystemImages.isEmpty
                    ? ""
                    : " Installed system image(s): \(emuInfo.installedSystemImages.joined(separator: ", "))."
                return "DevEco Studio Emulator \(verLabel) is GUI-only (lacks `-start`/`-list` CLI added in DevEco Studio 6.1+, and DevEco 5.0.3 does not support HarmonyOS 5.0.5 API 17 standalone launch).\(imageNote) Upgrade DevEco Studio to 6.1+ (or boot a device/emulator connected to `hdc list targets`, or delegate via `--host <remote-host>`)."
            }
            if emulators.isEmpty {
                return "HDC installed, but no HarmonyOS target or DevEco Emulator connected ('hdc list targets' returned [Empty])."
            }
            return "DevEco Emulator available (\(emulators.joined(separator: ", "))); no HarmonyOS target currently booted ('hdc list targets' empty)."
        }()

        let available = hdcProbe.available && (hdcTargets.contains(where: Self.isLocalEmulatorTarget)
            || (emuInfo.supportsHeadlessCLI && !emulators.isEmpty))

        return LiveCapabilityStatus(
            platform: .harmony,
            tier: platform.tier,
            available: available,
            implemented: true,
            host: hostLabel,
            tools: [hdcProbe, emulatorProbe],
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
        guard options.launchArgs?.isEmpty != false else {
            throw LiveRuntimeError.invalidInput("HarmonyOS runner does not support custom launchArgs during session start.")
        }
        let host = normalizedRemoteHost(options.host)
        let hostLabel = try host.map(RuntimeInputSanitizer.validateRemoteHost) ?? "local"
        let selector = try options.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let explicitPhysical = selector?.hasPrefix("physical:") == true
        let managed = selector?.hasPrefix("emulator:") == true
        let requestedDevice: String? = {
            if explicitPhysical, let selector {
                return String(selector.dropFirst("physical:".count))
            }
            if managed, let selector {
                return String(selector.dropFirst("emulator:".count))
            }
            return selector
        }()
        let posture = options.posture ?? .phone

        let prober = ToolProber(executor: executor)
        let hdcProbe = probeHDC(prober, host: host)
        let emuInfo = inspectHarmonyEmulator(prober: prober, host: host)
        let emulatorProbe = emuInfo.toolProbe
        let hdcTargets = hdcProbe.available ? discoverHDCTargets(host: host) : []

        var metadata: [String: String] = [:]
        metadata["bundleId"] = try options.bundleId.map(RuntimeInputSanitizer.validateBundleIdentifier)
        if explicitPhysical {
            guard let target = requestedDevice, !target.isEmpty,
                  !Self.isLocalEmulatorTarget(target) else {
                throw LiveRuntimeError.invalidInput("Cannot bind HarmonyOS emulator target as a physical device.")
            }
            guard hdcTargets.contains(target) else {
                throw LiveRuntimeError.unavailable("Requested physical HarmonyOS device '\(target)' is not connected in 'hdc list targets'.")
            }
            metadata["deviceClass"] = "physical"
            metadata["target"] = target
            if [.folded, .halfOpen, .unfolded].contains(posture) {
                try verifyPhysicalPosture(posture, target: target, host: host)
            }
            return LiveSession(sessionId: "harmony-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .harmony, device: target, posture: posture, host: hostLabel,
                status: "running", startedAt: ISO8601DateFormatter().string(from: Date()), metadata: metadata)
        }
        if host == nil {
            metadata["hdc"] = installation?.hdc
            metadata["emulator"] = installation?.emulator
        }
        func session(_ device: String, isPhysical: Bool = false) throws -> LiveSession {
            if isPhysical {
                metadata["deviceClass"] = "physical"
            }
            metadata["target"] = device
            if [.folded, .halfOpen, .unfolded].contains(posture), isPhysical {
                try verifyPhysicalPosture(posture, target: device, host: host)
            }
            let result = LiveSession(sessionId: "harmony-\(UUID().uuidString.prefix(8).lowercased())",
                platform: .harmony, device: device, posture: posture, host: hostLabel,
                status: "running", startedAt: ISO8601DateFormatter().string(from: Date()), metadata: metadata)
            if [.folded, .halfOpen, .unfolded].contains(posture), !isPhysical {
                _ = try input(action: .posture(posture), session: result)
            }
            return result
        }
        let emulator = hdcTargets.first(where: Self.isLocalEmulatorTarget)
        switch AdapterWorkflow.mobileStart(
            specified: requestedDevice != nil, managed: managed,
            present: requestedDevice.map(hdcTargets.contains) ?? false, emulator: emulator != nil
        ) {
        case .selected:
            guard let requestedDevice else { throw LiveRuntimeError.ioFailed("Missing HarmonyOS target.") }
            return try session(requestedDevice, isPhysical: !Self.isLocalEmulatorTarget(requestedDevice))
        case .emulator:
            guard let emulator else { throw LiveRuntimeError.ioFailed("Missing HarmonyOS emulator.") }
            return try session(emulator)
        case .discover, .managed: break
        }
        switch AdapterWorkflow.bootCapability(
            tool: hdcProbe.available, emulator: emulatorProbe.available, headless: emuInfo.supportsHeadlessCLI
        ) {
        case .launch: break
        case .guiOnly: throw guiOnlyEmulatorError(emuInfo: emuInfo, hostLabel: hostLabel)
        case .noTool:
            throw LiveRuntimeError.missingTool(
                platform: .harmony,
                tool: "hdc",
                detail: "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or configure a remote HarmonyOS host in ~/.config/faber/runners.json."
            )
        case .unavailable:
            throw LiveRuntimeError.invalidInput(
                "No HarmonyOS device connected ('hdc list targets' returned [Empty]) and DevEco Emulator is unavailable on '\(hostLabel)'."
            )
        }

        let discoveredEmulators = discoverEmulators(host: host)
        guard let emulatorName = requestedDevice ?? discoveredEmulators.first, discoveredEmulators.contains(emulatorName) else {
            throw LiveRuntimeError.invalidInput(
                "No HarmonyOS device connected ('hdc list targets' empty) and no configured HarmonyOS emulator found ('Emulator -list' empty) on '\(hostLabel)'."
            )
        }
        guard let port = (10000...16555).filter({ !hdcTargets.contains("127.0.0.1:\($0)") }).randomElement()
        else { throw LiveRuntimeError.ioFailed("No available local HarmonyOS emulator port.") }
        // DevEco 6.1.1 accepts -hdcPort but rejects the newer -noWindow
        // and -instance commands. Never infer optional flags from the version.
        let noWindow = emuInfo.flags.contains("-noWindow")
        let startSpec = try buildStartEmulatorCommand(emulatorName: emulatorName, host: host, hdcPort: port,
                                                       noWindow: noWindow)
        var arguments = ["-start", emulatorName] + (noWindow ? ["-noWindow"] : []) + ["-hdcPort", String(port)]
        if host == nil, let root = installation?.sdkRoot { arguments += ["-imageRoot", root] }
        let command = RuntimeCommandSpec(
            executable: tool("Emulator", host: host),
            arguments: arguments,
            environment: Self.emulatorLaunchEnvironment,
            timeout: bootTimeoutSeconds
        )
        try startup.launch(command, detached: startSpec, host: host, executor: executor)
        let hideSession = (host == nil && executor is ProcessCommandExecutor)
            ? startup.launchedProcessIdentifier.map { pid in
                HarmonyOSWindowHider.WatchSession(
                    pid: pid,
                    timeout: nil,
                    keepWatching: true,
                    onOutcome: { outcome in
                        guard outcome.isFailure else { return }
                        FaberErrorLog.log(
                            level: .warn,
                            source: .daemon,
                            component: "adapter.harmony.headless",
                            platform: "harmony",
                            errorCode: "HARMONY_WINDOW_HIDE_FAILED",
                            message: "HarmonyOS emulator window hiding reported '\(outcome.rawValue)' for pid=\(pid).",
                            remediation: outcome.remediation
                        )
                    }
                )
            }
            : nil
        let bootedTarget: String
        do {
            bootedTarget = try waitForBootedHDCTarget(
                emulatorName: emulatorName, startCommand: startSpec.displayString,
                host: host, expected: "127.0.0.1:\(port)")
        } catch {
            hideSession?.stop()
            throw error
        }
        if let hideSession {
            // Read prior async failure and execute hideNowIfNeeded under operationLock atomically
            // so a background poll cannot race between reading priorFailure and hiding.
            let snapshot = hideSession.hideNowCapturingState()
            let effective: HarmonyOSWindowHider.HideOutcome
            if snapshot.immediate == .hidden || snapshot.immediate.isFailure {
                effective = snapshot.immediate
            } else if let priorFailure = snapshot.priorFailure {
                effective = priorFailure
            } else {
                effective = snapshot.immediate
            }
            if effective == .alreadyHidden {
                metadata["headlessHideOutcome"] = snapshot.isRunning ? "watching" : HideOutcomeAlias.alreadyHidden
            } else {
                metadata["headlessHideOutcome"] = effective.rawValue
            }
            metadata["headlessHideCount"] = String(snapshot.hiddenCount)
            if effective.isFailure {
                let warning = "HarmonyOS emulator window hiding failed (\(effective.rawValue)): \(effective.remediation)"
                metadata["headlessHideWarning"] = warning
                FaberErrorLog.log(
                    level: .warn,
                    source: .daemon,
                    component: "adapter.harmony.headless",
                    platform: "harmony",
                    errorCode: "HARMONY_WINDOW_HIDE_FAILED",
                    message: warning,
                    remediation: effective.remediation
                )
            }
        }
        metadata["emulatorName"] = emulatorName
        if emuInfo.flags.isSuperset(of: ["-instance", "-foldedState"]) {
            metadata["foldControl"] = "emulator"
        }
        metadata["startCommand"] = host == nil ? command.displayString : startSpec.displayString
        do {
            return try session(bootedTarget)
        } catch {
            hideSession?.stop()
            throw error
        }
    }

    /// DevEco connects via local TCP. Never mistake an attached handset for a newly booted emulator.
    public static func isLocalEmulatorTarget(_ target: String) -> Bool {
        guard let match = target.wholeMatch(of: /127\.0\.0\.1:([1-9][0-9]{0,4})/) else { return false }
        return UInt16(match.1) != nil
    }

    public func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
        let cleanHost = try normalizedRemoteHost(host).map(RuntimeInputSanitizer.validateRemoteHost)
        let prober = ToolProber(executor: executor)
        let emulator = inspectHarmonyEmulator(prober: prober, host: cleanHost)
        let names = emulator.supportsHeadlessCLI ? discoverEmulators(host: cleanHost) : []
        if names.count == 1, let emuName = names.first {
            let spec = try buildStopEmulatorCommand(emulatorName: emuName, host: cleanHost)
            try executor.executeChecked(spec)
            let note = "Stopped HarmonyOS NEXT headless emulator session '\(sessionId)' (\(emuName))."
            return LiveActionReceipt(
                ok: true,
                platform: .harmony,
                sessionId: sessionId,
                action: "stop",
                detail: note,
                commands: [spec.displayString]
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .harmony,
            sessionId: sessionId,
            action: "stop",
            detail: "Detached HarmonyOS NEXT live session '\(sessionId)'.",
            commands: []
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
        let target = try resolveConnectedTarget(requestedTarget: session?.device, host: host)
        var executed: [String] = []

        if let theme {
            let themeSpec = try buildThemeCommand(target: target, theme: theme, host: host)
            executed.append(themeSpec.displayString)
            try executor.executeChecked(themeSpec)
        }

        let rawBundleId = session?.metadata["bundleId"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? session?.metadata["expectedApp"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleId: String? = (rawBundleId?.isEmpty == false) ? rawBundleId : nil
        let navSpec = try buildDeepLinkCommand(target: target, url: deepLink, host: host, bundleId: bundleId)
        executed.append(navSpec.displayString)
        let navResult = try executor.executeChecked(navSpec)
        let navOutput = (navResult.stdoutString + "\n" + navResult.stderrString)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerOutput = navOutput.lowercased()
        let unavailableMarkers = ["not installed", "bundle not found", "ability not found", "does not exist", "can not find"]
        let failureMarkers = ["error:", "failed to", "unable to", "exception", "denied", "invalid parameter", "unknown option", "no_op", "unrouted"]
        if unavailableMarkers.contains(where: lowerOutput.contains) {
            throw LiveRuntimeError.unavailable(
                "HarmonyOS NEXT target failed to launch route '\(route.id)': \(navOutput.isEmpty ? "target app or ability not installed" : navOutput)"
            )
        }
        if failureMarkers.contains(where: lowerOutput.contains) {
            throw LiveRuntimeError.commandFailed(
                command: navSpec.displayString,
                exitCode: navResult.exitCode == 0 ? 1 : navResult.exitCode,
                stderr: navOutput
            )
        }
        guard lowerOutput.contains("start ability successfully") || lowerOutput.contains("ability started") else {
            throw LiveRuntimeError.commandFailed(
                command: navSpec.displayString,
                exitCode: navResult.exitCode == 0 ? 1 : navResult.exitCode,
                stderr: navOutput.isEmpty ? "aa start returned empty output (unconfirmed launch / NO_OP)" : navOutput
            )
        }

        return LiveActionReceipt(
            ok: true,
            platform: .harmony,
            sessionId: session?.sessionId,
            action: "navigate",
            detail: "Opened HarmonyOS NEXT deep link '\(deepLink)' (route=\(route.id)).",
            commands: executed
        )
    }

    public func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
        let host = sessionHost(session)
        let target = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
            ?? resolveConnectedTarget(requestedTarget: nil, host: host)

        if case .wait(let ms) = action {
            return executeWaitAction(milliseconds: ms, session: session, surfaceLabel: "HarmonyOS NEXT surface")
        }

        var commands: [String] = []
        if case .posture(let posture) = action {
            guard let name = session?.metadata["emulatorName"], let target, Self.isLocalEmulatorTarget(target) else {
                throw LiveRuntimeError.invalidInput("A bound DevEco emulator is required to change posture.")
            }
            let usesShellExitMarker = session?.metadata["foldControl"] != "emulator"
            let command: RuntimeCommandSpec
            if usesShellExitMarker {
                command = try displayFoldCommand(target: target, posture: posture, host: host)
            } else {
                command = try buildFoldCommand(emulatorName: name, posture: posture, host: host)
            }
            let result = try executor.executeChecked(command)
            let output = (result.stdoutString + "\n" + result.stderrString).lowercased()
            if ["illegal", "unknown option", "not supported"].contains(where: output.contains) {
                throw LiveRuntimeError.unavailable(
                    "Unsupported foldable posture '\(posture.rawValue)': the HarmonyOS guest rejected the posture change."
                )
            }
            guard !["denied", "failed", "error:"].contains(where: output.contains)
            else { throw LiveRuntimeError.ioFailed("The guest rejected the HarmonyOS posture change.") }
            if usesShellExitMarker {
                guard let guestRC = Self.parseShellExitStatusMarker(result.stdoutString) else {
                    throw LiveRuntimeError.ioFailed(
                        "HarmonyOS posture command did not report an exit status marker (\(Self.postureExitStatusMarker)<rc>)."
                    )
                }
                guard guestRC == 0 else {
                    throw LiveRuntimeError.commandFailed(
                        command: command.displayString,
                        exitCode: guestRC,
                        stderr: result.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
            }
            try verifyPosture(posture, target: target, host: host)
            return LiveActionReceipt(ok: true, platform: .harmony, sessionId: session?.sessionId,
                action: action.actionName, detail: "Confirmed \(posture.rawValue).", commands: [command.displayString])
        }
        if case .type(let text, let targetLabel?) = action,
           !targetLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let treeReceipt = try axTree(maxDepth: 8, session: session)
            commands.append(contentsOf: treeReceipt.commands)
            guard let node = treeReceipt.tree.findTarget(targetLabel) else {
                throw LiveRuntimeError.invalidInput(
                    "HarmonyOS target '\(targetLabel)' not found in live layout tree ('uitest dumpLayout')."
                )
            }
            let pt = node.bounds.centerPoint
            let focusSpec = try buildInputCommand(
                target: target,
                action: .tap(x: pt.x, y: pt.y, target: nil),
                host: host
            )
            commands.append(focusSpec.displayString)
            try executor.executeChecked(focusSpec)
            let clean = try Self.validateHarmonyInputText(text)
            let quoted = SSHCommandBuilder.shellQuote(clean)
            let typeSpec = try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "inputText", "\(Int(pt.x.rounded()))", "\(Int(pt.y.rounded()))", quoted],
                host: host
            )
            commands.append(typeSpec.displayString)
            try executor.executeChecked(typeSpec)
            return LiveActionReceipt(
                ok: true,
                platform: .harmony,
                sessionId: session?.sessionId,
                action: action.actionName,
                detail: "Focused '\(targetLabel)' (\(Int(pt.x.rounded())),\(Int(pt.y.rounded()))) and typed text on HarmonyOS NEXT.",
                commands: commands
            )
        }

        let spec = try buildInputCommand(target: target, action: action, host: host)
        commands.append(spec.displayString)
        try executor.executeChecked(spec)

        return LiveActionReceipt(
            ok: true,
            platform: .harmony,
            sessionId: session?.sessionId,
            action: action.actionName,
            detail: "Executed HarmonyOS NEXT '\(action.actionName)' command.",
            commands: commands
        )
    }

    /// Queries HarmonyOS NEXT UI hierarchy via `hdc shell uitest dumpLayout`.
    public func axTree(
        maxDepth: Int? = nil,
        session: LiveSession?
    ) throws -> LiveAXTreeReceipt {
        let target = try resolveConnectedTarget(requestedTarget: session?.device, host: sessionHost(session))
        let host = sessionHost(session)
        let depth = max(1, min(16, maxDepth ?? 8))
        let remoteLayout = "/data/local/tmp/faber-layout-\(UUID().uuidString.prefix(8).lowercased()).json"
        let dumpSpec = try buildAXTreeCommand(target: target, remotePath: remoteLayout, host: host)
        let out = try executor.executeChecked(dumpSpec)
        let cleanRemote = try? buildHDCCommand(target: target, args: ["shell", "rm", "-f", remoteLayout], host: host)
        if let cleanRemote { _ = try? executor.execute(cleanRemote) }
        let tree = try Self.parseUITestLayoutJSON(out.stdout, maxDepth: depth)
        return LiveAXTreeReceipt(
            ok: true,
            platform: .harmony,
            host: normalizedHostLabel(host),
            process: target,
            title: session?.metadata["routeId"],
            tree: tree,
            commands: [dumpSpec.displayString]
        )
    }

    public func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
        let requestedTarget = try session?.device.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let host = sessionHost(session)
        let prober = ToolProber(executor: executor)
        let hdcProbe = probeHDC(prober, host: host)
        guard hdcProbe.available else {
            throw LiveRuntimeError.missingTool(
                platform: .harmony,
                tool: "hdc",
                detail: "Install Huawei DevEco Studio SDK (`hdc` and `Emulator`) or configure a remote HarmonyOS host in ~/.config/faber/runners.json."
            )
        }

        var commands: [String] = []
        let activeTargets = discoverHDCTargets(host: host)
        let target: String
        if let requestedTarget {
            guard activeTargets.contains(requestedTarget) else {
                throw LiveRuntimeError.ioFailed("The registered HarmonyOS target disconnected.")
            }
            target = requestedTarget
        } else if let existing = activeTargets.first(where: Self.isLocalEmulatorTarget) {
            target = existing
        } else {
            let live = try start(options: LiveStartOptions(host: host))
            guard let device = live.device, Self.isLocalEmulatorTarget(device) else {
                throw LiveRuntimeError.ioFailed("Cannot bind HarmonyOS capture to a local emulator.")
            }
            target = device
            if let start = live.metadata["startCommand"] { commands.append(start) }
        }

        let remoteShot = "/data/local/tmp/faber-harmony-\(UUID().uuidString.prefix(8).lowercased()).png"
        let snapSpec = try buildSnapshotCommand(target: target, remotePath: remoteShot, host: host)
        commands.append(snapSpec.displayString)
        try executor.executeChecked(snapSpec)

        let outURL = URL(fileURLWithPath: outputPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var byteCount = 0
        if host == nil {
            let recvSpec = try buildFileRecvCommand(target: target, remotePath: remoteShot, localPath: outputPath, host: nil)
            commands.append(recvSpec.displayString)
            let recvOut = try executor.execute(recvSpec)
            let recvSize = ((try? FileManager.default.attributesOfItem(atPath: outputPath))?[.size] as? NSNumber)?.intValue ?? 0
            if recvOut.exitCode == 0 && recvSize > 0 {
                byteCount = recvSize
            }
        }

        if byteCount == 0 {
            let pullSpec = try buildPullSnapshotCommand(target: target, remotePath: remoteShot, host: host)
            commands.append(pullSpec.displayString)
            let pullOut = try executor.executeChecked(pullSpec)
            let snapshotData = Self.sanitizePulledSnapshotData(pullOut.stdout)
            do {
                try snapshotData.write(to: outURL, options: .atomic)
                byteCount = snapshotData.count
            } catch {
                throw LiveRuntimeError.ioFailed("Failed writing HarmonyOS NEXT screenshot to '\(outputPath)': \(error.localizedDescription)")
            }
        }

        if let rmSpec = try? buildHDCCommand(target: target, args: ["shell", "rm", "-f", remoteShot], host: host) {
            _ = try? executor.execute(rmSpec)
        }

        return LiveCaptureReceipt(
            ok: true,
            platform: .harmony,
            routeId: session?.metadata["routeId"],
            theme: session?.metadata["theme"].flatMap(LiveTheme.parse),
            fixture: session?.metadata["fixture"],
            outputPath: outputPath,
            bytes: byteCount,
            commands: commands
        )
    }

    // MARK: - Command Builders (Public for Deterministic Unit Tests)

    /// Launches a HarmonyOS Emulator 6.1+ instance (`Emulator -start <name>`) detached in the
    /// background so `ProcessCommandExecutor` does not deadlock waiting for the long-running
    /// emulator process to exit. Note: Emulator 6.1.1.200 does not accept `-headLess` or `-streamOutput`.
    public func buildStartEmulatorCommand(emulatorName: String, host: String?, hdcPort: Int? = nil,
                                          noWindow: Bool = false) throws -> RuntimeCommandSpec {
        let safeName = try RuntimeInputSanitizer.validateDeviceIdentifier(emulatorName)
        let executable = tool("Emulator", host: host)
        let program = executable == "Emulator" ? executable : SSHCommandBuilder.shellQuote(executable)
        var options = noWindow ? " -noWindow" : ""
        if let hdcPort {
            guard (10000...16555).contains(hdcPort) else { throw LiveRuntimeError.invalidInput("Invalid DevEco hdc port.") }
            options += " -hdcPort \(hdcPort)"
            if host == nil, let sdkRoot = installation?.sdkRoot { options += " -imageRoot " + SSHCommandBuilder.shellQuote(sdkRoot) }
        }
        let script = "nohup \(program) -start \(SSHCommandBuilder.shellQuote(safeName))\(options) >/dev/null 2>&1 </dev/null &"
        let local = RuntimeCommandSpec(
            executable: "/bin/sh",
            arguments: ["-c", script],
            environment: Self.emulatorLaunchEnvironment,
            timeout: bootTimeoutSeconds
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildStopEmulatorCommand(emulatorName: String, host: String?) throws -> RuntimeCommandSpec {
        let safeName = try RuntimeInputSanitizer.validateDeviceIdentifier(emulatorName)
        let local = RuntimeCommandSpec(
            executable: tool("Emulator", host: host),
            arguments: ["-stop", safeName]
        )
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildHDCCommand(target: String?, args: [String], host: String?) throws -> RuntimeCommandSpec {
        try buildHDCCommand(target: target, args: args, host: host, timeout: nil)
    }

    func buildHDCCommand(target: String?, args: [String], host: String?, timeout: TimeInterval?) throws -> RuntimeCommandSpec {
        var fullArgs: [String] = []
        if let target, !target.isEmpty {
            let safeTarget = try RuntimeInputSanitizer.validateDeviceIdentifier(target)
            fullArgs += ["-t", safeTarget]
        }
        fullArgs.append(contentsOf: args)
        let local = RuntimeCommandSpec(executable: tool("hdc", host: host), arguments: fullArgs, timeout: timeout)
        return try SSHCommandBuilder.wrap(local, host: host)
    }

    public func buildConnectWiFiCommand(endpoint: String, host: String?) throws -> RuntimeCommandSpec {
        let safe = try AndroidLiveAdapter.validateWiFiEndpoint(endpoint)
        return try buildHDCCommand(target: nil, args: ["tconn", safe], host: host)
    }

    public func connectWiFi(endpoint: String, host: String?) throws -> LiveActionReceipt {
        let spec = try buildConnectWiFiCommand(endpoint: endpoint, host: host)
        let out = try executor.executeChecked(spec)
        let detail = out.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = "\(detail)\n\(out.stderrString)".lowercased()
        if combined.contains("failed to connect")
            || combined.contains("unable to connect")
            || combined.contains("fail") {
            let errText = detail.isEmpty ? out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines) : detail
            throw LiveRuntimeError.commandFailed(
                command: spec.displayString,
                exitCode: out.exitCode,
                stderr: errText
            )
        }
        return LiveActionReceipt(
            ok: true,
            platform: .harmony,
            action: "connect",
            detail: detail,
            commands: [spec.displayString]
        )
    }

    /// Parses `hdc list targets` output into non-emulator physical HarmonyOS targets.
    public static func parsePhysicalHDCTargets(from stdout: String) -> [DiscoveredPhysicalDevice] {
        parseHDCTargets(stdout)
            .filter { !isLocalEmulatorTarget($0) }
            .map { target in
                let transport: DeviceTransport = target.contains(":") ? .wifiHDC : .usb
                return DiscoveredPhysicalDevice(
                    platform: .harmony,
                    serial: target,
                    name: target,
                    transport: transport,
                    state: "connected"
                )
            }
    }

    public func discoverPhysicalDevices(host: String?) -> [DiscoveredPhysicalDevice] {
        guard let spec = try? buildHDCCommand(target: nil, args: ["list", "targets"], host: host),
              let out = try? executor.execute(spec),
              out.exitCode == 0 else {
            return []
        }
        return Self.parsePhysicalHDCTargets(from: out.stdoutString)
    }

    public func buildDeepLinkCommand(
        target: String?,
        url: String,
        host: String?,
        bundleId: String? = nil,
        ability: String = "EntryAbility"
    ) throws -> RuntimeCommandSpec {
        let safeURL = try RuntimeInputSanitizer.validateDeepLink(url)
        var args = ["shell", "aa", "start"]
        if let rawBundle = bundleId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawBundle.isEmpty {
            let safeBundle = try RuntimeInputSanitizer.validateBundleIdentifier(rawBundle)
            let safeAbility = try RuntimeInputSanitizer.validateDeviceIdentifier(ability)
            args += ["-a", safeAbility, "-b", safeBundle]
        }
        args += ["-U", safeURL]
        return try buildHDCCommand(
            target: target,
            args: args,
            host: host
        )
    }

    public func buildThemeCommand(target: String?, theme: LiveTheme, host: String?) throws -> RuntimeCommandSpec {
        let modeValue = theme == .dark ? "dark" : "light"
        return try buildHDCCommand(
            target: target,
            args: ["shell", "param", "set", "persist.sys.darkmode", modeValue],
            host: host
        )
    }

    public func buildInstallCommand(target: String?, hapPath: String, host: String?) throws -> RuntimeCommandSpec {
        let cleanPath = try RuntimeInputSanitizer.validateArtifactPath(hapPath)
        return try buildHDCCommand(
            target: target,
            args: ["install", cleanPath],
            host: host
        )
    }

    public func buildInputCommand(target: String?, action: LiveInputAction, host: String?) throws -> RuntimeCommandSpec {
        switch action {
        case .tap(let x, let y, _):
            guard let x, let y else {
                throw LiveRuntimeError.invalidInput("HarmonyOS tap requires numeric --x and --y coordinates.")
            }
            return try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "click", "\(Int(x.rounded()))", "\(Int(y.rounded()))"],
                host: host
            )
        case .type(let text, _):
            let clean = try Self.validateHarmonyInputText(text)
            let quoted = SSHCommandBuilder.shellQuote(clean)
            return try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "inputText", "0", "0", quoted],
                host: host
            )
        case .key(let name):
            let clean = try RuntimeInputSanitizer.validateKeyName(name)
            return try buildHDCCommand(
                target: target,
                args: ["shell", "uitest", "uiInput", "keyEvent", clean],
                host: host
            )
        case .swipe(let x1, let y1, let x2, let y2, let durationMs):
            var args = [
                "shell", "uitest", "uiInput", "swipe",
                "\(Int(x1.rounded()))", "\(Int(y1.rounded()))",
                "\(Int(x2.rounded()))", "\(Int(y2.rounded()))",
            ]
            if let durationMs {
                let speed = max(200, min(40_000, durationMs))
                args.append("\(speed)")
            }
            return try buildHDCCommand(target: target, args: args, host: host)
        case .posture(let posture):
            let foldMode: String = switch posture {
            case .phone, .folded: "2"
            case .halfOpen: "3"
            case .unfolded, .tablet, .desktop: "1"
            }
            return try buildHDCCommand(
                target: target,
                args: ["shell", Self.appendShellExitStatusMarker("hidumper -s DisplayManagerService -a -foldmode \(foldMode)")],
                host: host
            )
        case .wait:
            throw LiveRuntimeError.invalidInput("Wait action is handled natively without HDC.")
        }
    }

    /// Captures a native PNG screenshot on HarmonyOS NEXT via `hdc shell uitest screenCap -p <remotePath>`.
    /// (`snapshot_display -f` on HarmonyOS 5.0.5 rejects `.png` and requires `.jpeg`, whereas `uitest screenCap -p`
    /// writes a direct lossless RGBA PNG.)
    public func buildSnapshotCommand(target: String?, remotePath: String, host: String?) throws -> RuntimeCommandSpec {
        try buildHDCCommand(
            target: target,
            args: ["shell", "uitest", "screenCap", "-p", remotePath],
            host: host
        )
    }

    public func buildPullSnapshotCommand(target: String?, remotePath: String, host: String?) throws -> RuntimeCommandSpec {
        try buildHDCCommand(
            target: target,
            args: ["shell", "cat", remotePath],
            host: host
        )
    }

    public func buildFileRecvCommand(
        target: String?,
        remotePath: String,
        localPath: String,
        host: String?
    ) throws -> RuntimeCommandSpec {
        try buildHDCCommand(
            target: target,
            args: ["file", "recv", remotePath, localPath],
            host: host
        )
    }

    public func buildAXTreeCommand(
        target: String?,
        remotePath: String = "/data/local/tmp/faber-layout.json",
        host: String?
    ) throws -> RuntimeCommandSpec {
        let quotedPath = SSHCommandBuilder.shellQuote(remotePath)
        return try buildHDCCommand(
            target: target,
            args: ["shell", "uitest dumpLayout -p \(quotedPath) >/dev/null && cat \(quotedPath)"],
            host: host
        )
    }

    /// Parses HarmonyOS `uitest dumpLayout` JSON tree into unified `LiveAXNode`.
    public static func parseUITestLayoutJSON(_ data: Data, maxDepth: Int = 8) throws -> LiveAXNode {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}") else {
            throw LiveRuntimeError.ioFailed("HarmonyOS uitest dumpLayout output did not contain JSON.")
        }
        let jsonData = Data(trimmed[start...end].utf8)
        guard let obj = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw LiveRuntimeError.ioFailed("Failed to decode HarmonyOS uitest dumpLayout JSON.")
        }

        func convert(_ item: [String: Any]) -> LiveAXNode {
            let attrs = (item["attributes"] as? [String: Any]) ?? item
            let id = (attrs["id"] as? String) ?? (attrs["accessibilityId"] as? String) ?? ""
            let text = (attrs["text"] as? String) ?? (attrs["description"] as? String) ?? ""
            let type = (attrs["type"] as? String) ?? "Component"
            let enabledStr = (attrs["enabled"] as? String)?.lowercased()
            let enabled = enabledStr.map { $0 != "false" && $0 != "0" } ?? ((attrs["enabled"] as? Bool) ?? true)
            let focusedStr = (attrs["focused"] as? String)?.lowercased()
            let focused = focusedStr.map { $0 == "true" || $0 == "1" } ?? ((attrs["focused"] as? Bool) ?? false)
            let boundsStr = (attrs["bounds"] as? String) ?? ""
            let bounds = AndroidLiveAdapter.parseUIAutomatorBounds(boundsStr)
            let flags = ["clickable", "longClickable", "scrollable", "checkable", "editable"].compactMap { attrs[$0] }
            let interactive = flags.contains { ($0 as? Bool) == true || ($0 as? String) == "true" }
            let rawChildren = (item["children"] as? [[String: Any]]) ?? []
            return LiveAXNode(
                automationId: id,
                name: text,
                controlType: type,
                bounds: bounds,
                isEnabled: enabled,
                hasKeyboardFocus: focused,
                isInteractive: flags.isEmpty ? nil : interactive,
                children: rawChildren.map(convert)
            )
        }
        return convert(obj).clipped(toMaxDepth: maxDepth)
    }

    private func resolveConnectedTarget(requestedTarget: String?, host: String?) throws -> String? {
        let cleanReq = try requestedTarget.map(RuntimeInputSanitizer.validateDeviceIdentifier)
        let active = discoverHDCTargets(host: host)
        let emulator = active.first(where: Self.isLocalEmulatorTarget)
        switch AdapterWorkflow.connectedDevice(
            specified: cleanReq != nil, present: cleanReq.map(active.contains) ?? false,
            emulator: emulator != nil, physical: !active.isEmpty
        ) {
        case .selected: return cleanReq
        case .emulator: return emulator
        case .disconnected:
            throw LiveRuntimeError.ioFailed("The registered HarmonyOS target disconnected.")
        case .physicalOnly, .missing:
            throw LiveRuntimeError.ioFailed("No local HarmonyOS emulator is connected.")
        }
    }

    // MARK: - Private Helpers

    /// Parses `sdk-pkg.json` alongside Huawei DevEco Studio's `Emulator` binary to extract its version.
    public static func parseEmulatorSDKPackageVersion(_ data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pkgData = root["data"] as? [String: Any],
              let version = pkgData["version"] as? String
        else {
            return nil
        }
        let trimmed = version.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Returns `true` if the probed `Emulator` binary supports DevEco Studio 6.1+ CLI flags
    /// (`-list`, `-start <name>`, `-stop <name>`). Pre-6.1 binaries (e.g. 5.0.3.405)
    /// reject `-version`/`-list`/`-start` with `Unknown option` and only offer a GUI Cocoa window.
    public static func isHeadlessCLISupported(versionOutput: String?, sdkPackageVersion: String?) -> Bool {
        let output = (versionOutput ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !["unknown option", "unrecognized option", "unsupported", "android emulator", "error:"]
            .contains(where: { output.contains($0) }) else { return false }

        func supported(_ version: String) -> Bool {
            guard let match = version.wholeMatch(of: /([0-9]+)\.([0-9]+)(?:\.[0-9]+){0,3}/),
                  let major = Int(match.1), let minor = Int(match.2) else { return false }
            return major > 6 || (major == 6 && minor >= 1)
        }
        if let sdkPackageVersion, !supported(sdkPackageVersion) { return false }
        if let match = output.wholeMatch(of: /(?:(?:harmonyos|deveco(?: studio)?)\s+)?(?:emulator\s*)?(?:version\s*)?:?\s*([0-9]+(?:\.[0-9]+)+)/) {
            return supported(String(match.1))
        }
        // A valid package is sufficient only if the version probe was absent.
        // Never let it conceal malformed or conflicting executable output.
        if output.isEmpty { return sdkPackageVersion != nil }
        guard cliFlags(output).isSuperset(of: ["-list", "-start"]) else { return false }
        // Help with no version cannot establish that a 6.1+ SDK is installed.
        // A version on the executable must also agree with the package floor.
        let versions = output.matches(of: /(?:^|\b(?:deveco(?: studio)?|emulator)(?: emulator)?(?: version)?[ \t]*:?[ \t]*)([0-9][^\s,;]*)/)
        if versions.isEmpty { return sdkPackageVersion != nil }
        return versions.allSatisfy { supported(String($0.1)) }
    }

    public static func cliFlags(_ help: String) -> Set<String> {
        Set(help.split(whereSeparator: { $0.isWhitespace || "[],|:<>()=".contains($0) })
            .filter { $0.hasPrefix("-") }.map(String.init))
    }

    public func buildFoldCommand(emulatorName: String, posture: DevicePosture, host: String?) throws -> RuntimeCommandSpec {
        let name = try RuntimeInputSanitizer.validateDeviceIdentifier(emulatorName)
        let value: String
        switch posture {
        case .folded: value = "close"
        case .halfOpen: value = "half-open"
        case .unfolded: value = "open"
        default: throw LiveRuntimeError.invalidInput("Expected folded, half-open or unfolded.")
        }
        return try SSHCommandBuilder.wrap(.init(executable: tool("Emulator", host: host),
            arguments: ["-instance", name, "-foldedState", value]), host: host)
    }

    static let postureExitStatusMarker = "__FABER_RC__="

    private static func validateHarmonyInputText(_ text: String) throws -> String {
        let clean = try RuntimeInputSanitizer.validateTextInput(text)
        guard !clean.unicodeScalars.contains(where: { $0.value == 0x0A || $0.value == 0x0D }) else {
            throw LiveRuntimeError.invalidInput("HarmonyOS text input must not contain newline or carriage return characters.")
        }
        return clean
    }

    static func appendShellExitStatusMarker(_ command: String) -> String {
        "\(command); printf '\\n\(postureExitStatusMarker)%s\\n' $?"
    }

    /// Parses the exit code emitted by `; printf '\n__FABER_RC__=%s\n' $?` at the end of a guest shell command.
    /// Fails closed (`nil`) if the marker is missing, malformed, or duplicated with conflicting values.
    static func parseShellExitStatusMarker(_ output: String) -> Int32? {
        var parsed: Int32?
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix(postureExitStatusMarker) else { continue }
            let codeText = String(line.dropFirst(postureExitStatusMarker.count))
            guard !codeText.isEmpty,
                  codeText.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let code = Int32(codeText) else {
                return nil
            }
            if let existing = parsed, existing != code {
                return nil
            }
            parsed = code
        }
        return parsed
    }

    /// Older DevEco builds expose fold simulation through the guest's display
    /// service. Only dispatch a switch advertised by this guest, never an
    /// adjacent option such as -yy (expand both axes of a tri-fold).
    private func displayFoldCommand(target: String, posture: DevicePosture, host: String?) throws -> RuntimeCommandSpec {
        let flag: String
        switch posture {
        case .folded: flag = "-p"
        case .halfOpen: flag = "-z"
        case .unfolded: flag = "-y"
        default: throw LiveRuntimeError.invalidInput("Expected folded, half-open or unfolded.")
        }
        let args = ["shell", "hidumper", "-s", "DisplayManagerService"]
        let help = try executor.executeChecked(buildHDCCommand(target: target, args: args, host: host))
        guard Self.cliFlags(help.stdoutString).contains(flag) else {
            throw LiveRuntimeError.unavailable(
                "Unsupported foldable posture '\(posture.rawValue)': this HarmonyOS guest does not advertise the requested fold control (\(flag))."
            )
        }
        let shellCommand = Self.appendShellExitStatusMarker("hidumper -s DisplayManagerService -a \(flag)")
        return try buildHDCCommand(target: target, args: ["shell", shellCommand], host: host)
    }

    static func hasFoldStateField(_ output: String) -> Bool {
        output.lowercased().split(whereSeparator: \.isNewline).contains { line in
            line.wholeMatch(of: /\s*(?:display)?fold\s*status\s*[:=].*/) != nil
        }
    }

    static func observedPosture(_ output: String) -> DevicePosture? {
        var observed: DevicePosture?
        for line in output.lowercased().split(whereSeparator: \.isNewline) {
            // New services distinguish physical hardware from display state.
            // Reading PhysicalFoldStatus alone cannot verify the simulated UI.
            guard let row = line.wholeMatch(of: /\s*(?:display)?fold\s*status\s*[:=]\s*(\S+)\s*/) else { continue }
            let value: DevicePosture
            switch row.1 {
            case "expand", "expanded", "1": value = .unfolded
            case "folded", "2": value = .folded
            case "half_fold", "half_folded", "3": value = .halfOpen
            default: return nil
            }
            if let observed, observed != value { return nil }
            observed = value
        }
        return observed
    }

    func verifyPhysicalPosture(_ posture: DevicePosture, target: String, host: String?) throws {
        let spec = try buildHDCCommand(target: target, args: ["shell", "hidumper", "-s", "DisplayManagerService", "-a", "-a"], host: host)
        let output: RuntimeCommandOutput
        do {
            output = try executor.execute(spec)
        } catch {
            throw LiveRuntimeError.unavailable(
                "Cannot verify posture '\(posture.rawValue)' on physical HarmonyOS device '\(target)': \(error.localizedDescription)"
            )
        }
        guard output.exitCode == 0 else {
            throw LiveRuntimeError.unavailable(
                "Cannot verify posture '\(posture.rawValue)' on physical HarmonyOS device '\(target)': hidumper exited \(output.exitCode)."
            )
        }
        guard let current = Self.observedPosture(output.stdoutString) else {
            if !Self.hasFoldStateField(output.stdoutString) {
                throw LiveRuntimeError.unavailable(
                    "Unsupported foldable posture '\(posture.rawValue)': physical HarmonyOS device '\(target)' did not report foldable posture state via hidumper."
                )
            }
            throw LiveRuntimeError.unavailable(
                "Physical HarmonyOS device '\(target)' reported an ambiguous or unknown foldable posture state via hidumper (requested '\(posture.rawValue)')."
            )
        }
        guard current == posture else {
            throw LiveRuntimeError.unavailable(
                "Physical HarmonyOS device '\(target)' is currently '\(current.rawValue)', not requested '\(posture.rawValue)'. Physically adjust the device; emulator posture controls are not used on hardware."
            )
        }
    }

    func verifyPosture(_ posture: DevicePosture, target: String, host: String?) throws {
        let spec = try buildHDCCommand(target: target, args: ["shell", "hidumper", "-s", "DisplayManagerService", "-a", "-a"], host: host)
        let deadline = Date().addingTimeInterval(min(4, bootTimeoutSeconds))
        repeat {
            let text = try executor.executeChecked(spec).stdoutString
            guard let current = Self.observedPosture(text) else {
                if !Self.hasFoldStateField(text) {
                    throw LiveRuntimeError.unavailable(
                        "Unsupported foldable posture '\(posture.rawValue)': DevEco guest did not report foldable posture state."
                    )
                }
                throw LiveRuntimeError.ioFailed(
                    "DevEco guest reported an ambiguous or unknown foldable posture state."
                )
            }
            if current == posture { return }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        throw LiveRuntimeError.ioFailed("DevEco did not confirm the requested foldable posture.")
    }

    private struct HarmonyEmulatorInspection {
        let toolProbe: LiveToolProbe
        let supportsHeadlessCLI: Bool
        let sdkPackageVersion: String?
        let installedSystemImages: [String]
        var flags: Set<String> = []
    }

    private func guiOnlyEmulatorError(emuInfo: HarmonyEmulatorInspection, hostLabel: String) -> LiveRuntimeError {
        let ver = emuInfo.sdkPackageVersion ?? "pre-6.1"
        let imgDetail = emuInfo.installedSystemImages.isEmpty
            ? ""
            : " Installed system image(s): \(emuInfo.installedSystemImages.joined(separator: ", "))."
        return LiveRuntimeError.invalidInput(
            "Refusing to launch GUI-only DevEco Studio Emulator \(ver) on '\(hostLabel)' (no `-start`/`-list` CLI support; 'hdc list targets' returned [Empty]).\(imgDetail) Upgrade DevEco Studio to 6.1+ for API 17 CLI launch, boot an emulator/device connected via `hdc`, or configure a remote `--host`."
        )
    }

    private func inspectHarmonyEmulator(prober: ToolProber, host: String?) -> HarmonyEmulatorInspection {
        let baseProbe = probeHarmonyEmulator(prober: prober, host: host)
        guard baseProbe.available else {
            return HarmonyEmulatorInspection(
                toolProbe: baseProbe,
                supportsHeadlessCLI: false,
                sdkPackageVersion: nil,
                installedSystemImages: []
            )
        }

        var sdkVersion: String?
        var images: [String] = []
        if host == nil, let rawPath = baseProbe.path {
            let resolvedURL = URL(fileURLWithPath: rawPath).resolvingSymlinksInPath()
            let sdkPkgURL = resolvedURL.deletingLastPathComponent().appendingPathComponent("sdk-pkg.json")
            if let data = try? Data(contentsOf: sdkPkgURL) {
                sdkVersion = Self.parseEmulatorSDKPackageVersion(data)
            }
            images = discoverLocalHarmonySystemImages()
        }

        let headlessOK = Self.isHeadlessCLISupported(
            versionOutput: baseProbe.version,
            sdkPackageVersion: sdkVersion
        )

        let displayVersion: String? = {
            if !headlessOK {
                let ver = sdkVersion ?? "pre-6.1"
                return "\(ver) (GUI-only; headless CLI requires DevEco Studio 6.1+)"
            }
            return sdkVersion ?? baseProbe.version
        }()

        let enrichedProbe = LiveToolProbe(
            tool: baseProbe.tool,
            available: baseProbe.available,
            path: baseProbe.path,
            version: displayVersion
        )
        return HarmonyEmulatorInspection(
            toolProbe: enrichedProbe,
            supportsHeadlessCLI: headlessOK,
            sdkPackageVersion: sdkVersion,
            installedSystemImages: images,
            flags: Self.cliFlags(baseProbe.version ?? "")
        )
    }

    private func discoverLocalHarmonySystemImages() -> [String] {
        let fm = FileManager.default
        let root = FaberEnvironment.userHarmonySystemImagesDirectory
        guard let versions = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var found: [String] = []
        for verDir in versions.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let targets = try? fm.contentsOfDirectory(at: verDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for targetDir in targets.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let infoURL = targetDir.appendingPathComponent("info.json")
                if let data = try? Data(contentsOf: infoURL),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let api = obj["apiVersion"] as? String {
                    found.append("\(verDir.lastPathComponent)/\(targetDir.lastPathComponent) (API \(api))")
                } else {
                    found.append("\(verDir.lastPathComponent)/\(targetDir.lastPathComponent)")
                }
            }
        }
        return found
    }

    private func discoverDeployedHVDs(host: String?) -> [String] {
        guard host == nil else { return [] }
        let fm = FileManager.default
        let deployedRoot: URL = {
            if let env = ProcessInfo.processInfo.environment["HarmonyOS_HVD_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !env.isEmpty {
                return URL(fileURLWithPath: env, isDirectory: true)
            }
            return FaberEnvironment.userHarmonyOSEmulatorDeployedDirectory
        }()
        guard let entries = try? fm.contentsOfDirectory(at: deployedRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries
            .filter { fm.fileExists(atPath: $0.appendingPathComponent("config.ini").path) }
            .map(\.lastPathComponent)
            .sorted()
    }

    /// Probes for Huawei DevEco Studio's `Emulator` binary while rejecting macOS APFS case-insensitive
    /// collisions with Android SDK's lowercase `emulator` binary.
    private func probeHarmonyEmulator(prober: ToolProber, host: String?) -> LiveToolProbe {
        let executable = tool("Emulator", host: host)
        let probe = executable == "Emulator"
            ? prober.probeTool("Emulator", versionArgs: [], host: host)
            : LiveToolProbe(tool: "Emulator", available: FileManager.default.isExecutableFile(atPath: executable), path: executable)
        guard probe.available else { return probe }
        if let path = probe.path {
            if path.localizedCaseInsensitiveContains("/android/sdk/") {
                return LiveToolProbe(tool: "Emulator", available: false)
            }
            if host == nil, FileManager.default.fileExists(atPath: path) {
                let canonical = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? path
                if URL(fileURLWithPath: canonical).lastPathComponent != "Emulator" {
                    return LiveToolProbe(tool: "Emulator", available: false)
                }
            } else if URL(fileURLWithPath: path).lastPathComponent != "Emulator" {
                return LiveToolProbe(tool: "Emulator", available: false)
            }
        }
        // ToolProber normally keeps only the first line and ignores the exit
        // status. A failed CLI query cannot qualify a GUI-only executable, even
        // when an adjacent package or the first line advertises a new version.
        let args = executable == "Emulator" ? ["-version"] : ["-help"]
        guard let path = probe.path,
              let command = try? SSHCommandBuilder.wrap(.init(executable: path, arguments: args), host: host),
              let result = try? executor.execute(command), result.exitCode == 0 else {
            return LiveToolProbe(tool: "Emulator", available: true, path: probe.path, version: "unsupported")
        }
        let evidence = [result.stdoutString, result.stderrString].joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !evidence.localizedCaseInsensitiveContains("android emulator") else {
            return LiveToolProbe(tool: "Emulator", available: false)
        }
        return LiveToolProbe(tool: "Emulator", available: true, path: path,
                             version: evidence.isEmpty ? "unsupported" : evidence)
    }

    /// Parses `hdc list targets` stdout, discarding `[Empty]`, `[W]`/`[E]`/`[I]`/`[D]`/`[F]`
    /// diagnostic log lines (such as `[W][...] FreeChannelContinue handle->data is nullptr`),
    /// `Fail`/`Error` status lines, and any line that is not a valid device identifier.
    public static func parseHDCTargets(_ stdout: String) -> [String] {
        var seen = Set<String>()
        var targets: [String] = []
        for rawLine in stdout.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("[") { continue }
            let lower = line.lowercased()
            if lower == "empty" || lower.hasPrefix("fail") || lower.hasPrefix("error") {
                continue
            }
            guard let valid = try? RuntimeInputSanitizer.validateDeviceIdentifier(line) else {
                continue
            }
            if seen.insert(valid).inserted {
                targets.append(valid)
            }
        }
        return targets
    }

    /// The CLI may return a JSON device array or one HVD name per line.
    public static func emulatorNames(_ text: String) -> [String] {
        if let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)) {
            let items = (value as? [Any]) ?? (value as? [String: Any])?["devices"] as? [Any] ?? []
            return items.compactMap { item in
                let row = item as? [String: Any]
                guard let name = (item as? String) ?? row?["name"] as? String ?? row?["deviceName"] as? String,
                      !name.contains(":") else { return nil }
                return try? RuntimeInputSanitizer.validateDeviceIdentifier(name)
            }
        }
        return parseHDCTargets(text).filter { !$0.contains(":") }
    }

    /// Strips any leading `hdc` stdout warning lines emitted before the PNG magic header
    /// when pulling screenshots via `hdc shell cat`.
    public static func sanitizePulledSnapshotData(_ data: Data) -> Data {
        let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        if data.starts(with: pngMagic) {
            return data
        }
        if let range = data.range(of: pngMagic) {
            return Data(data[range.lowerBound...])
        }
        return data
    }

    private func waitForBootedHDCTarget(
        emulatorName: String,
        startCommand: String,
        host: String?,
        expected: String
    ) throws -> String {
        if let target = pollForHDCTarget(host: host, expected: expected) {
            return target
        }
        throw LiveRuntimeError.commandFailed(
            command: startCommand,
            exitCode: 1,
            stderr: "Timed out waiting for HarmonyOS Emulator '\(emulatorName)' to register with `hdc list targets`."
        )
    }

    private func pollForHDCTarget(host: String?, expected: String) -> String? {
        let deadline = Date().addingTimeInterval(bootTimeoutSeconds)
        func candidate() -> String? {
            let remaining = max(0.05, deadline.timeIntervalSinceNow)
            return discoverHDCTargets(host: host, timeout: remaining).contains(expected) ? expected : nil
        }
        if let target = candidate() { return target }
        guard emulatorBootWaitMilliseconds > 0 else {
            return nil
        }
        while Date() < deadline {
            Thread.sleep(forTimeInterval: Double(bootPollIntervalMilliseconds) / 1000.0)
            if Date() >= deadline { break }
            if let target = candidate() { return target }
        }
        return nil
    }

    public func discoverHDCTargets(host: String?) -> [String] {
        discoverHDCTargets(host: host, timeout: nil)
    }

    func discoverHDCTargets(host: String?, timeout: TimeInterval?) -> [String] {
        do {
            let spec = try buildHDCCommand(target: nil, args: ["list", "targets"], host: host, timeout: timeout)
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return Self.parseHDCTargets(out.stdoutString)
        } catch {
            return []
        }
    }

    private func discoverEmulators(host: String?) -> [String] {
        do {
            let spec = try SSHCommandBuilder.wrap(
                RuntimeCommandSpec(executable: tool("Emulator", host: host), arguments: ["-list"]),
                host: host
            )
            let out = try executor.execute(spec)
            guard out.exitCode == 0 else { return [] }
            return Self.emulatorNames(out.stdoutString)
        } catch {
            return []
        }
    }
}

/// Backward-compatible alias for callers referencing `HarmonyLiveAdapter`.
public typealias HarmonyLiveAdapter = HarmonyOSLiveAdapter
private enum HideOutcomeAlias {
    static let alreadyHidden = HarmonyOSWindowHider.HideOutcome.alreadyHidden.rawValue
}

/// PID-scoped macOS window hider for DevEco Studio's Qt5 Cocoa `Emulator` process.
/// When launched with `QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM=1`, `Emulator` avoids
/// foreground app transformation; setting `kAXHiddenAttribute = true` on that exact PID's
/// `AXUIElement` requests hiding its onscreen windows while HDC remains active.
/// Accessibility permission is required; live multi-frame non-black rendering and zero Dock/window
/// visibility must be verified on a real DevEco host (unit tests cover only the bridge contract).
public enum HarmonyOSWindowHider {
    public static let defaultWatchTimeout: TimeInterval = 30.0

    public enum HideOutcome: String, Equatable, Sendable {
        case hidden
        case alreadyHidden = "already_hidden"
        case cancelled
        case accessibilityNotTrusted = "accessibility_not_trusted"
        case axHideFailed = "ax_hide_failed"
        case windowEnumerationFailed = "window_enumeration_failed"
        case invalidPID = "invalid_pid"
        case processExited = "process_exited"
        case timedOut = "timed_out"

        public var isFailure: Bool {
            switch self {
            case .accessibilityNotTrusted, .axHideFailed, .windowEnumerationFailed, .invalidPID, .timedOut:
                true
            case .hidden, .alreadyHidden, .cancelled, .processExited:
                false
            }
        }

        public var remediation: String {
            switch self {
            case .accessibilityNotTrusted:
                "Grant Accessibility permission to Faber/Terminal in System Settings > Privacy & Security > Accessibility."
            case .axHideFailed:
                "macOS Accessibility rejected kAXHiddenAttribute or window remained visible for the HarmonyOS Emulator process; verify Accessibility access and inspect DevEco Emulator state."
            case .windowEnumerationFailed:
                "CGWindowListCopyWindowInfo failed to enumerate onscreen windows for the HarmonyOS Emulator process."
            case .invalidPID:
                "Refused to hide an invalid or self process identifier."
            case .timedOut:
                "No HarmonyOS Emulator window appeared or could be hidden before the watcher timeout elapsed."
            case .hidden, .alreadyHidden, .cancelled, .processExited:
                "No action required."
            }
        }
    }

    /// Stable process identity token guarding against PID reuse between launch and AX hiding.
    public struct ProcessIdentity: Equatable, Sendable {
        public let pid: pid_t
        public let startSeconds: UInt64
        public let startMicroseconds: UInt64

        public init(pid: pid_t, startSeconds: UInt64, startMicroseconds: UInt64) {
            self.pid = pid
            self.startSeconds = startSeconds
            self.startMicroseconds = startMicroseconds
        }
    }

    public struct SystemBridge: Sendable {
        public let currentProcessIdentifier: @Sendable () -> pid_t
        public let isProcessAlive: @Sendable (pid_t) -> Bool
        public let processIdentity: @Sendable (pid_t) -> ProcessIdentity?
        public let isAccessibilityTrusted: @Sendable () -> Bool
        /// Returns onscreen window count for `pid`, or `nil` when enumeration failed.
        public let onscreenWindowCount: @Sendable (pid_t) -> Int?
        public let setApplicationHidden: @Sendable (pid_t) -> Bool
        public let sleep: @Sendable (TimeInterval) -> Void

        public init(
            currentProcessIdentifier: @escaping @Sendable () -> pid_t,
            isProcessAlive: @escaping @Sendable (pid_t) -> Bool,
            processIdentity: (@Sendable (pid_t) -> ProcessIdentity?)? = nil,
            isAccessibilityTrusted: @escaping @Sendable () -> Bool,
            onscreenWindowCount: @escaping @Sendable (pid_t) -> Int?,
            setApplicationHidden: @escaping @Sendable (pid_t) -> Bool,
            sleep: @escaping @Sendable (TimeInterval) -> Void
        ) {
            self.currentProcessIdentifier = currentProcessIdentifier
            self.isProcessAlive = isProcessAlive
            self.processIdentity = processIdentity ?? { pid in
                isProcessAlive(pid) ? ProcessIdentity(pid: pid, startSeconds: 0, startMicroseconds: 0) : nil
            }
            self.isAccessibilityTrusted = isAccessibilityTrusted
            self.onscreenWindowCount = onscreenWindowCount
            self.setApplicationHidden = setApplicationHidden
            self.sleep = sleep
        }

        public static let live = SystemBridge(
            currentProcessIdentifier: { ProcessInfo.processInfo.processIdentifier },
            isProcessAlive: { pid in
                pid > 1 && Darwin.kill(pid, 0) == 0
            },
            processIdentity: { pid in
                guard pid > 1 else { return nil }
                var info = proc_bsdinfo()
                let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
                let read = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
                guard read == size else { return nil }
                return ProcessIdentity(
                    pid: pid,
                    startSeconds: UInt64(info.pbi_start_tvsec),
                    startMicroseconds: UInt64(info.pbi_start_tvusec)
                )
            },
            isAccessibilityTrusted: {
                #if canImport(ApplicationServices)
                AXIsProcessTrusted()
                #else
                false
                #endif
            },
            onscreenWindowCount: { pid in
                #if canImport(CoreGraphics)
                guard pid > 1,
                      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
                    return nil
                }
                return windows.reduce(into: 0) { count, window in
                    if (window[kCGWindowOwnerPID as String] as? Int32) == pid {
                        count += 1
                    }
                }
                #else
                return nil
                #endif
            },
            setApplicationHidden: { pid in
                #if canImport(ApplicationServices)
                guard pid > 1 else { return false }
                let appElement = AXUIElementCreateApplication(pid)
                return AXUIElementSetAttributeValue(appElement, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
                #else
                return false
                #endif
            },
            sleep: { interval in
                Thread.sleep(forTimeInterval: interval)
            }
        )
    }

    private static func matchesIdentity(
        pid: pid_t,
        expected: ProcessIdentity?,
        bridge: SystemBridge
    ) -> Bool {
        // Fail closed: never touch a process without a verified pinned identity.
        guard let expected, bridge.isProcessAlive(pid), let current = bridge.processIdentity(pid) else {
            return false
        }
        return current == expected
    }

    private static func waitForWindowsCleared(
        pid: pid_t,
        bridge: SystemBridge,
        pollInterval: TimeInterval
    ) -> Int? {
        let confirmStep = min(max(0.01, pollInterval), 0.05)
        for attempt in 0..<3 {
            guard let count = bridge.onscreenWindowCount(pid) else { return nil }
            if count == 0 { return 0 }
            if attempt < 2 { bridge.sleep(confirmStep) }
        }
        return bridge.onscreenWindowCount(pid)
    }

    private static func hideOnceDetailed(
        pid: pid_t,
        expectedIdentity: ProcessIdentity? = nil,
        bridge: SystemBridge = .live
    ) -> (outcome: HideOutcome, pendingVerification: Bool?) {
        guard pid > 1, pid != bridge.currentProcessIdentifier() else { return (.invalidPID, false) }
        let pinnedIdentity = expectedIdentity ?? bridge.processIdentity(pid)
        guard matchesIdentity(pid: pid, expected: pinnedIdentity, bridge: bridge) else { return (.processExited, false) }
        guard bridge.isAccessibilityTrusted() else { return (.accessibilityNotTrusted, false) }
        guard let count = bridge.onscreenWindowCount(pid) else { return (.windowEnumerationFailed, nil) }
        guard count > 0 else { return (.alreadyHidden, nil) }
        guard bridge.setApplicationHidden(pid) else { return (.axHideFailed, false) }
        // Confirm the window disappeared (with bounded re-checks for async WindowServer commits).
        guard let afterCount = waitForWindowsCleared(pid: pid, bridge: bridge, pollInterval: 0.02) else {
            return (.windowEnumerationFailed, true)
        }
        return afterCount == 0 ? (.hidden, false) : (.axHideFailed, true)
    }

    public static func hideOnce(
        pid: pid_t,
        expectedIdentity: ProcessIdentity? = nil,
        bridge: SystemBridge = .live
    ) -> HideOutcome {
        hideOnceDetailed(pid: pid, expectedIdentity: expectedIdentity, bridge: bridge).outcome
    }

    /// Unified lock-guarded state shared between `watchAndHide` and `WatchSession`
    /// so `pendingHideVerification`, `lastFailureOutcome`, `lastReportedFailure`,
    /// `hiddenCount`, and `lastOutcome` never diverge across threads or callbacks.
    struct SessionState: Sendable {
        var cancelled: Bool = false
        var isRunning: Bool = true
        var lastOutcome: HideOutcome? = nil
        var lastFailureOutcome: HideOutcome? = nil
        var lastReportedFailure: HideOutcome? = nil
        var hiddenCount: Int = 0
        var pendingHideVerification: Bool = false
        var deadline: Date?

        mutating func applyVerifiedHidden() -> HideOutcome {
            pendingHideVerification = false
            lastFailureOutcome = nil
            lastReportedFailure = nil
            hiddenCount += 1
            lastOutcome = .hidden
            return .hidden
        }

        mutating func applyFailure(_ outcome: HideOutcome, setLastOutcome: Bool = true) -> Bool {
            if setLastOutcome {
                lastOutcome = outcome
            }
            lastFailureOutcome = outcome
            if lastReportedFailure == outcome {
                return false
            }
            lastReportedFailure = outcome
            return true
        }

        mutating func applyNonFailure(_ outcome: HideOutcome) {
            if lastFailureOutcome == nil {
                lastOutcome = outcome
            }
        }
    }

    final class StateBox: Sendable {
        let storage: Mutex<SessionState>
        init(_ initial: SessionState) {
            self.storage = Mutex(initial)
        }
        func withLock<R>(_ body: (inout sending SessionState) -> sending R) -> sending R {
            storage.withLock(body)
        }
    }

    /// Snapshot returned by `WatchSession.hideNowCapturingState()` under `operationLock`.
    public struct HideCheckSnapshot: Equatable, Sendable {
        public let priorFailure: HideOutcome?
        public let immediate: HideOutcome
        public let isRunning: Bool
        public let hiddenCount: Int
    }

    @discardableResult
    public static func watchAndHide(
        pid: pid_t,
        timeout: TimeInterval? = 15.0,
        pollInterval: TimeInterval = 0.1,
        keepWatching: Bool = false,
        expectedIdentity: ProcessIdentity? = nil,
        shouldStop: @escaping @Sendable () -> Bool = { false },
        deadlineProvider: (@Sendable () -> Date?)? = nil,
        serializeAttempt: ((() -> Void) -> Void)? = nil,
        onOutcome: (@Sendable (HideOutcome) -> Void)? = nil,
        bridge: SystemBridge = .live
    ) -> HideOutcome {
        let stateBox = StateBox(SessionState(deadline: timeout.map { Date().addingTimeInterval(max(0.0, $0)) }))
        return watchAndHide(
            pid: pid,
            timeout: timeout,
            pollInterval: pollInterval,
            keepWatching: keepWatching,
            expectedIdentity: expectedIdentity,
            stateBox: stateBox,
            shouldStop: shouldStop,
            deadlineProvider: deadlineProvider,
            serializeAttempt: serializeAttempt,
            onOutcome: onOutcome,
            bridge: bridge
        )
    }

    private static func watchAndHide(
        pid: pid_t,
        timeout: TimeInterval?,
        pollInterval: TimeInterval,
        keepWatching: Bool,
        expectedIdentity: ProcessIdentity?,
        stateBox: StateBox,
        shouldStop: @escaping @Sendable () -> Bool,
        deadlineProvider: (@Sendable () -> Date?)?,
        serializeAttempt: ((() -> Void) -> Void)?,
        onOutcome: (@Sendable (HideOutcome) -> Void)?,
        bridge: SystemBridge
    ) -> HideOutcome {
        guard pid > 1, pid != bridge.currentProcessIdentifier() else {
            onOutcome?(.invalidPID)
            return .invalidPID
        }
        let pinnedIdentity = expectedIdentity ?? bridge.processIdentity(pid)
        guard matchesIdentity(pid: pid, expected: pinnedIdentity, bridge: bridge) else {
            return .processExited
        }
        guard bridge.isAccessibilityTrusted() else {
            onOutcome?(.accessibilityNotTrusted)
            return .accessibilityNotTrusted
        }

        let clampedPoll = max(0.01, pollInterval)
        let settledPoll = max(clampedPoll, 0.25)
        let fixedDeadline = timeout.map { Date().addingTimeInterval(max(0.0, $0)) }
        let runLocked: (() -> Void) -> Void = serializeAttempt ?? { body in body() }

        func currentOutcomeFallback(defaultValue: HideOutcome) -> HideOutcome {
            stateBox.withLock { s in
                if let lastFailure = s.lastFailureOutcome { return lastFailure }
                return s.hiddenCount > 0 ? .hidden : defaultValue
            }
        }

        while true {
            if shouldStop() {
                return currentOutcomeFallback(defaultValue: .cancelled)
            }
            var exited = false
            var enumFailed = false
            var hidNow = false
            var eventToEmit: (() -> Void)?
            runLocked {
                guard matchesIdentity(pid: pid, expected: pinnedIdentity, bridge: bridge) else {
                    exited = true
                    return
                }
                guard let count = bridge.onscreenWindowCount(pid) else {
                    enumFailed = true
                    let shouldEmit = stateBox.withLock { $0.applyFailure(.windowEnumerationFailed) }
                    if shouldEmit { eventToEmit = { onOutcome?(.windowEnumerationFailed) } }
                    return
                }
                if count == 0 {
                    // Only clear a prior failure when an AX-accepted hide subsequently finished clearing.
                    let clearedPending = stateBox.withLock { s -> Bool in
                        guard s.pendingHideVerification else { return false }
                        _ = s.applyVerifiedHidden()
                        return true
                    }
                    if clearedPending {
                        hidNow = true
                        eventToEmit = { onOutcome?(.hidden) }
                    }
                    return
                }
                if bridge.setApplicationHidden(pid) {
                    if let afterCount = waitForWindowsCleared(pid: pid, bridge: bridge, pollInterval: clampedPoll) {
                        if afterCount == 0 {
                            _ = stateBox.withLock { $0.applyVerifiedHidden() }
                            hidNow = true
                            eventToEmit = { onOutcome?(.hidden) }
                        } else {
                            let shouldEmit = stateBox.withLock { s -> Bool in
                                s.pendingHideVerification = true
                                return s.applyFailure(.axHideFailed)
                            }
                            if shouldEmit { eventToEmit = { onOutcome?(.axHideFailed) } }
                        }
                    } else {
                        enumFailed = true
                        let shouldEmit = stateBox.withLock { s -> Bool in
                            s.pendingHideVerification = true
                            return s.applyFailure(.windowEnumerationFailed)
                        }
                        if shouldEmit { eventToEmit = { onOutcome?(.windowEnumerationFailed) } }
                    }
                } else {
                    let shouldEmit = stateBox.withLock { s -> Bool in
                        s.pendingHideVerification = false
                        return s.applyFailure(.axHideFailed)
                    }
                    if shouldEmit { eventToEmit = { onOutcome?(.axHideFailed) } }
                }
            }
            eventToEmit?()
            if exited {
                return currentOutcomeFallback(defaultValue: .processExited)
            }
            if hidNow && !keepWatching {
                return .hidden
            }
            if enumFailed {
                if shouldStop() { return .windowEnumerationFailed }
                if let deadline = deadlineProvider?() ?? fixedDeadline, Date() >= deadline {
                    return .windowEnumerationFailed
                }
                bridge.sleep(clampedPoll)
                continue
            }
            if shouldStop() {
                return currentOutcomeFallback(defaultValue: .cancelled)
            }
            if let deadline = deadlineProvider?() ?? fixedDeadline, Date() >= deadline {
                return currentOutcomeFallback(defaultValue: keepWatching ? .alreadyHidden : .timedOut)
            }
            let isSettled = stateBox.withLock { $0.hiddenCount > 0 && $0.lastFailureOutcome == nil }
            bridge.sleep(isSettled ? settledPoll : clampedPoll)
        }
    }

    public final class WatchSession: Sendable {
        private let pid: pid_t
        private let expectedIdentity: ProcessIdentity?
        private let bridge: SystemBridge
        private let state: StateBox
        // Serializes observe+hide+recheck between background polling and hideNowIfNeeded().
        private let operationLock = NSLock()
        private let onOutcome: (@Sendable (HideOutcome) -> Void)?

        public var isRunning: Bool {
            state.withLock { $0.isRunning }
        }

        public var lastOutcome: HideOutcome? {
            state.withLock { $0.lastOutcome }
        }

        public var lastFailureOutcome: HideOutcome? {
            state.withLock { $0.lastFailureOutcome }
        }

        public var hiddenCount: Int {
            state.withLock { $0.hiddenCount }
        }

        public init(
            pid: pid_t,
            timeout: TimeInterval? = HarmonyOSWindowHider.defaultWatchTimeout,
            pollInterval: TimeInterval = 0.1,
            keepWatching: Bool = true,
            onOutcome: (@Sendable (HideOutcome) -> Void)? = nil,
            bridge: SystemBridge = .live
        ) {
            self.pid = pid
            self.bridge = bridge
            let capturedIdentity = (pid > 1 && pid != bridge.currentProcessIdentifier())
                ? bridge.processIdentity(pid)
                : nil
            self.expectedIdentity = capturedIdentity
            self.onOutcome = onOutcome
            let initialDeadline = timeout.map { Date().addingTimeInterval(max(0.0, $0)) }
            let stateBox = StateBox(SessionState(deadline: initialDeadline))
            self.state = stateBox
            guard let expectedIdentity = capturedIdentity else {
                stateBox.withLock { s in
                    s.isRunning = false
                    s.lastOutcome = .processExited
                }
                return
            }
            let opLock = self.operationLock
            DispatchQueue.global(qos: .utility).async {
                let finalOutcome = HarmonyOSWindowHider.watchAndHide(
                    pid: pid,
                    timeout: timeout,
                    pollInterval: pollInterval,
                    keepWatching: keepWatching,
                    expectedIdentity: expectedIdentity,
                    stateBox: stateBox,
                    shouldStop: { stateBox.withLock { $0.cancelled } },
                    deadlineProvider: { stateBox.withLock { $0.deadline } },
                    serializeAttempt: { body in
                        opLock.lock()
                        defer { opLock.unlock() }
                        body()
                    },
                    onOutcome: onOutcome,
                    bridge: bridge
                )
                let emitFinal = stateBox.withLock { s -> Bool in
                    s.isRunning = false
                    s.lastOutcome = finalOutcome
                    if finalOutcome.isFailure {
                        return s.applyFailure(finalOutcome, setLastOutcome: false)
                    }
                    return false
                }
                if emitFinal {
                    onOutcome?(finalOutcome)
                }
            }
        }

        public func extendDeadline(by seconds: TimeInterval) {
            let candidate = Date().addingTimeInterval(max(0.0, seconds))
            state.withLock { s in
                guard let existing = s.deadline else { return }
                if candidate > existing { s.deadline = candidate }
            }
        }

        /// Reads prior failure state, executes a single synchronous hide check, and captures
        /// the resulting snapshot atomically under `operationLock` (invoking `onOutcome` outside locks).
        @discardableResult
        public func hideNowCapturingState() -> HideCheckSnapshot {
            var shouldEmitOutcome: HideOutcome?
            let snapshot: HideCheckSnapshot
            operationLock.lock()
            do {
                defer { operationLock.unlock() }
                let priorFailure = state.withLock { $0.lastFailureOutcome }
                guard let expectedIdentity else {
                    let s = state.withLock { st -> (Bool, Int) in
                        st.lastOutcome = .processExited
                        return (st.isRunning, st.hiddenCount)
                    }
                    return HideCheckSnapshot(priorFailure: priorFailure, immediate: .processExited, isRunning: s.0, hiddenCount: s.1)
                }
                let detail = HarmonyOSWindowHider.hideOnceDetailed(
                    pid: pid,
                    expectedIdentity: expectedIdentity,
                    bridge: bridge
                )
                let (effectiveOutcome, isRunning, hiddenCount) = state.withLock { s -> (HideOutcome, Bool, Int) in
                    if let pending = detail.pendingVerification {
                        s.pendingHideVerification = pending
                    }
                    let effective: HideOutcome
                    if detail.outcome == .hidden || (detail.outcome == .alreadyHidden && s.pendingHideVerification) {
                        effective = s.applyVerifiedHidden()
                        shouldEmitOutcome = .hidden
                    } else if detail.outcome.isFailure {
                        effective = detail.outcome
                        if s.applyFailure(detail.outcome) {
                            shouldEmitOutcome = detail.outcome
                        }
                    } else {
                        effective = detail.outcome
                        s.applyNonFailure(detail.outcome)
                    }
                    return (effective, s.isRunning, s.hiddenCount)
                }
                snapshot = HideCheckSnapshot(
                    priorFailure: priorFailure,
                    immediate: effectiveOutcome,
                    isRunning: isRunning,
                    hiddenCount: hiddenCount
                )
            }
            if let shouldEmitOutcome {
                onOutcome?(shouldEmitOutcome)
            }
            return snapshot
        }

        @discardableResult
        public func hideNowIfNeeded() -> HideOutcome {
            hideNowCapturingState().immediate
        }

        public func stop() {
            state.withLock { $0.cancelled = true }
        }
    }
}
