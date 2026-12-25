import FaberRust
import Darwin
import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation

/// Exercise the installed media and semantic paths on a disposable guest.
/// The user-selected provisioned phone is never booted or shut down here.
struct MobileRuntimeCanary {
    let install: MobileTargetInstallation
    let executor: any RuntimeCommandExecutor
    let driver: any NativeObservationDriver

    init(_ install: MobileTargetInstallation, executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
         driver: (any NativeObservationDriver)? = nil) {
        self.install = install
        self.executor = executor
        self.driver = driver ?? MobileObservationDriver(executor: executor)
    }

    func inputs(hostBuild: String) throws -> RuntimeInputs {
        guard let platform = FaberPlatform(rawValue: install.platform.rawValue),
              [.android, .ios, .harmony].contains(platform), !install.sdkVersion.isEmpty,
              [install.toolchain, install.agent, install.imageEvidence].allSatisfy({ $0.hasPrefix("/") }) else {
            throw DoctorFailure.unavailable("Incomplete mobile installation.")
        }
        func component(_ path: String) -> RuntimeComponent {
            RuntimeComponent(URL(fileURLWithPath: path).resolvingSymlinksInPath())
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let selection = ArtifactStore.sha256(try encoder.encode(install))
        var files = ["toolchain": component(install.toolchain), "agent": component(install.agent),
                     "image": component(install.imageEvidence)]
        if install.platform == .android, let sdk = install.sdkRoot {
            let prefix = URL(fileURLWithPath: install.agent).resolvingSymlinksInPath()
                .deletingLastPathComponent().deletingLastPathComponent()
            files["adb"] = component(URL(fileURLWithPath: sdk).appending(path: "platform-tools/adb").path)
            files["scrcpyServer"] = component(prefix.appending(path: "share/scrcpy/scrcpy-server").path)
        }
        if install.platform == .ios, install.agent.hasSuffix(".xctestrun") {
            // The test plan is a plist. Rebuilding the XCTest bundle in place
            // must invalidate the runtime even if the plan did not change.
            let products = URL(fileURLWithPath: install.agent).deletingLastPathComponent()
            let bundles = try FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasSuffix("-iphonesimulator") }.map {
                    $0.appending(path: "WebDriverAgentRunner-Runner.app/PlugIns/WebDriverAgentRunner.xctest")
                }.filter { FileManager.default.fileExists(atPath: $0.path) }
            guard bundles.count == 1, let bundle = bundles.first else {
                throw DoctorFailure.unavailable("Select one built WebDriverAgentRunner Simulator test bundle.")
            }
            files["wdaRunner"] = RuntimeComponent(bundle, binary: "WebDriverAgentRunner")
            let library = bundle.appending(path: "Frameworks/WebDriverAgentLib.framework/WebDriverAgentLib")
            if FileManager.default.fileExists(atPath: library.path) { files["wdaLibrary"] = component(library.path) }
        }
        return RuntimeInputs(platform: platform, sdkBuild: install.sdkVersion + "-" + selection, hostBuild: hostBuild,
                             files: files, mobile: install)
    }

    private func command(_ tool: String, _ args: [String]) throws -> String {
        let result = try executor.execute(.init(executable: tool, arguments: args))
        guard result.exitCode == 0 else {
            throw DoctorFailure.unavailable("Mobile canary command failed. Check the installed SDK and guest configuration.")
        }
        return result.stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private struct Inventory: Decodable {
        struct Runtime: Decodable { let identifier, version: String; let isAvailable: Bool }
        struct Device: Decodable {
            let udid, state: String
            let isAvailable: Bool
            let deviceTypeIdentifier: String?
        }
        let runtimes: [Runtime]
        let devices: [String: [Device]]
    }

    private func inventory() throws -> Inventory {
        try JSONDecoder().decode(Inventory.self, from: Data(command(install.toolchain, ["list", "-j"]).utf8))
    }

    func discover() throws -> CanaryEvidence {
        switch install.platform {
        case .ios:
            let list = try inventory()
            guard faber_resource_canary_ios_v1(UUID(uuidString: install.phone) != nil,
                  list.runtimes.contains(where: {
                      $0.identifier == install.runtimeID && $0.version == install.sdkVersion && $0.isAvailable
                  }), list.devices[install.runtimeID]?.contains(where: { $0.udid == install.phone && $0.isAvailable }) == true)
            else { return .init(failed: ["runtimeBuildMatch"]) }
            return .init(passed: ["runtimeBuildMatch"])
        case .android:
            let names = try command(install.toolchain, ["-list-avds"]).split(whereSeparator: \.isNewline).map(String.init)
            guard let fold = install.foldable, faber_resource_canary_pair_v1(fold != install.phone, names.contains(install.phone), names.contains(fold),
                  install.runtimeID == "system-images;android-\(install.sdkVersion);google_apis;arm64-v8a") else {
                return .init(failed: ["avdMatch"])
            }
            return .init(passed: ["avdMatch"])
        case .harmony:
            let help = try command(install.toolchain, ["-help"])
            let package = URL(fileURLWithPath: install.toolchain).deletingLastPathComponent().appending(path: "sdk-pkg.json")
            let version = (try? Data(contentsOf: package)).flatMap(HarmonyOSLiveAdapter.parseEmulatorSDKPackageVersion)
            guard HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: help, sdkPackageVersion: version),
                  HarmonyOSLiveAdapter.cliFlags(help.lowercased()).isSuperset(of: ["-list", "-start", "-stop", "-create", "-delete", "-hdcport"]) else {
                return .init(failed: ["devEco61"])
            }
            let names = HarmonyOSLiveAdapter.emulatorNames(try command(install.toolchain, ["-list"]))
            guard let fold = install.foldable, faber_resource_canary_pair_v1(fold != install.phone, names.contains(install.phone), names.contains(fold), !install.runtimeID.isEmpty)
            else { return .init(failed: ["emulatorList"]) }
            return .init(passed: ["devEco61", "emulatorList", "emulatorStart"])
        default: throw DoctorFailure.incompatible("Expected a mobile installation.")
        }
    }

    private func session(_ run: CanaryRun, device: String, metadata: [String: String]) -> LiveSession {
        LiveSession(sessionId: run.instance, platform: install.platform, device: device, posture: .phone,
            host: "local", status: "running", startedAt: "", metadata: metadata)
    }

    private func verify(_ live: LiveSession, kind: CaptureKind) throws {
        defer { driver.close(live) }
        guard faber_resource_canary_match_v1(live.platform == install.platform, live.device?.isEmpty == false, live.host == "local") else {
            throw DoctorFailure.incompatible("The mobile canary requires its isolated guest.")
        }
        let frame = try driver.frame(live)
        let source = frame.captureKind == kind
        let scale = frame.scale.isFinite && frame.scale > 0
        let image = source && scale ? try? RasterImageCodec.cgImage(from: frame.png) : nil
        let raster = image.map { $0.width > 0 && $0.height > 0 } ?? false
        let tree = raster ? try !AXNormalizer.normalize(driver.tree(live)).isEmpty : false
        guard faber_resource_canary_frame_v1(source, scale, raster, tree) else {
            throw DoctorFailure.incompatible("The selected mobile runtime did not supply its required frame and accessibility tree.")
        }
    }

    func run(_ run: inout CanaryRun) throws -> CanaryEvidence {
        switch install.platform {
        case .ios: return try simulator(&run)
        case .android: return try android(&run)
        case .harmony: return try harmony(&run)
        default: throw DoctorFailure.incompatible("Unsupported canary platform.")
        }
    }

    private func simulator(_ run: inout CanaryRun) throws -> CanaryEvidence {
        let tool = install.toolchain
        guard let type = try inventory().devices[install.runtimeID]?.first(where: {
            $0.udid == install.phone && $0.isAvailable
        })?.deviceTypeIdentifier, type.wholeMatch(of: /com\.apple\.CoreSimulator\.SimDeviceType\.i(Phone|Pad)[a-zA-Z0-9_.-]*/) != nil
        else { throw DoctorFailure.incompatible("No compatible Simulator device type for this runtime.") }
        let udid = try command(tool, ["create", "Faber-" + run.instance, type, install.runtimeID])
        guard UUID(uuidString: udid) != nil, udid.lowercased() != install.phone.lowercased() else {
            throw DoctorFailure.unavailable("No distinct disposable simulator.")
        }
        let live = session(run, device: udid, metadata: ["simulator": udid, "installationAgent": install.agent])
        run.mayBeRunning = true
        let outcome = Result {
            _ = try command(tool, ["boot", udid])
            _ = try command(tool, ["bootstatus", udid, "-b"])
            guard try inventory().devices[install.runtimeID]?.contains(where: { $0.udid == udid && $0.state == "Booted" }) == true
            else { throw DoctorFailure.incompatible("Simulator booted under a different runtime.") }
            try verify(live, kind: .continuousVideo)
        }
        _ = try? command(tool, ["shutdown", udid])
        _ = try command(tool, ["delete", udid])
        guard try !inventory().devices.values.joined().contains(where: { $0.udid == udid }) else {
            throw DoctorFailure.unavailable("Disposable simulator is still registered.")
        }
        run.mayBeRunning = false
        try outcome.get()
        return .init(passed: ["boot", "wdaMJPEG", "xcTestTree", "verifiedStop"])
    }

    private func android(_ run: inout CanaryRun) throws -> CanaryEvidence {
        guard let name = install.foldable, let sdk = install.sdkRoot else {
            throw DoctorFailure.unavailable("Install the pinned foldable AVD.")
        }
        let adb = URL(fileURLWithPath: sdk).appending(path: "platform-tools/adb").path
        let devices = try command(adb, ["devices", "-l"])
        let preferredPorts = FaberRuntimeProfile.current.isDev
            ? Array(stride(from: 5570, through: 5584, by: 2))
            : Array(stride(from: 5554, through: 5584, by: 2))
        let fallbackPorts = FaberRuntimeProfile.current.isDev
            ? Array(stride(from: 5554, through: 5568, by: 2))
            : []
        let freePreferred = preferredPorts.filter { !devices.contains("emulator-\($0)") }
        let freeFallback = fallbackPorts.filter { !devices.contains("emulator-\($0)") }
        guard devices.hasPrefix("List of devices attached"),
              let port = freePreferred.randomElement() ?? freeFallback.randomElement()
        else { throw DoctorFailure.unavailable("No free Android emulator port.") }
        let serial = "emulator-\(port)"
        let child = Process()
        child.executableURL = URL(fileURLWithPath: install.toolchain)
        child.arguments = ["-avd", name, "-read-only", "-no-snapshot", "-no-window", "-no-audio", "-no-boot-anim",
                           "-port", String(port), "-memory", "2048"]
        child.environment = ProcessInfo.processInfo.environment.filter { ["HOME", "TMPDIR", "PATH", "ANDROID_AVD_HOME"].contains($0.key) }
        child.environment?["ANDROID_HOME"] = sdk
        child.standardOutput = FileHandle.nullDevice
        let androidStderr = BoundedStderrTail(maxBytes: 2048)
        child.standardError = androidStderr.pipe
        child.standardInput = FileHandle.nullDevice
        do {
            try child.run()
        } catch {
            androidStderr.cancelBeforeStart()
            throw error
        }
        androidStderr.startDraining()
        run.mayBeRunning = true
        let live = session(run, device: serial, metadata: ["serial": serial, "avdName": name,
            "installationAgent": install.agent, "adb": adb])
        func probe(_ args: [String]) throws -> String { try command(adb, ["-s", serial] + args) }
        let result = Result {
            let deadline = Date().addingTimeInterval(150)
            while child.isRunning && Date() < deadline {
                if (try? probe(["shell", "getprop", "sys.boot_completed"])) == "1" { break }
                Thread.sleep(forTimeInterval: 0.5)
            }
            let running = child.isRunning
            let ready = running ? try probe(["shell", "getprop", "sys.boot_completed"]) == "1" : false
            guard faber_resource_canary_boot_v1(running, ready),
                  try command("/usr/sbin/lsof", ["-n", "-P", "-t", "-iTCP:\(port)", "-sTCP:LISTEN"]) == String(child.processIdentifier),
                  try probe(["shell", "getprop", "ro.build.version.sdk"]) == install.sdkVersion,
                  try probe(["shell", "getprop", "ro.product.cpu.abi"]) == "arm64-v8a",
                  try probe(["emu", "avd", "name"]).split(whereSeparator: \.isNewline).first == Substring(name)
            else { throw DoctorFailure.incompatible("AVD boot, serial, ABI or SDK identity did not match.") }
            let adapter = AndroidLiveAdapter(executor: executor, adbExecutable: adb)
            let statesOutput = try? probe(["shell", "cmd", "device_state", "print-states"])
            for posture in [DevicePosture.folded, .halfOpen, .unfolded] {
                let stateID = posture.androidDeviceStateID(fromPrintStates: statesOutput) ?? posture.androidDeviceStateID!
                _ = try probe(["shell", "cmd", "device_state", "state", String(stateID)])
                try adapter.verifyPosture(posture, device: serial, host: nil, expectedStateID: stateID)
            }
            try verify(live, kind: .continuousVideo)
        }
        // Only our Foundation.Process is signalled. A port collision can never
        // cause another emulator or a physical device to receive a shutdown.
        if child.isRunning { child.terminate() }
        for _ in 0..<250 where child.isRunning { Thread.sleep(forTimeInterval: 0.1) }
        guard !child.isRunning, kill(child.processIdentifier, 0) == -1, errno == ESRCH else {
            if let tail = androidStderr.finishRedacted() {
                FaberErrorLog.log(
                    level: .error,
                    source: .daemon,
                    component: "canary.android",
                    platform: "android",
                    errorCode: "AVD_STOP_UNVERIFIED",
                    message: "Android canary termination unverified: \(tail)"
                )
            }
            throw DoctorFailure.unavailable("Could not confirm disposable AVD termination.")
        }
        if case .failure = result, let tail = androidStderr.finishRedacted() {
            FaberErrorLog.log(
                level: .error,
                source: .daemon,
                component: "canary.android",
                platform: "android",
                errorCode: "AVD_CANARY_FAILED",
                message: "Android canary failed: \(tail)"
            )
        } else {
            _ = androidStderr.finishRedacted(waitTimeout: .milliseconds(50))
        }
        run.mayBeRunning = false
        try result.get()
        return .init(passed: ["emulatorSerial", "bootCompleted", "scrcpy", "uiAutomation", "posture", "verifiedStop"])
    }

    private func harmony(_ run: inout CanaryRun) throws -> CanaryEvidence {
        guard let sdk = install.sdkRoot, let hdc = install.hdc else {
            throw DoctorFailure.unavailable("Missing HarmonyOS SDK or hdc.")
        }
        let tool = install.toolchain
        let name = "Faber" + run.instance.prefix(12).replacingOccurrences(of: "-", with: "")
        let port = Int.random(in: 10000...16555)
        let target = "127.0.0.1:\(port)"
        func connected() throws -> Bool {
            let list = try command(hdc, ["list", "targets"])
            let active = HarmonyOSLiveAdapter.parseHDCTargets(list)
            guard list == "[Empty]" || !active.isEmpty else { throw DoctorFailure.unavailable("Invalid hdc inventory.") }
            return active.contains(target)
        }
        guard try !connected() else { throw DoctorFailure.unavailable("Disposable HDC port is busy.") }
        _ = try command(tool, ["-create", name, "-deviceType", "phone", "-osVersion", install.runtimeID,
                               "-imageRoot", sdk])
        let live = session(run, device: target, metadata: ["target": target, "hdc": hdc, "emulator": tool,
                                                          "emulatorName": name, "canary": "sampled"])
        run.mayBeRunning = true
        var launcher: Process?
        var hideSession: HarmonyOSWindowHider.WatchSession?
        defer { hideSession?.stop() }
        var harmonyStderr: BoundedStderrTail?
        let result = Result {
            // DevEco 6.1.1 supports CLI startup but rejects -noWindow. Newer
            // releases advertise the additional switch in their own help.
            let help = try command(tool, ["-help"])
            var args = ["-start", name, "-hdcPort", String(port), "-imageRoot", sdk]
            if HarmonyOSLiveAdapter.cliFlags(help).contains("-noWindow") { args.append("-noWindow") }
            if executor is ProcessCommandExecutor {
                // Some SDKs keep Emulator attached until the HVD stops.
                let child = Process()
                child.executableURL = URL(fileURLWithPath: tool)
                child.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = ProcessCommandExecutor.augmentedPATH(existing: env["PATH"])
                env.merge(HarmonyOSLiveAdapter.emulatorLaunchEnvironment) { _, value in value }
                child.environment = env
                child.standardInput = FileHandle.nullDevice
                child.standardOutput = FileHandle.nullDevice
                let stderrCapture = BoundedStderrTail(maxBytes: 2048)
                child.standardError = stderrCapture.pipe
                do {
                    try child.run()
                } catch {
                    stderrCapture.cancelBeforeStart()
                    throw error
                }
                stderrCapture.startDraining()
                harmonyStderr = stderrCapture
                launcher = child
                let childPID = child.processIdentifier
                hideSession = HarmonyOSWindowHider.WatchSession(
                    pid: childPID,
                    timeout: HarmonyOSWindowHider.defaultWatchTimeout,
                    keepWatching: true,
                    onOutcome: { outcome in
                        guard outcome.isFailure else { return }
                        FaberErrorLog.log(
                            level: .warn,
                            source: .daemon,
                            component: "canary.harmony",
                            platform: "harmony",
                            errorCode: "HVD_WINDOW_HIDE_FAILED",
                            message: "HarmonyOS canary window hiding reported '\(outcome.rawValue)' for pid=\(childPID).",
                            remediation: outcome.remediation
                        )
                    }
                )
            } else { _ = try command(tool, args) }
            for _ in 0..<120 {
                if let launcher, !launcher.isRunning, faber_resource_canary_child_v1(!launcher.isRunning, launcher.terminationStatus != 0) {
                    throw DoctorFailure.unavailable("DevEco could not start a disposable headless emulator.")
                }
                if try connected() { break }
                Thread.sleep(forTimeInterval: 1)
            }
            guard try connected() else { throw DoctorFailure.unavailable("The disposable HDC endpoint did not appear.") }
            if let hideSession {
                let beforeOutcome = hideSession.hideNowIfNeeded()
                if beforeOutcome.isFailure {
                    FaberErrorLog.log(
                        level: .warn,
                        source: .daemon,
                        component: "canary.harmony",
                        platform: "harmony",
                        errorCode: "HVD_WINDOW_HIDE_FAILED",
                        message: "HarmonyOS canary could not hide emulator window before verification (\(beforeOutcome.rawValue)).",
                        remediation: beforeOutcome.remediation
                    )
                }
            }
            // Note: sampled preview verifies HDC frame + AX tree delivery; full headless
            // visual/multi-frame assertions require running against a live DevEco host.
            try verify(live, kind: .sampledPreview)
            if let hideSession {
                let afterOutcome = hideSession.hideNowIfNeeded()
                if afterOutcome.isFailure {
                    FaberErrorLog.log(
                        level: .warn,
                        source: .daemon,
                        component: "canary.harmony",
                        platform: "harmony",
                        errorCode: "HVD_WINDOW_HIDE_FAILED",
                        message: "HarmonyOS canary detected window hide failure after verification (\(afterOutcome.rawValue)).",
                        remediation: afterOutcome.remediation
                    )
                }
            }
        }
        let stopped = (try? command(tool, ["-stop", name])) != nil
        for _ in 0..<40 {
            if faber_resource_canary_idle_v1(try !connected(), launcher?.isRunning != true) { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        guard faber_resource_canary_idle_v1(try !connected(), launcher?.isRunning != true) else {
            if let tail = harmonyStderr?.finishRedacted() {
                FaberErrorLog.log(
                    level: .error,
                    source: .daemon,
                    component: "canary.harmony",
                    platform: "harmony",
                    errorCode: "HVD_STOP_UNVERIFIED",
                    message: "HarmonyOS canary termination unverified: \(tail)"
                )
            }
            throw DoctorFailure.unavailable("Cannot confirm that the disposable HarmonyOS guest stopped.")
        }
        if case .failure = result, let tail = harmonyStderr?.finishRedacted() {
            FaberErrorLog.log(
                level: .error,
                source: .daemon,
                component: "canary.harmony",
                platform: "harmony",
                errorCode: "HVD_CANARY_FAILED",
                message: "HarmonyOS canary failed: \(tail)"
            )
        } else {
            _ = harmonyStderr?.finishRedacted(waitTimeout: .milliseconds(50))
        }
        _ = try command(tool, ["-delete", name, "-force"])
        run.mayBeRunning = false
        try result.get()
        guard stopped else { throw DoctorFailure.unavailable("DevEco did not confirm the stop command.") }
        return .init(passed: ["hdcEmulator", "uiTestScreenCap", "dumpLayout", "verifiedStop"])
    }
}
