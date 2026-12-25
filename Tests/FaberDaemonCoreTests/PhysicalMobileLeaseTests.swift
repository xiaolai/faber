import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Physical mobile lease dedupe, pre-launch refusals, and detach reconciliation")
struct PhysicalMobileLeaseTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private final class Commands: RuntimeCommandExecutor {
        let replies: Mutex<[String]>
        init(_ replies: [String]) { self.replies = Mutex(replies) }
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let text = replies.withLock { $0.isEmpty ? "" : $0.removeFirst() }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: text)
        }
    }

    @Test("Physical device alias forms share one canonical GuestScheduler key and whitespace falls back to machines.json")
    func physicalAliasLeaseDedupeAndWhitespaceFallback() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let cfgDir = paths.machinesConfigURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        let endpoint = "203.0.113.10:5555"
        let json = """
        {
          "schemaVersion": 1,
          "machines": [{
            "id": "phone-1",
            "name": "Pixel Test",
            "kind": "physical_device",
            "platforms": ["android"],
            "deviceSerial": "\(endpoint)",
            "deviceTransport": "wifi_adb",
            "enabled": true
          }],
          "platforms": {
            "android": {"activeMode": "physical_device", "selectedMachineId": "phone-1"}
          }
        }
        """
        let rootPath = root.standardizedFileURL.path
        let cfgPath = paths.machinesConfigURL.standardizedFileURL.path
        try #require(cfgPath == rootPath || cfgPath.hasPrefix(rootPath + "/"),
                     "Refusing to overwrite non-isolated machinesConfigURL \(cfgPath)")
        try Data(json.utf8).write(to: paths.machinesConfigURL)
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: Commands([]), vmRootDirectory: root))
        let requests = [
            SessionStart(targetId: "a", platform: .android, device: nil, posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil),
            SessionStart(targetId: "b", platform: .android, device: "   ", posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil),
            SessionStart(targetId: "c", platform: .android, device: endpoint, posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil),
            SessionStart(targetId: "d", platform: .android, device: "physical:\(endpoint)", posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil),
        ]
        let canonical = try requests.map { try runtime.resolvedGuestDevice(for: $0) }
        #expect(canonical == Array(repeating: "physical:\(endpoint)", count: 4))
        let descriptors = canonical.map {
            GuestScheduler.canonicalGuestDescriptor(platform: .android, device: $0, targetId: "t").guest
        }
        #expect(Set(descriptors) == ["mobile:android:physical:\(endpoint)"])

        // Raw connected Android serial and HarmonyOS connected physical serials must share one lease key;
        // bare Android AVD names must remain non-physical in local_native mode.
        let rawAndroid = MobileDeviceSelector.canonicalize(
            platform: .android, device: "R5CT12345AB", physicalMode: false,
            isConnectedPhysicalAndroidTarget: { $0 == "R5CT12345AB" }
        )
        let prefAndroid = GuestScheduler.canonicalGuestDescriptor(platform: .android, device: "physical:R5CT12345AB", targetId: "t").guest
        #expect(rawAndroid == "physical:R5CT12345AB")
        #expect(GuestScheduler.canonicalGuestDescriptor(platform: .android, device: rawAndroid, targetId: "t").guest == prefAndroid)
        #expect(MobileDeviceSelector.canonicalize(platform: .android, device: "Pixel_8", physicalMode: false, isConnectedPhysicalAndroidTarget: { _ in false }) == "Pixel_8")
        let rawHarmony = MobileDeviceSelector.canonicalize(
            platform: .harmony, device: "HARM123456", physicalMode: false,
            isConnectedPhysicalHarmonyTarget: { $0 == "HARM123456" }
        )
        let prefHarmony = MobileDeviceSelector.canonicalize(platform: .harmony, device: "physical:HARM123456", physicalMode: false)
        #expect(rawHarmony == "physical:HARM123456")
        #expect(rawHarmony == prefHarmony)
        #expect(GuestScheduler.canonicalGuestDescriptor(platform: .harmony, device: rawHarmony, targetId: "t").guest
            == GuestScheduler.canonicalGuestDescriptor(platform: .harmony, device: prefHarmony, targetId: "t").guest)

        // Physical iOS UDID casing aliases must normalize to one canonical key.
        let iosUpper = try RuntimeSessions.boundMobileGuest(.ios, "physical:00008130-001234567890001E", physicalMode: true)
        let iosLower = try RuntimeSessions.boundMobileGuest(.ios, "00008130-001234567890001e", physicalMode: true)
        #expect(iosUpper == "physical:00008130-001234567890001e")
        #expect(iosLower == iosUpper)
    }

    @Test("Physical iOS admission maps CoreDevice UUID to hardware UDID and fails closed on devicectl errors or ambiguity")
    func physicalIOSCoreDeviceMappingAndFailClosed() throws {
        defer { cleanup() }
        let coreUUID = "11111111-2222-3333-4444-555555555555"
        let hwUDID = "00008130-001234567890001E"
        final class DevicectlExecutor: RuntimeCommandExecutor {
            enum Reply: Sendable { case success(String), failure(Int32) }
            let payload: Mutex<Reply>
            init(_ payload: Reply) { self.payload = Mutex(payload) }
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                guard spec.executable == "xcrun", spec.arguments.first == "devicectl",
                      let outIdx = spec.arguments.firstIndex(of: "--json-output"),
                      spec.arguments.indices.contains(outIdx + 1) else {
                    Issue.record("Unexpected command: \(spec.displayString)")
                    return RuntimeCommandOutput(exitCode: 1)
                }
                switch payload.withLock({ $0 }) {
                case .success(let json):
                    try Data(json.utf8).write(to: URL(fileURLWithPath: spec.arguments[outIdx + 1]))
                    return RuntimeCommandOutput(exitCode: 0)
                case .failure(let code):
                    return RuntimeCommandOutput(exitCode: code, stdoutString: "", stderrString: "devicectl unavailable")
                }
            }
        }
        let paths = DaemonPaths(rootURL: root)
        try FileManager.default.createDirectory(at: paths.machinesConfigURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let cfg = """
        {"schemaVersion":1,"machines":[{"id":"iphone","name":"iPhone","kind":"physical_device","platforms":["ios"],"deviceSerial":"\(coreUUID)","enabled":true}],"platforms":{"ios":{"activeMode":"physical_device","selectedMachineId":"iphone"}}}
        """
        let rootPath = root.standardizedFileURL.path
        let cfgPath = paths.machinesConfigURL.standardizedFileURL.path
        try #require(cfgPath == rootPath || cfgPath.hasPrefix(rootPath + "/"),
                     "Refusing to overwrite non-isolated machinesConfigURL \(cfgPath)")
        try Data(cfg.utf8).write(to: paths.machinesConfigURL)
        let uniqueJSON = """
        {"result":{"devices":[{"identifier":"\(coreUUID)","hardwareProperties":{"reality":"physical","platform":"iOS","udid":"\(hwUDID)","deviceType":"iPhone"},"deviceProperties":{"name":"iPhone"},"connectionProperties":{"tunnelState":"connected"}}]}}
        """
        let okExec = DevicectlExecutor(.success(uniqueJSON))
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: okExec, vmRootDirectory: root))
        let byCore = try runtime.resolvedGuestDevice(for: SessionStart(targetId: "a", platform: .ios, device: coreUUID, posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil))
        let byHW = try runtime.resolvedGuestDevice(for: SessionStart(targetId: "b", platform: .ios, device: "physical:\(hwUDID)", posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil))
        #expect(byCore == "physical:\(hwUDID.lowercased())")
        #expect(byHW == byCore)

        // Transient devicectl failure must fail closed with pre-launch refusal instead of retaining CoreDevice UUID.
        okExec.payload.withLock { $0 = .failure(70) }
        do {
            _ = try runtime.resolvedGuestDevice(for: SessionStart(targetId: "c", platform: .ios, device: coreUUID, posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil))
            Issue.record("Expected pre-launch refusal on transient devicectl failure")
        } catch let error as LiveRuntimeError {
            guard case .unavailable = error else {
                Issue.record("Expected LiveRuntimeError.unavailable, got \(error)")
                return
            }
            #expect(GuestScheduler.isPreLaunchRefusal(error))
        }

        // Ambiguous match must also fail closed.
        let ambigJSON = """
        {"result":{"devices":[
          {"identifier":"\(coreUUID)","hardwareProperties":{"reality":"physical","platform":"iOS","udid":"\(hwUDID)","deviceType":"iPhone"},"deviceProperties":{"name":"A"},"connectionProperties":{"tunnelState":"connected"}},
          {"identifier":"\(coreUUID)","hardwareProperties":{"reality":"physical","platform":"iOS","udid":"00008130-001234567890001F","deviceType":"iPhone"},"deviceProperties":{"name":"B"},"connectionProperties":{"tunnelState":"connected"}}
        ]}}
        """
        okExec.payload.withLock { $0 = .success(ambigJSON) }
        #expect(throws: LiveRuntimeError.self) {
            _ = try runtime.resolvedGuestDevice(for: SessionStart(targetId: "d", platform: .ios, device: coreUUID, posture: .phone, viewport: nil, baseURL: nil, bundleId: nil, manifestPath: nil))
        }
    }

    @Test("Manifest-only foldable posture reserves the foldable AVD instead of the phone AVD")
    func manifestFoldablePostureReservesFoldableAVD() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let androidDir = paths.mobileVMRoot.appending(path: "android")
        let rootPath = root.standardizedFileURL.path
        let androidPath = androidDir.standardizedFileURL.path
        guard androidPath == rootPath || androidPath.hasPrefix(rootPath + "/") else {
            Issue.record("androidDir \(androidPath) escaped fixture root \(rootPath)")
            return
        }
        try FileManager.default.createDirectory(at: androidDir, withIntermediateDirectories: true)
        let install = MobileTargetInstallation(
            platform: .android, name: "faber-android", sdkVersion: "36", runtimeID: "rt",
            phone: "faber-android", foldable: "faber-android-fold", sdkRoot: root.path,
            emulator: "/usr/bin/true", imageEvidence: "/usr/bin/true", toolchain: "/usr/bin/true", agent: "/usr/bin/true"
        )
        try JSONEncoder().encode(install).write(to: androidDir.appending(path: "installation.json"))
        let manifestURL = root.appending(path: "faber.yaml")
        try """
        version: 1
        project: {id: demo, name: Demo}
        routes: {}
        targets:
          fold:
            platform: android
            posture: unfolded
        """.write(to: manifestURL, atomically: true, encoding: .utf8)
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: Commands([]), vmRootDirectory: root))
        let req = SessionStart(targetId: "fold", platform: .android, device: nil, posture: nil,
                               viewport: nil, baseURL: nil, bundleId: nil, manifestPath: manifestURL.path)
        #expect(try runtime.resolvedGuestDevice(for: req) == "avd:faber-android-fold")
    }

    @Test("Disconnected and failed inventory physical Android, HarmonyOS, and iOS fail session.start as pre-launch refusals with zero leaked leases")
    func disconnectedPhysicalMobileIsPreLaunchRefusal() throws {
        defer { cleanup() }
        final class InspectingExecutor: RuntimeCommandExecutor {
            let platform: FaberPlatform
            let adbMode: Int // 0=empty, 1=nonzero, 2=malformed
            let recorded = Mutex<[RuntimeCommandSpec]>([])
            init(platform: FaberPlatform, adbMode: Int = 0) {
                self.platform = platform
                self.adbMode = adbMode
            }
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                recorded.withLock { $0.append(spec) }
                if platform == .android, spec.executable.hasSuffix("adb"), spec.arguments == ["devices"] {
                    switch adbMode {
                    case 1: return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "adb server error")
                    case 2: return RuntimeCommandOutput(exitCode: 0, stdoutString: "garbage output\n")
                    default: return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\n")
                    }
                }
                if platform == .harmony {
                    if spec.executable == "which", spec.arguments == ["hdc"] {
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/hdc\n")
                    }
                    if spec.executable == "hdc", spec.arguments == ["-v"] {
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "hdc 3.0\n")
                    }
                    if spec.executable == "hdc", spec.arguments == ["list", "targets"] {
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "[Empty]\n")
                    }
                    if spec.executable == "which", spec.arguments == ["Emulator"] {
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/Emulator\n")
                    }
                    if spec.executable == "Emulator", spec.arguments == ["-v"] {
                        return RuntimeCommandOutput(exitCode: 0, stdoutString: "Emulator\n")
                    }
                }
                if platform == .ios, spec.executable == "xcrun", spec.arguments.first == "devicectl",
                   let outIdx = spec.arguments.firstIndex(of: "--json-output"),
                   spec.arguments.indices.contains(outIdx + 1) {
                    try Data(#"{"result":{"devices":[]}}"#.utf8).write(to: URL(fileURLWithPath: spec.arguments[outIdx + 1]))
                    return RuntimeCommandOutput(exitCode: 0)
                }
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "unexpected \(spec.displayString)")
            }
        }
        let iosUDID = "00008130-001234567890001e"
        let cases: [(FaberPlatform, String, Int, String)] = [
            (.android, "physical:203.0.113.10:5555", 0, "not connected"),
            (.android, "physical:203.0.113.10:5555", 1, "inventory"),
            (.android, "physical:203.0.113.10:5555", 2, "inventory"),
            (.harmony, "physical:203.0.113.20:8710", 0, "not connected"),
            (.ios, "physical:\(iosUDID)", 0, "devicectl"),
        ]
        for (platform, device, adbMode, expectedDiagnostic) in cases {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-disc-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let paths = DaemonPaths(rootURL: dir)
            let cfgDir = paths.machinesConfigURL.deletingLastPathComponent()
            let dirPath = dir.standardizedFileURL.path
            let cfgPath = cfgDir.standardizedFileURL.path
            guard cfgPath == dirPath || cfgPath.hasPrefix(dirPath + "/") else {
                Issue.record("machinesConfigURL directory \(cfgPath) escaped fixture \(dirPath)")
                continue
            }
            try FileManager.default.createDirectory(at: cfgDir, withIntermediateDirectories: true)
            let doc = """
            {"schemaVersion":1,"machines":[{"id":"p","name":"p","kind":"physical_device","platforms":["\(platform.rawValue)"],"deviceSerial":"\(device.replacingOccurrences(of: "physical:", with: ""))","enabled":true}],"platforms":{"\(platform.rawValue)":{"activeMode":"physical_device","selectedMachineId":"p"}}}
            """
            try Data(doc.utf8).write(to: paths.machinesConfigURL)
            let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 })
            let exec = InspectingExecutor(platform: platform, adbMode: adbMode)
            let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: exec, vmRootDirectory: dir))
            let router = try DaemonRouter(paths: paths, runtime: runtime, governor: governor)
            // Seed an incompatible emulator capability record on Android to prove physical starts skip emulator posture probes.
            if platform == .android && adbMode == 0 {
                try router.ledger.saveRuntimeCapability(RuntimeCapability(
                    platform: .android,
                    fingerprint: String(repeating: "a", count: 64),
                    checkedAt: "2026-12-25T00:00:00Z",
                    status: "INCOMPATIBLE",
                    passed: [],
                    quarantined: ["emulatorSerial", "posture"],
                    remediation: "emulator broken"
                ))
            }
            let startParams: JSONValue = .object([
                "targetId": .string("handset"),
                "platform": .string(platform.rawValue),
                "device": .string(device),
                "posture": .string("phone"),
            ])
            do {
                _ = try router.handle("session.start", startParams)
                Issue.record("Expected pre-launch refusal for disconnected physical \(platform.rawValue) (mode=\(adbMode))")
            } catch let error as JSONRPCError {
                #expect(error.code == -32003)
                #expect(error.message.localizedCaseInsensitiveContains(expectedDiagnostic))
            } catch let error as LiveRuntimeError {
                guard case .unavailable(let message) = error else {
                    Issue.record("Expected LiveRuntimeError.unavailable for \(platform.rawValue), got \(error)")
                    continue
                }
                #expect(GuestScheduler.isPreLaunchRefusal(error))
                #expect(message.localizedCaseInsensitiveContains(expectedDiagnostic))
            }
            let cmds = exec.recorded.withLock { $0 }
            switch platform {
            case .android:
                #expect(cmds.contains { $0.executable.hasSuffix("adb") && $0.arguments == ["devices"] })
                #expect(!cmds.contains { $0.arguments.contains("monkey") || $0.arguments.contains("start") || $0.executable.contains("emulator") })
            case .harmony:
                #expect(cmds.contains { $0.executable == "hdc" && $0.arguments == ["list", "targets"] })
                #expect(!cmds.contains { $0.arguments.contains("-start") || $0.arguments.contains("aa") })
            case .ios:
                #expect(cmds.contains { $0.executable == "xcrun" && $0.arguments.first == "devicectl" })
                #expect(!cmds.contains { $0.arguments.contains("simctl") || $0.arguments.contains("launch") })
            default:
                Issue.record("Unexpected platform \(platform)")
            }
            #expect(try router.guestScheduler().store.activeRecords().isEmpty)
            #expect(try router.guestScheduler().store.activeGuestInstances().isEmpty)
            #expect(governor.usage.reservedBytes == ResourceGovernor.baselineBytes)
        }
    }

    @Test("reconcileLiveStop releases only the matching physical or remote lease and never refunds local HarmonyOS default emulator")
    func reconcileLiveStopHandlesDetach() throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let scheduler = try GuestScheduler.sharedPersistentScheduler(
            paths: paths,
            governor: ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 }),
            volumeURL: root
        )
        func admitAndLaunch(host: String, guest: String, platform: FaberPlatform, kind: ResourceGovernor.WorkloadKind, jobId: String, sessionId: String, ram: UInt64?) throws {
            guard case .admitted(let lease) = try scheduler.submit(GuestJobRequest(
                host: host, guest: guest, platform: platform, workloadKind: kind, jobId: jobId,
                hostGuestRAMBytes: ram, requiresExclusiveForeground: true, standaloneHostPlatform: false
            ), at: root) else {
                Issue.record("Expected admission for \(jobId)")
                return
            }
            _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processIdentity: sessionId)
        }
        let androidRAM = ResourceGovernor.Reservation(platform: .android).ramBytes
        try admitAndLaunch(host: "local", guest: "mobile:android:physical:203.0.113.10:5555", platform: .android, kind: .native, jobId: "phys-job", sessionId: "android-phys-1", ram: androidRAM)
        try admitAndLaunch(host: "local", guest: "mobile:android:203.0.113.11:5555", platform: .android, kind: .native, jobId: "raw-phys-job", sessionId: "android-phys-raw", ram: androidRAM)
        try admitAndLaunch(host: "local", guest: "mobile:harmony:default", platform: .harmony, kind: .native, jobId: "harmony-default", sessionId: "harmony-local-1", ram: ResourceGovernor.Reservation(platform: .harmony).ramBytes)
        try admitAndLaunch(host: "remote-box.example", guest: "vm:linux:remote-box.example", platform: .linux, kind: .vmGuest, jobId: "remote-job", sessionId: "linux-ssh-1", ram: nil)
        try admitAndLaunch(host: "local", guest: "vm:macos:faber-macos", platform: .macos, kind: .vmGuest, jobId: "vm-job", sessionId: "mac-local-1", ram: ResourceGovernor.Reservation(platform: .macos).ramBytes)

        func activeIDs() throws -> Set<String> {
            Set(try scheduler.store.activeRecords().compactMap(\.processIdentity))
        }

        let before = try scheduler.store.activeRecords()
        #expect(Set(before.compactMap(\.processIdentity)) == ["android-phys-1", "android-phys-raw", "harmony-local-1", "linux-ssh-1", "mac-local-1"])

        try scheduler.reconcileLiveStop(
            LiveActionReceipt(ok: true, platform: .android, sessionId: "android-phys-1", action: "detach", detail: "detached"),
            candidates: before
        )
        #expect(try activeIDs() == ["android-phys-raw", "harmony-local-1", "linux-ssh-1", "mac-local-1"])

        try scheduler.reconcileLiveStop(
            LiveActionReceipt(ok: true, platform: .android, sessionId: "android-phys-raw", action: "detach", detail: "detached"),
            candidates: try scheduler.store.activeRecords()
        )
        #expect(try activeIDs() == ["harmony-local-1", "linux-ssh-1", "mac-local-1"])

        // Default HarmonyOS local emulator attach MUST NOT be treated as physical on detach.
        let localHarmonySession = LiveSession(sessionId: "harmony-local-1", platform: .harmony, device: "127.0.0.1:10555", posture: .phone, host: "local", status: "running", startedAt: "", metadata: ["target": "127.0.0.1:10555"])
        try scheduler.reconcileLiveStop(
            LiveActionReceipt(ok: true, platform: .harmony, sessionId: "harmony-local-1", action: "detach", detail: "detached"),
            candidates: try scheduler.store.activeRecords(),
            session: localHarmonySession
        )
        #expect(try activeIDs() == ["harmony-local-1", "linux-ssh-1", "mac-local-1"])

        try scheduler.reconcileLiveStop(
            LiveActionReceipt(ok: true, platform: .linux, sessionId: "linux-ssh-1", action: "detach", detail: "detached"),
            candidates: try scheduler.store.activeRecords()
        )
        #expect(try activeIDs() == ["harmony-local-1", "mac-local-1"])

        try scheduler.reconcileLiveStop(
            LiveActionReceipt(ok: true, platform: .macos, sessionId: "mac-local-1", action: "detach", detail: "detached"),
            candidates: try scheduler.store.activeRecords()
        )
        #expect(try activeIDs() == ["harmony-local-1", "mac-local-1"])
    }
}
