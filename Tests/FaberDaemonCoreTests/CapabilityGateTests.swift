import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Per-operation runtime quarantine")
struct CapabilityGateTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let operations: [CapabilityOperation] = [.start, .capture, .inspect, .act, .checkpoint, .posture, .audit]

    /// No live adapter may run in these tests. Only recovery stop is expected.
    private struct Guest: SessionRuntime {
        func start(_ request: SessionStart) throws -> LiveSession { throw POSIXError(.EPROTO) }
        func stop(_ session: Session) throws -> StopOutcome { .stopped }
        func inspect(_ request: InspectRequest, session: Session) throws -> InspectObservation { throw POSIXError(.EPROTO) }
        func act(_ request: ActRequest, session: Session, previous: InspectObservation) throws -> ActReceipt {
            throw POSIXError(.EPROTO)
        }
        func prepareTarget(_ values: [String: JSONValue], session: Session) throws -> TargetUpdate {
            throw POSIXError(.EPROTO)
        }
    }

    private func router() throws -> DaemonRouter {
        try DaemonRouter(paths: DaemonPaths(rootURL: root), runtime: Guest(),
                         governor: .init(physicalRAM: 64 << 30, capacity: { _ in .max }))
    }

    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private func record(_ platform: FaberPlatform, failing: Set<String> = [], missing: Set<String> = [],
                        fingerprint: String? = String(repeating: "a", count: 64)) -> RuntimeCapability {
        let passed = CanaryRequirements(platform).all.subtracting(failing).subtracting(missing)
        return RuntimeCapability(platform: platform, fingerprint: fingerprint, checkedAt: "2026-12-17",
                                 status: failing.isEmpty ? "VERIFIED" : "INCOMPATIBLE",
                                 passed: passed.sorted(), quarantined: failing.sorted(), remediation: nil)
    }

    private func denied(_ router: DaemonRouter, _ op: CapabilityOperation, _ platform: FaberPlatform,
                        code: Int64, checks: [String]? = nil) throws {
        do {
            try router.requireCapability(op, for: platform)
            Issue.record("Allowed \(platform.rawValue) \(op.rawValue) with missing or failed proof")
        } catch let error as JSONRPCError {
            guard case .object(let data) = error.data else { throw error }
            #expect(data["exitCode"] == .integer(code))
            #expect(data["status"] == .string(code == 5 ? "INCOMPATIBLE" : "UNKNOWN"))
            #expect(data["operation"] == .string(op.rawValue))
            #expect(data["platform"] == .string(platform.rawValue))
            #expect(error.message.contains("faber doctor"))
            if let checks { #expect(data["quarantined"] == .array(checks.map(JSONValue.string))) }
        }
    }

    /// Named guests have their own inventory and observation drivers. No VM is launched.
    private struct PreviewCommands: RuntimeCommandExecutor {
        let device: String
        var status = "Stopped"
        var reportedDevice: String?
        var missing: String?

        func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            #expect(command.executable == "limactl")
            if command.arguments == ["list", "--json", device] {
                return .init(exitCode: 0, stdoutString: #"{"name":"\#(reportedDevice ?? device)","status":"\#(status)"}"#)
            }
            #expect(command.arguments.prefix(3) == ["shell", device, "--"])
            if command.displayString.contains("grim -s 1 -") {
                return .init(exitCode: missing == "grim" ? 1 : 0, stdout: Data([137, 80, 78, 71, 13, 10, 26, 10]))
            }
            #expect(command.displayString.contains("Atspi"))
            let node = LiveAXNode(automationId: "window", name: "Client", controlType: "Window",
                                  bounds: .init(x: 0, y: 0, width: 800, height: 600),
                                  isEnabled: true, hasKeyboardFocus: false)
            return .init(exitCode: missing == "atspi" ? 1 : 0, stdout: try JSONEncoder().encode(node))
        }
    }

    @Test(arguments: LinuxDesktop.allCases)
    func namedLinuxGuestUsesOnlyItsOwnProof(_ desktop: LinuxDesktop) throws {
        defer { cleanup() }
        let paths = DaemonPaths(rootURL: root)
        let device = desktop.defaultDevice
        let executor = PreviewCommands(device: device)
        let runtime = RuntimeSessions(paths: paths, windows: LocalVMManager(executor: executor, vmRootDirectory: root))
        let router = try DaemonRouter(paths: paths, runtime: runtime,
                                      governor: .init(physicalRAM: 8 << 30, capacity: { _ in .max }))
        let failed = record(.linux, failing: ["verifiedStop", "grimPNG", "atSPI2"])
        try router.ledger.saveRuntimeCapability(failed)
        let manifest = root.appending(path: "faber.yaml")
        let dir = "linux/\(desktop.rawValue)"
        let id = "linux-\(desktop.rawValue)"
        try """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          \(id):
            platform: linux
            desktop: \(desktop.rawValue)
            app: \(dir)/build/mochie-\(desktop.rawValue)
            sourcePaths: [\(dir), core]
            build: {on: target, argv: [make, -C, \(dir), build], timeoutMs: 300000}
        """.write(to: manifest, atomically: true, encoding: .utf8)
        let request = SessionStart(targetId: id, platform: .linux, device: device, posture: nil,
                                   viewport: nil, baseURL: nil, bundleId: nil, manifestPath: manifest.path)
        try router.requireStartCapability(request)
        let preview = try #require(try LinuxPreview(path: manifest.path, targetId: id, device: device))
        #expect(try preview.inventoryState(executor: executor) == "stopped")
        #expect(try preview.inventoryState(executor: PreviewCommands(device: device, status: "Running")) == "running")
        #expect(throws: JSONRPCError.self) {
            try preview.inventoryState(executor: PreviewCommands(device: device, reportedDevice: "other-guest"))
        }
        #expect(throws: JSONRPCError.self) {
            try preview.inventoryState(executor: PreviewCommands(device: device, status: "Broken"))
        }
        let live = LiveSession(sessionId: "fixture", platform: .linux, device: device, posture: .desktop,
                               host: "local", status: "running", startedAt: "")
        try preview.probe(.inspect, live: live, executor: executor)
        let noCapture = PreviewCommands(device: device, missing: "grim")
        let noTree = PreviewCommands(device: device, missing: "atspi")
        try preview.probe(.act, live: live, executor: noCapture)
        try preview.probe(.capture, live: live, executor: noTree)
        #expect(throws: JSONRPCError.self) { try preview.probe(.inspect, live: live, executor: noCapture) }
        #expect(throws: JSONRPCError.self) { try preview.probe(.inspect, live: live, executor: noTree) }
        let stale = try router.ledger.startSession(targetId: id, platform: .linux, device: device, manifestPath: manifest.path)
        #expect(throws: JSONRPCError.self) { try router.requireCapability(.inspect, for: stale) }
        try denied(router, .start, .linux, code: 5, checks: ["verifiedStop"])
        try denied(router, .inspect, .linux, code: 5, checks: ["atSPI2", "grimPNG"])
        #expect(router.governor.usage.activeHeavyVMs == 0)
    }

    @Test func legacyPreviewRemainsAvailableUntilDoctorHasARecord() throws {
        defer { cleanup() }
        let router = try router()
        for platform in FaberPlatform.allCases {
            for op in operations { try router.requireCapability(op, for: platform) }
            #expect(try router.ledger.runtimeCapability(platform, includePending: true) == nil)
        }
        try router.ledger.invalidateRuntimeCapability(.linux)
        try denied(router, .start, .linux, code: 3)
        try denied(router, .inspect, .linux, code: 3)
        try router.requireCapability(.inspect, for: .windows)
        try router.ledger.saveRuntimeCapability(record(.linux))
        try router.requireCapability(.inspect, for: .linux)
    }

    @Test("A managed mobile record requires a matching live and retained fingerprint on every operation")
    func managedFingerprints() throws {
        defer { cleanup() }
        let router = try router()
        let paths = DaemonPaths(rootURL: root)
        let dir = paths.mobileVMRoot.appending(path: "ios")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let agent = dir.appending(path: "agent")
        for name in ["tool", "agent", "image"] {
            try Data(name.utf8).write(to: dir.appending(path: name))
        }
        let candidate = MobileTargetInstallation(platform: .ios, name: "sim", sdkVersion: "26.0",
            runtimeID: "iOS-26-0", phone: UUID().uuidString, imageEvidence: dir.appending(path: "image").path,
            toolchain: dir.appending(path: "tool").path, agent: agent.path)
        let file = dir.appending(path: "installation.json")
        try JSONEncoder().encode(candidate).write(to: file)
        try denied(router, .start, .ios, code: 3)
        let inputs = try LocalRuntimeCanary(paths: paths).inputs(for: .ios)
        let identity = try inputs.identity()
        try VerifiedRuntimePair(root: dir).publish(inputs, identity: identity)
        try router.ledger.saveRuntimeCapability(record(.ios, fingerprint: identity.fingerprint))
        try router.requireCapability(.start, for: .ios)
        try router.requireCapability(.capture, for: .ios)
        try Data("other".utf8).write(to: agent, options: .atomic)
        try denied(router, .act, .ios, code: 3)
        try Data("agent".utf8).write(to: agent, options: .atomic)
        try router.requireCapability(.act, for: .ios)
        try Data("damage".utf8).write(to: dir.appending(path: "verified-current/image"))
        try denied(router, .inspect, .ios, code: 3)
        try FileManager.default.removeItem(at: file)
        try denied(router, .start, .ios, code: 3)
    }

    @Test func matrixCoversEveryCanaryWithoutInventingProof() throws {
        defer { cleanup() }
        let router = try router()
        for platform in FaberPlatform.allCases {
            let all = Set(operations.flatMap { $0.requirements(for: platform) })
            #expect(all == CanaryRequirements(platform).all)
            try router.ledger.saveRuntimeCapability(record(platform))
            for op in operations { try router.requireCapability(op, for: platform) }
        }
    }

    @Test func isolateBrokenOperationsAndDifferentiateOmissionFromFailure() throws {
        defer { cleanup() }
        let router = try router()
        try router.ledger.saveRuntimeCapability(record(.linux, failing: ["grimPNG"], missing: ["notoSansCJKSC"]))
        try denied(router, .inspect, .linux, code: 5, checks: ["grimPNG"])
        try denied(router, .capture, .linux, code: 5, checks: ["grimPNG"])
        try denied(router, .audit, .linux, code: 3, checks: ["notoSansCJKSC"])
        try router.requireCapability(.act, for: .linux)
        try router.requireCapability(.start, for: .linux)
        try router.requireCapability(.checkpoint, for: .linux)
        try router.ledger.saveRuntimeCapability(record(.web, failing: ["axeCore"]))
        try denied(router, .audit, .web, code: 5, checks: ["axeCore"])
        try router.requireCapability(.inspect, for: .web)
        try router.requireCapability(.act, for: .web)
        try router.ledger.saveRuntimeCapability(record(.android, failing: ["posture"]))
        try denied(router, .posture, .android, code: 5, checks: ["posture"])
        try router.requireCapability(.inspect, for: .android)
    }

    @Test func blockIncompleteProofAndKeepMonitorFailureIndependentOfCapture() throws {
        defer { cleanup() }
        let router = try router()
        try router.ledger.saveRuntimeCapability(record(.windows, failing: ["qmpQueryCommands"]))
        try denied(router, .checkpoint, .windows, code: 5, checks: ["qmpQueryCommands"])
        try router.requireCapability(.capture, for: .windows)
        try router.ledger.saveRuntimeCapability(record(.macos, missing: ["axUIElement"]))
        try denied(router, .inspect, .macos, code: 3, checks: ["axUIElement"])
        try denied(router, .act, .macos, code: 3, checks: ["axUIElement"])
        try router.requireCapability(.capture, for: .macos)
        try router.ledger.saveRuntimeCapability(record(.ios, fingerprint: nil))
        try denied(router, .start, .ios, code: 3)
    }

    @Test func newActionsAreRejectedBeforeJournalingButKnownResultsRemainReadable() throws {
        defer { cleanup() }
        let router = try router()
        let session = try router.ledger.startSession(targetId: "web", platform: .web)
        let observation = try InspectObservation(
            session: session.session, epoch: session.epoch, snapshot: "p1", revision: 1,
            expiresInMs: 30_000, platform: .web,
            frame: InspectFrame(clean: InspectImage(image: "clean.png", px: [320, 400]),
                                unit: .csspx, toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill),
            nodes: [], consistency: .instrumented, settle: .stable)
        try router.ledger.saveSnapshot(observation)
        func action(_ id: String) throws -> ActRequest {
            try ActRequest(session: session.session, epoch: session.epoch, snapshot: "p1", actionId: id,
                           action: .init(op: .type, text: "sample"), timeoutMs: 500)
        }
        let acknowledged = try action("a1")
        let receipt = try router.ledger.performAction(acknowledged) {
            try ActReceipt(session: session.session, epoch: session.epoch, snapshot: "p1", actionId: "a1",
                           dispatch: .sent, effect: .verified, settle: .stable)
        }
        try router.ledger.saveRuntimeCapability(record(.web, failing: ["ax"]))
        let replay = try router.handle("act", JSONValue(encoding: acknowledged)).decode(ActReceipt.self)
        #expect(replay == receipt)
        do {
            _ = try router.handle("act", JSONValue(encoding: action("a2")))
            Issue.record("Dispatched a new action while the semantic driver was unavailable")
        } catch let error as JSONRPCError {
            guard case .object(let fields) = error.data else { throw error }
            #expect(fields["exitCode"] == .integer(5))
        }
        #expect(try !router.ledger.hasRecordedAction("a2"))
    }

    @Test func blockUnsafeStartsBeforeDriverDispatchButAlwaysPermitRecoveryStop() throws {
        defer { cleanup() }
        let router = try router()
        try router.ledger.saveRuntimeCapability(record(.linux, failing: ["verifiedStop"]))
        do {
            _ = try router.handle("session.start", .object(["targetId": .string("vm"), "platform": .string("linux")]))
            Issue.record("Started a guest without a working stop operation")
        } catch let error as JSONRPCError {
            guard case .object(let fields) = error.data else { throw error }
            #expect(fields["exitCode"] == .integer(5))
            #expect(fields["operation"] == .string("start"))
        }
        #expect(router.governor.usage.activeHeavyVMs == 0)
        let existing = try router.ledger.startSession(targetId: "vm", platform: .linux)
        let result = try router.handle("session.stop", .object(["session": .string(existing.session)]))
        guard case .object(let data) = result else { throw POSIXError(.EPROTO) }
        #expect(data["verifiedDead"] == .bool(true))
    }

    @Test("7x5 connection matrix forbids emulator probes on physical_device and local hypervisors on lan_ssh (#3074)")
    func connectionMatrixProbeIsolation() {
        let forbiddenEmulator: Set<String> = [
            "avdMatch", "emulatorSerial", "devEco61", "emulatorList", "emulatorStart", "hdcEmulator", "simctl",
        ]
        for (platform, transport) in [
            (FaberPlatform.ios, DeviceTransport.devicectl),
            (.android, .usb),
            (.android, .wifiADB),
            (.harmony, .usb),
            (.harmony, .wifiHDC),
        ] {
            for op in operations {
                let reqs = op.requirements(for: platform, mode: .physicalDevice, deviceTransport: transport)
                #expect(reqs.intersection(forbiddenEmulator).isEmpty,
                        "\(platform.rawValue) \(op.rawValue) leaked emulator probes: \(reqs.intersection(forbiddenEmulator))")
            }
        }
        #expect(CapabilityOperation.start.requirements(for: .ios, mode: .physicalDevice, deviceTransport: .devicectl).contains("devicectlUDID"))
        #expect(CapabilityOperation.start.requirements(for: .android, mode: .physicalDevice, deviceTransport: .usb).contains("adbDeviceSerial"))
        #expect(CapabilityOperation.start.requirements(for: .harmony, mode: .physicalDevice, deviceTransport: .wifiHDC).contains("hdcDeviceTarget"))

        let bareMetalStart = CapabilityOperation.start.requirements(for: .linux, mode: .lanSSH, linuxRemoteKind: .bareMetalSSH)
        let bareMetalCap = CapabilityOperation.capture.requirements(for: .linux, mode: .lanSSH, linuxRemoteKind: .bareMetalSSH)
        #expect(bareMetalStart.contains("sshReachable"))
        #expect(!bareMetalStart.contains("limaJSONInventory"))
        #expect(bareMetalCap.contains("remoteDisplay"))
        #expect(!bareMetalCap.contains("limaJSONInventory"))

        let webRemoteURL = CapabilityOperation.start.requirements(for: .web, mode: .lanSSH, webRemoteKind: .remoteURL)
        let webRemoteBrowser = CapabilityOperation.start.requirements(for: .web, mode: .lanSSH, webRemoteKind: .remoteBrowser)
        #expect(webRemoteURL.contains("remoteUrlReachable"))
        #expect(webRemoteURL.contains("browserRevision"))
        #expect(!webRemoteURL.contains("sshReachable"))
        #expect(webRemoteBrowser.contains("sshReachable"))
        #expect(!webRemoteBrowser.contains("remoteUrlReachable"))

        // Invalid combos return empty probe sets (fail closed at start/session gate).
        #expect(CapabilityOperation.start.requirements(for: .web, mode: .physicalDevice).isEmpty)
        #expect(CapabilityOperation.start.requirements(for: .windows, mode: .hostWindowOptIn).isEmpty)
        #expect(CapabilityOperation.start.requirements(for: .ios, mode: .localVM).isEmpty)
    }
}
