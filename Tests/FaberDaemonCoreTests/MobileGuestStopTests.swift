#if !FABER_APP_STORE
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
                         metadata: [String: String] = [:]) throws -> (RuntimeSessions, Session, LiveSessionManager) {
        let paths = DaemonPaths(rootURL: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let session = try ledger.startSession(targetId: "phone", platform: #require(FaberPlatform(rawValue: platform.rawValue)),
                                             device: device, sessionId: "mobile")
        let registry = root.appendingPathComponent("state/live-sessions.json")
        let records = (shared ? ["mobile", "peer"] : ["mobile"]).map {
            LiveSession(sessionId: $0, platform: platform, device: device, posture: .phone, host: host,
                        status: "running", startedAt: "", metadata: metadata.merging(
                            [platform == .ios ? "simulator" : "serial": device]) { _, actual in actual })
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
}
#endif
