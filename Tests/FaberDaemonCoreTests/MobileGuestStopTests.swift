import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Bound mobile shutdown receipts")
struct MobileGuestStopTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let udid = UUID().uuidString
    private let serial = "emulator-5554"
    private let exitedOwner = "p2147483647\ncqemu-system-aarch64-headless\nf39\nf40\n"
    private let header = "List of devices attached\n"
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    @Test func daemonNeverAdoptsAnUnselectedGuest() throws {
        for platform in [LivePlatform.ios, .android] {
            for missing in [nil, "", "booted", "physical-serial"] as [String?] {
                #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(platform, missing) }
            }
        }
        #expect(try RuntimeSessions.boundMobileGuest(.ios, udid) == udid)
        #expect(try RuntimeSessions.boundMobileGuest(.android, serial) == serial)
        #expect(try RuntimeSessions.boundMobileGuest(.android, "avd:qa-36") == "avd:qa-36")

        // Bug #6: physical Wi-Fi ADB/HDC endpoints, physical:<id>, and USB serials/UDIDs in physical_device mode.
        #expect(try RuntimeSessions.boundMobileGuest(.android, "203.0.113.10:5555") == "physical:203.0.113.10:5555")
        #expect(try RuntimeSessions.boundMobileGuest(.android, "203.0.113.10:5555", physicalMode: true) == "physical:203.0.113.10:5555")
        #expect(try RuntimeSessions.boundMobileGuest(.android, "physical:R5CT12345AB") == "physical:R5CT12345AB")
        #expect(try RuntimeSessions.boundMobileGuest(.android, "R5CT12345AB", physicalMode: true) == "physical:R5CT12345AB")
        #expect(try RuntimeSessions.boundMobileGuest(.harmony, "203.0.113.20:8710") == "physical:203.0.113.20:8710")
        #expect(try RuntimeSessions.boundMobileGuest(.harmony, "physical:HARM123456") == "physical:HARM123456")
        #expect(try RuntimeSessions.boundMobileGuest(.harmony, "HARM123456", physicalMode: true) == "physical:HARM123456")
        #expect(try RuntimeSessions.boundMobileGuest(.ios, "physical:00008130-001234567890001E") == "physical:00008130-001234567890001e")
        #expect(try RuntimeSessions.boundMobileGuest(.ios, "00008130-001234567890001E", physicalMode: true) == "physical:00008130-001234567890001e")

        for invalid in ["203.0.113.10:99999", "203.0.113.10:0", "-s", "; rm -rf /", "physical:"] {
            #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(.android, invalid, physicalMode: true) }
            #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(.harmony, invalid, physicalMode: true) }
        }
        #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(.android, "emulator-5554", physicalMode: true) }
        #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(.android, "avd:qa-36", physicalMode: true) }
        #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(.harmony, "127.0.0.1:10555", physicalMode: true) }
        #expect(throws: JSONRPCError.self) { try RuntimeSessions.boundMobileGuest(.harmony, "emulator:faber_harmony", physicalMode: true) }
    }

    private final class Commands: RuntimeCommandExecutor {
        let issued = Mutex<[[String]]>([])
        let replies: [String]
        init(_ replies: [String]) { self.replies = replies }
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let index = issued.withLock { requests in
                requests.append([spec.executable] + spec.arguments)
                return requests.count - 1
            }
            guard replies.indices.contains(index) else { throw POSIXError(.EPROTO) }
            return .init(exitCode: 0, stdoutString: replies[index])
        }
    }

    @Test func launchRequiresAnInstalledAppOnTheSelectedLocalSimulator() throws {
        let bundle = "org.example.fixture"
        let live = LiveSession(sessionId: "mobile", platform: .ios, device: udid, posture: .phone,
            host: "local", status: "running", startedAt: "", metadata: ["simulator": udid, "bundleId": bundle])
        let installed = Commands(["/Test/Fixture.app\n", "org.example.fixture: 111"])
        try RuntimeSessions.launchInstalledSimulatorApp(live, device: udid, app: bundle, executor: installed)
        #expect(installed.issued.withLock { $0 } == [
            ["xcrun", "simctl", "get_app_container", udid, bundle, "app"],
            ["xcrun", "simctl", "launch", udid, bundle]
        ])
        let missing = Commands([""])
        try RuntimeSessions.launchInstalledSimulatorApp(live, device: udid, app: bundle, executor: missing)
        #expect(missing.issued.withLock { $0.count } == 1)
        #expect(throws: JSONRPCError.self) {
            try RuntimeSessions.launchInstalledSimulatorApp(
                live, device: udid, app: bundle, launchArgs: ["--test-mode"], requireInstalled: true, executor: Commands([""])
            )
        }
        let withArgs = Commands(["/Test/Fixture.app\n", "org.example.fixture: 112"])
        try RuntimeSessions.launchInstalledSimulatorApp(
            live, device: udid, app: bundle, launchArgs: ["--loopback-port", "18432"], requireInstalled: true, executor: withArgs
        )
        #expect(withArgs.issued.withLock { $0 } == [
            ["xcrun", "simctl", "get_app_container", udid, bundle, "app"],
            ["xcrun", "simctl", "launch", udid, bundle, "--loopback-port", "18432"]
        ])
        let androidCommands = Commands(["org.example.fixture/.MainActivity\n", "Status: ok\n"])
        try AndroidLiveAdapter(executor: androidCommands).resolveAndLaunchMainActivity(
            serial: serial,
            bundle: bundle,
            host: nil,
            reverifyAVDName: nil,
            launchArgs: ["--es", "mode", "a b; 'c'"]
        )
        #expect(androidCommands.issued.withLock { $0.last } == [
            "adb", "-s", serial, "shell", "am", "start", "-W",
            "-a", "android.intent.action.MAIN",
            "-c", "android.intent.category.LAUNCHER",
            "-n", "org.example.fixture/.MainActivity",
            "'--es'", "'mode'", "'a b; '\\''c'\\'''"
        ])
        let refused = Commands([])
        for (device, app) in [(UUID().uuidString, bundle), (udid, "org.other.app"), ("booted", bundle)] {
            #expect(throws: JSONRPCError.self) {
                try RuntimeSessions.launchInstalledSimulatorApp(live, device: device, app: app, executor: refused)
            }
        }
        #expect(refused.issued.withLock { $0.isEmpty })
    }

    private func fixture(_ platform: LivePlatform, _ device: String, _ commands: Commands,
                         shared: Bool = false, host: String = "local",
                         metadata: [String: String] = [:],
                         includeDefaultBinding: Bool = true) throws -> (RuntimeSessions, Session, LiveSessionManager) {
        let paths = DaemonPaths(rootURL: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let session = try ledger.startSession(targetId: "phone", platform: #require(FaberPlatform(rawValue: platform.rawValue)),
                                             device: device, sessionId: "mobile")
        let registry = root.appendingPathComponent("state/live-sessions.json")
        let defaultBindingKey: String = {
            switch platform {
            case .ios: return "simulator"
            case .android: return "serial"
            case .harmony: return "target"
            default: return "serial"
            }
        }()
        let records = (shared ? ["mobile", "peer"] : ["mobile"]).map {
            let meta = includeDefaultBinding
                ? metadata.merging([defaultBindingKey: device]) { _, actual in actual }
                : metadata
            return LiveSession(sessionId: $0, platform: platform, device: device, posture: .phone, host: host,
                               status: "running", startedAt: "", metadata: meta)
        }
        try JSONEncoder().encode(records).write(to: registry)
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: commands, vmRootDirectory: root))
        return (runtime, session, LiveSessionManager(sessionsFileURL: registry))
    }

    private func inventory(_ state: String) -> String {
        #"{"devices":{"iOS":[{"udid":"\#(udid)","state":"\#(state)"}]}}"#
    }

    @Test func verifiesExactSimulatorBeforeForgetting() throws {
        defer { cleanup() }
        let commands = Commands([inventory("Booted"), "", inventory("Shutdown")])
        let (runtime, session, manager) = try fixture(.ios, udid, commands)
        let outcome = try runtime.stopMobile(session, manager: manager, platform: .ios)
        #expect(outcome == .stopped)
        #expect(try manager.loadSessions().isEmpty)
        #expect(commands.issued.withLock { $0[1] } == ["xcrun", "simctl", "shutdown", udid])
    }

    @Test func successfulConsoleAcknowledgementStillNeedsRemovalFromInventory() throws {
        defer { cleanup() }
        let commands = Commands([header + "other device usb:1\n\(serial) device\n", exitedOwner, "OK: killing emulator, bye bye\nOK\n",
                                 header + "\(serial) offline\n", header + "other device usb:1\n"])
        let (runtime, session, manager) = try fixture(.android, serial, commands)
        let outcome = try runtime.stopMobile(session, manager: manager, platform: .android)
        #expect(outcome == .stopped)
        #expect(try manager.loadSessions().isEmpty)
        #expect(commands.issued.withLock { $0.count } == 5)
        #expect(commands.issued.withLock { $0[2] } == ["adb", "-s", serial, "emu", "kill"])
    }

    @Test(arguments: ["booted", "usb-phone", "emulator-x", "harmony", "remote"])
    func refusesUnsafeSelectorOrUnprovenRuntime(_ value: String) throws {
        defer { cleanup() }
        let platform: LivePlatform = value == "booted" ? .ios : value == "harmony" ? .harmony : .android
        let commands = Commands([])
        let (runtime, session, manager) = try fixture(platform, value == "remote" ? serial : value,
                                                     commands, host: value == "remote" ? "remote" : "local")
        #expect(throws: JSONRPCError.self) { try runtime.stopMobile(session, manager: manager, platform: platform) }
        #expect(try manager.loadSessions().count == 1)
        #expect(commands.issued.withLock { $0.isEmpty })
    }

    @Test func failedShutdownProofRetainsRegistration() throws {
        defer { cleanup() }
        let commands = Commands([header + "\(serial) device\n", exitedOwner, "OK\n", ""])
        let (runtime, session, manager) = try fixture(.android, serial, commands)
        #expect(throws: JSONRPCError.self) { try runtime.stopMobile(session, manager: manager, platform: .android) }
        #expect(try manager.loadSessions().count == 1)
    }

    @Test(arguments: ["", "p42\ncother\n", "p42\ncqemu-system-x86_64\np43\ncqemu-system-x86_64\n"])
    func unconfirmedConsoleNeverReceivesKill(_ owner: String) throws {
        defer { cleanup() }
        let commands = Commands([header + "\(serial) device\n", owner])
        let (runtime, session, manager) = try fixture(.android, serial, commands)
        #expect(throws: JSONRPCError.self) { try runtime.stopMobile(session, manager: manager, platform: .android) }
        #expect(try manager.loadSessions().count == 1)
        #expect(commands.issued.withLock { $0.last } == ["/usr/sbin/lsof", "-nP", "+c", "0", "-Fpc", "-iTCP:5554", "-sTCP:LISTEN"])
    }

    @Test func anExistingProcessOrInvalidPIDIsNotAnExitReceipt() {
        #expect(!RuntimeSessions.emulatorExited(ProcessInfo.processInfo.processIdentifier))
        #expect(!RuntimeSessions.emulatorExited(-1))
        #expect(!RuntimeSessions.emulatorExited(0))
    }

    @Test func reusedSerialNeverReceivesKill() throws {
        defer { cleanup() }
        let commands = Commands([header + "\(serial) device\n", "OtherAVD\nOK\n"])
        let adb = "/sdk/platform-tools/adb"
        let (runtime, session, manager) = try fixture(.android, serial, commands,
            metadata: ["adb": adb, "avdName": "FaberFold"])
        #expect(throws: JSONRPCError.self) { try runtime.stopMobile(session, manager: manager, platform: .android) }
        #expect(try manager.loadSessions().count == 1)
        #expect(commands.issued.withLock { $0 } == [[adb, "devices", "-l"], [adb, "-s", serial, "emu", "avd", "name"]])
    }

    @Test func daemonOnlyRefundsAfterTheBoundSimulatorReportsShutdown() throws {
        defer { cleanup() }
        let commands = Commands([inventory("Booted"), "", #"{"devices":{}}"#, inventory("Shutdown")])
        let (runtime, session, manager) = try fixture(.ios, udid, commands)
        let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in .max })
        let router = try DaemonRouter(paths: .init(rootURL: root), runtime: runtime, governor: governor)
        try router.recoverReservations()
        let before = governor.usage
        #expect(before.reservedBytes > ResourceGovernor.baselineBytes)
        let params = JSONValue.object(["session": .string(session.session)])
        #expect(throws: JSONRPCError.self) { try router.handle("session.stop", params) }
        #expect(try manager.loadSessions().count == 1)
        #expect(governor.usage == before)
        _ = try router.handle("session.stop", params)
        #expect(governor.usage.reservedBytes == ResourceGovernor.baselineBytes)
        #expect(try manager.loadSessions().isEmpty)
        #expect(try router.ledger.sessions().isEmpty)
    }

    @Test func sharedGuestOnlyDropsThisRegistration() throws {
        defer { cleanup() }
        let commands = Commands([])
        let (runtime, session, manager) = try fixture(.ios, udid, commands, shared: true)
        let outcome = try runtime.stopMobile(session, manager: manager, platform: .ios)
        #expect(outcome == .detached)
        #expect(try manager.loadSessions().map(\.sessionId) == ["peer"])
        #expect(commands.issued.withLock { $0.isEmpty })
    }

    @Test func physicalMobileSessionDetachesWithoutShuttingDownHandset() throws {
        defer { cleanup() }
        let commands = Commands([])
        let (runtime, session, manager) = try fixture(
            .android,
            "203.0.113.10:5555",
            commands,
            metadata: ["deviceClass": "physical", "serial": "203.0.113.10:5555"],
            includeDefaultBinding: false
        )
        let outcome = try runtime.stopMobile(session, manager: manager, platform: .android)
        #expect(outcome == .physicalDetached)
        #expect(try manager.loadSessions().isEmpty)
        #expect(commands.issued.withLock { $0.isEmpty })
    }

    @Test("Sole physical Android, HarmonyOS, and iOS sessions detach cleanly via DaemonRouter and release lease + host reservation")
    func physicalMobileDaemonStopReleasesLeaseAndHostReservation() throws {
        let iosUDID = "00008130-001234567890001E"
        let cases: [(LivePlatform, String, [String: String])] = [
            (.android, "203.0.113.10:5555", ["deviceClass": "physical", "serial": "203.0.113.10:5555"]),
            (.harmony, "203.0.113.20:8710", ["deviceClass": "physical", "target": "203.0.113.20:8710"]),
            (.ios, iosUDID, ["connectionMode": MachineConnectionMode.physicalDevice.rawValue, "deviceUDID": iosUDID]),
        ]
        for (platform, device, meta) in cases {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-phys-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("state"), withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let paths = DaemonPaths(rootURL: dir)
            let commands = Commands([])
            let ledger = try SQLiteLedger(url: paths.databaseURL)
            let faberPlatform = try #require(FaberPlatform(rawValue: platform.rawValue))
            let session = try ledger.startSession(targetId: "handset", platform: faberPlatform, device: device, sessionId: "phys-\(platform.rawValue)")
            let record = LiveSession(sessionId: session.session, platform: platform, device: device, posture: .phone,
                                     host: "local", status: "running", startedAt: "", metadata: meta)
            try JSONEncoder().encode([record]).write(to: paths.liveSessionsURL)
            let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: commands, vmRootDirectory: dir))
            let governor = ResourceGovernor(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 })
            let router = try DaemonRouter(paths: paths, runtime: runtime, governor: governor)
            let scheduler = try router.guestScheduler()
            let key = GuestScheduler.canonicalGuestDescriptor(platform: faberPlatform, device: device, targetId: "handset")
            guard case .admitted(let lease) = try scheduler.submit(GuestJobRequest(
                guest: key.guest,
                platform: faberPlatform,
                workloadKind: key.workloadKind,
                jobId: session.session,
                hostGuestRAMBytes: ResourceGovernor.Reservation(platform: faberPlatform).ramBytes,
                requiresExclusiveForeground: true,
                standaloneHostPlatform: key.standaloneHostPlatform
            ), at: dir) else {
                Issue.record("Expected admitted lease for physical \(platform.rawValue) session")
                return
            }
            _ = try scheduler.confirmLaunched(leaseId: lease.leaseId, processIdentity: session.session)
            #expect(try !scheduler.store.activeRecords().isEmpty)
            #expect(try !scheduler.store.activeGuestInstances().isEmpty)

            let reply = try router.handle("session.stop", .object(["session": .string(session.session)]))
            guard case .object(let obj) = reply else {
                Issue.record("Expected object reply from session.stop for \(platform.rawValue)")
                return
            }
            #expect(obj["ok"] == .bool(true))
            #expect(obj["verifiedDead"] == .bool(false))
            #expect(obj["detached"] == .bool(true))
            #expect(try LiveSessionManager(sessionsFileURL: paths.liveSessionsURL).loadSessions().isEmpty)
            #expect(try router.ledger.sessions().isEmpty)
            #expect(try router.guestScheduler().store.activeRecords().isEmpty)
            #expect(try router.guestScheduler().store.activeGuestInstances().isEmpty)
            #expect(governor.usage.reservedBytes == ResourceGovernor.baselineBytes)
            #expect(commands.issued.withLock { $0.isEmpty })
        }
    }

    @Test("MobileObservationDriver.bound accepts IOSLiveAdapter physical shape and rejects mismatched UDID or simulator")
    func mobileObservationDriverPhysicalIdentityParity() throws {
        let iosUDID = "00008130-001234567890001E"
        let driver = MobileObservationDriver(executor: Commands([]))
        let validIOS = LiveSession(
            sessionId: "ios-dev-1", platform: .ios, device: iosUDID, posture: .phone,
            host: "local", status: "running", startedAt: "",
            metadata: ["connectionMode": MachineConnectionMode.physicalDevice.rawValue, "deviceUDID": iosUDID]
        )
        #expect(try driver.bound(validIOS) == iosUDID)
        #expect(MobileObservationDriver.isPhysicalSession(validIOS))

        let mismatchedUDID = LiveSession(
            sessionId: "ios-dev-2", platform: .ios, device: iosUDID, posture: .phone,
            host: "local", status: "running", startedAt: "",
            metadata: ["connectionMode": MachineConnectionMode.physicalDevice.rawValue, "deviceUDID": "00008130-OTHER0000000000"]
        )
        #expect(!MobileObservationDriver.isPhysicalSession(mismatchedUDID))
        #expect(throws: LiveRuntimeError.self) { _ = try driver.bound(mismatchedUDID) }

        let simulatorWithPhysicalTag = LiveSession(
            sessionId: "ios-sim-1", platform: .ios, device: udid, posture: .phone,
            host: "local", status: "running", startedAt: "",
            metadata: ["connectionMode": MachineConnectionMode.physicalDevice.rawValue, "deviceUDID": udid, "simulator": udid]
        )
        #expect(!MobileObservationDriver.isPhysicalSession(simulatorWithPhysicalTag))
        #expect(throws: LiveRuntimeError.self) { _ = try driver.bound(simulatorWithPhysicalTag) }

        let emulatorAsPhysical = LiveSession(
            sessionId: "android-emu-1", platform: .android, device: "emulator-5554", posture: .phone,
            host: "local", status: "running", startedAt: "",
            metadata: ["deviceClass": "physical", "serial": "emulator-5554"]
        )
        #expect(!MobileObservationDriver.isPhysicalSession(emulatorAsPhysical))
    }

    @Test("Physical Android start resolves and launches main activity and fails closed on missing activity or Status: ok")
    func physicalAndroidStartLaunchesMainActivity() throws {
        let phone = "R5CT12345AB"
        let bundle = "org.example.fixture"
        let okExec = Commands([
            "List of devices attached\n\(phone)\tdevice\n",
            "\(bundle)/.MainActivity\n",
            "Starting: Intent { act=android.intent.action.MAIN }\nStatus: ok\n",
            "scrcpy 5.1\n",
        ])
        let adapter = AndroidLiveAdapter(executor: okExec, adbExecutable: "adb")
        let session = try adapter.start(options: LiveStartOptions(device: "physical:\(phone)", bundleId: bundle))
        #expect(session.device == phone)
        #expect(session.metadata["deviceClass"] == "physical")
        let cmds = okExec.issued.withLock { $0 }
        #expect(cmds.contains { $0 == ["adb", "-s", phone, "shell", "cmd", "package", "resolve-activity", "--brief", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-p", bundle] })
        #expect(cmds.contains { $0 == ["adb", "-s", phone, "shell", "am", "start", "-W", "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-n", "\(bundle)/.MainActivity"] })

        let noActivityExec = Commands([
            "List of devices attached\n\(phone)\tdevice\n",
            "No activity found\n",
        ])
        #expect(throws: LiveRuntimeError.self) {
            _ = try AndroidLiveAdapter(executor: noActivityExec, adbExecutable: "adb")
                .start(options: LiveStartOptions(device: "physical:\(phone)", bundleId: bundle))
        }

        let noStatusOKExec = Commands([
            "List of devices attached\n\(phone)\tdevice\n",
            "\(bundle)/.MainActivity\n",
            "Starting: Intent { act=android.intent.action.MAIN }\nError: Activity not started\n",
        ])
        #expect(throws: LiveRuntimeError.self) {
            _ = try AndroidLiveAdapter(executor: noStatusOKExec, adbExecutable: "adb")
                .start(options: LiveStartOptions(device: "physical:\(phone)", bundleId: bundle))
        }
    }

    @Test("CLI LiveRunnerRegistry.stopSession detaches sole physical iPhone without simctl shutdown")
    func cliStopDetachesSolePhysicalIPhone() throws {
        defer { cleanup() }
        let exec = Commands([])
        let ios = IOSLiveAdapter(executor: exec)
        let registryURL = root.appendingPathComponent("state/live-sessions.json")
        let wallURL = root.appendingPathComponent("state/live-wall-state.json")
        let registry = RunnerProfileRegistry()
        let runner = LiveRunnerRegistry(
            executor: exec,
            adapters: [.ios: ios],
            runnerRegistry: registry,
            sessionStore: LiveSessionStore(sessionsFileURL: registryURL, runnerRegistry: registry),
            liveWallStateStore: LiveWallStateStore(fileURL: wallURL)
        )
        let physUDID = "00008130-001234567890001e"
        let physicalSession = LiveSession(
            sessionId: "ios-dev-sole",
            platform: .ios,
            device: physUDID,
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: [
                "connectionMode": MachineConnectionMode.physicalDevice.rawValue,
                "deviceUDID": physUDID,
            ]
        )
        let receipt = try runner.stopSession(physicalSession, adapter: ios, host: nil, peers: [])
        #expect(receipt.ok)
        #expect(receipt.action == "detach")
        #expect(exec.issued.withLock { $0 }.isEmpty)
    }

    @Test("Physical HarmonyOS foldable verifies hardware posture via hidumper without calling emulator posture control")
    func physicalHarmonyFoldableVerifiesPostureWithoutEmulatorControl() throws {
        let serial = "HARM123456"
        final class FoldExecutor: RuntimeCommandExecutor {
            let serial: String
            let dumpReply: Mutex<String>
            let cmds = Mutex<[[String]]>([])
            init(serial: String, _ dumpReply: String) {
                self.serial = serial
                self.dumpReply = Mutex(dumpReply)
            }
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                cmds.withLock { $0.append([spec.executable] + spec.arguments) }
                if spec.executable == "which", spec.arguments == ["hdc"] {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/hdc\n")
                }
                if spec.executable == "hdc", spec.arguments == ["-v"] {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "hdc 3.0\n")
                }
                if spec.executable == "which", spec.arguments == ["Emulator"] {
                    return RuntimeCommandOutput(exitCode: 1, stdoutString: "")
                }
                if spec.executable == "Emulator", spec.arguments == ["-v"] {
                    return RuntimeCommandOutput(exitCode: 1, stdoutString: "")
                }
                if spec.executable == "hdc", spec.arguments == ["list", "targets"] {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "\(serial)\n")
                }
                if spec.executable == "hdc", spec.arguments.contains("hidumper") {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: dumpReply.withLock { $0 })
                }
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "unexpected")
            }
        }
        let okExec = FoldExecutor(serial: serial, "foldStatus: EXPANDED\n")
        let adapter = HarmonyOSLiveAdapter(executor: okExec)
        let session = try adapter.start(options: LiveStartOptions(device: "physical:\(serial)", posture: .unfolded))
        #expect(session.device == serial)
        #expect(session.metadata["deviceClass"] == "physical")
        let okCmds = okExec.cmds.withLock { $0 }
        #expect(okCmds.contains { $0.contains("hidumper") && $0.contains("-a") })
        #expect(!okCmds.contains { $0.contains("-foldmode") || $0.contains("-foldedState") })

        let mismatchExec = FoldExecutor(serial: serial, "foldStatus: FOLDED\n")
        do {
            _ = try HarmonyOSLiveAdapter(executor: mismatchExec)
                .start(options: LiveStartOptions(device: "physical:\(serial)", posture: .unfolded))
            Issue.record("Expected unavailable error on mismatched physical HarmonyOS foldable posture")
        } catch let error as LiveRuntimeError {
            guard case .unavailable = error else {
                Issue.record("Expected LiveRuntimeError.unavailable, got \(error)")
                return
            }
        }
    }

}
