#if !FABER_APP_STORE
import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore
@testable import FaberRuntime

@Suite("Built-in disposable mobile runtime qualification")
struct MobileRuntimeCanaryTests {
    private enum Fault { case none, wrongRuntime, existingUDID, lingeringUDID, noCLI, invalidPNG, emptyTree, wrongKind, lostHDC, noFold }

    /// Replace both command execution and media I/O. The production canary
    /// still has to correlate every guest identity and prove its own teardown.
    private final class Guest: RuntimeCommandExecutor, NativeObservationDriver {
        struct State {
            var commands: [[String]] = []
            var booted = false
            var target: String?
            var stopped = false
            var frames: [LiveSession] = []
            var trees: [String] = []
            var closed: [String] = []
        }

        private let state = Mutex(State())
        let fault: Fault
        let installed: MobileTargetInstallation
        let temporary = UUID().uuidString
        let model = "com.apple.CoreSimulator.SimDeviceType.iPhone-16"
        var history: State { state.withLock { $0 } }
        var canary: MobileRuntimeCanary { .init(installed, executor: self, driver: self) }

        init(_ platform: LivePlatform, _ fault: Fault = .none) {
            self.fault = fault
            let sdk = "/fixture/\(UUID().uuidString)"
            let version = platform == .ios ? "26.0" : platform == .android ? "36" : "api-12"
            let runtime = platform == .ios ? "com.apple.CoreSimulator.SimRuntime.iOS-26-0"
                : platform == .android ? "system-images;android-36;google_apis;arm64-v8a" : "HarmonyOS 5.0.0(12)"
            installed = .init(platform: platform, name: "fixture", sdkVersion: version, runtimeID: runtime,
                phone: platform == .ios ? UUID().uuidString : "phone", foldable: platform == .ios ? nil : "fold",
                sdkRoot: sdk, emulator: sdk + "/Emulator", hdc: sdk + "/hdc", imageEvidence: sdk + "/image",
                toolchain: sdk + (platform == .ios ? "/simctl" : "/Emulator"), agent: sdk + "/agent")
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let a = spec.arguments
            let text: String = try state.withLock { s in
                s.commands.append(a)
                if a == ["list", "-j"] {
                    let runtime = installed.runtimeID
                    let device: [String: Any] = ["udid": installed.phone, "state": "Shutdown", "isAvailable": true,
                                                "deviceTypeIdentifier": model]
                    var devices = [runtime: [device]]
                    if s.booted {
                        let key = fault == .wrongRuntime ? "other" : runtime
                        devices[key, default: []].append(["udid": temporary, "state": "Booted",
                            "isAvailable": true, "deviceTypeIdentifier": model])
                    }
                    let data = try JSONSerialization.data(withJSONObject: ["devices": devices, "runtimes": [
                        ["identifier": runtime, "version": installed.sdkVersion, "isAvailable": true]
                    ]])
                    return String(decoding: data, as: UTF8.self)
                }
                if a == ["list", "targets"] {
                    guard !s.stopped || fault != .lostHDC else { return "[W] HDC inventory unavailable" }
                    return s.target ?? "[Empty]"
                }
                switch a.first {
                case "create": return fault == .existingUDID ? installed.phone : temporary
                case "boot": s.booted = true
                case "bootstatus", "shutdown", "-create", "-delete": break
                case "delete": s.booted = fault == .lingeringUDID
                case "-list-avds": return fault == .noFold ? "phone\nfold-other" : "phone\nfold"
                case "-help": return fault == .noCLI ? "Unknown option" : "DevEco Emulator 6.1.0\n-list -start -stop -create -delete -hdcPort"
                case "-list": return #"[{"name":"phone"},{"name":"fold"}]"#
                case "-start":
                    guard let i = a.firstIndex(of: "-hdcPort"), a.indices.contains(i + 1) else { throw POSIXError(.EINVAL) }
                    s.target = "127.0.0.1:" + a[i + 1]
                case "-stop": s.stopped = true; s.target = nil
                default: throw POSIXError(.ENOTSUP)
                }
                return ""
            }
            return .init(exitCode: 0, stdoutString: text)
        }

        func frame(_ session: LiveSession) throws -> NativeFrame {
            state.withLock { $0.frames.append(session) }
            let png = fault == .invalidPNG ? Data("bad frame".utf8) : InMemoryWebTransport.solidPNG(width: 80, height: 60)
            let sampled = (session.platform == .harmony) != (fault == .wrongKind)
            return .init(png: png, scale: 2, captureKind: sampled ? .sampledPreview : .continuousVideo)
        }
        func tree(_ session: LiveSession) throws -> [RawAccessibilityNode] {
            state.withLock { $0.trees.append(session.sessionId) }
            return fault == .emptyTree ? [] : [.init(role: "button", name: "Canary", x: 2, y: 2,
                width: 20, height: 12, interactive: true, enabled: true)]
        }
        func close(_ session: LiveSession) { state.withLock { $0.closed.append(session.sessionId) } }
        func logs(_ session: LiveSession) throws -> [WebConsoleLine] { [] }
        func send(_ action: LiveInputAction, session: LiveSession) throws { throw POSIXError(.ENOTSUP) }
    }

    @Test("Simulator qualification probes an independent UDID and verifies deletion")
    func simulator() throws {
        let g = Guest(.ios)
        var run = CanaryRun()
        #expect(try g.canary.discover().passed == CanaryRequirements(.ios).discover)
        let proof = try g.canary.run(&run)
        #expect(proof.passed == CanaryRequirements(.ios).canary && proof.failed.isEmpty)
        #expect(!run.mayBeRunning)
        let history = g.history
        #expect(history.commands.contains(["create", "Faber-" + run.instance, g.model, g.installed.runtimeID]))
        #expect(history.commands.contains(["bootstatus", g.temporary, "-b"]))
        #expect(history.commands.suffix(3) == [["shutdown", g.temporary], ["delete", g.temporary], ["list", "-j"]])
        #expect(!history.commands.contains { $0.contains(g.installed.phone) })
        #expect(history.frames.first?.device == g.temporary)
        #expect(history.frames.first?.metadata["installationAgent"] == g.installed.agent)
        #expect(history.trees == [run.instance] && history.closed == [run.instance])
    }

    @Test("An existing Simulator UDID never receives boot, shutdown or delete")
    func existingIdentity() {
        let g = Guest(.ios, .existingUDID)
        var run = CanaryRun()
        #expect(throws: DoctorFailure.self) { try g.canary.run(&run) }
        #expect(!run.mayBeRunning)
        #expect(g.history.commands.allSatisfy { $0.first == "list" || $0.first == "create" })
        #expect(g.history.frames.isEmpty)
    }

    @Test("A boot under another runtime fails before WDA and still cleans up")
    func wrongRuntime() {
        let g = Guest(.ios, .wrongRuntime)
        var run = CanaryRun()
        #expect(throws: DoctorFailure.self) { try g.canary.run(&run) }
        #expect(!run.mayBeRunning && g.history.frames.isEmpty)
        #expect(g.history.commands.contains(["delete", g.temporary]))
    }

    @Test("The admission remains at risk when simctl still lists a deleted guest")
    func lingeringSimulator() {
        let g = Guest(.ios, .lingeringUDID)
        var run = CanaryRun()
        #expect(throws: DoctorFailure.self) { try g.canary.run(&run) }
        #expect(run.mayBeRunning)
        #expect(g.history.closed == [run.instance])
    }

    @Test("DevEco requires positive CLI evidence before querying its emulator list")
    func unknownCLI() throws {
        let g = Guest(.harmony, .noCLI)
        let proof = try g.canary.discover()
        #expect(proof.passed.isEmpty && proof.failed == ["devEco61"])
        #expect(g.history.commands == [["-help"]])
    }

    @Test("Harmony binds the sampled frame and layout to the created HDC endpoint")
    func harmony() throws {
        let g = Guest(.harmony)
        var run = CanaryRun()
        #expect(try g.canary.discover().passed == CanaryRequirements(.harmony).discover)
        let proof = try g.canary.run(&run)
        #expect(proof.passed == CanaryRequirements(.harmony).canary && proof.failed.isEmpty)
        #expect(!run.mayBeRunning)
        let history = g.history
        let start = try #require(history.commands.first { $0.first == "-start" })
        let index = try #require(start.firstIndex(of: "-hdcPort"))
        #expect(!start.contains("-noWindow"))
        let live = try #require(history.frames.first)
        #expect(live.device == "127.0.0.1:" + start[index + 1])
        #expect(live.metadata["canary"] == "sampled" && live.metadata["emulatorName"] == start[1])
        #expect(![g.installed.phone, g.installed.foldable].contains(start[1]))
        #expect(history.commands.contains(["-stop", start[1]]))
        #expect(history.commands.last?.prefix(2) == ["-delete", start[1]])
        #expect(history.trees == [run.instance] && history.closed == [run.instance])
    }

    @Test("Invalid sampled frames, wrong capture labels and empty trees fail after verified cleanup")
    func failedCapture() {
        for fault in [Fault.invalidPNG, .wrongKind, .emptyTree] {
            let g = Guest(.harmony, fault)
            var run = CanaryRun()
            #expect(throws: DoctorFailure.self) { try g.canary.run(&run) }
            #expect(!run.mayBeRunning && g.history.stopped)
            #expect(g.history.closed == [run.instance])
            #expect(g.history.commands.last?.first == "-delete")
        }
    }

    @Test("Missing HDC inventory after stop cannot prove termination")
    func lostHDC() {
        let g = Guest(.harmony, .lostHDC)
        var run = CanaryRun()
        #expect(throws: DoctorFailure.self) { try g.canary.run(&run) }
        #expect(run.mayBeRunning && g.history.stopped)
        #expect(!g.history.commands.contains { $0.first == "-delete" })
    }

    @Test("Android discovery requires exact phone and foldable names without launching the emulator")
    func android() throws {
        let good = Guest(.android)
        let absent = Guest(.android, .noFold)
        #expect(try good.canary.discover().passed == ["avdMatch"])
        #expect(try absent.canary.discover().failed == ["avdMatch"])
        #expect(good.history.commands == [["-list-avds"]])
        #expect(absent.history.commands == [["-list-avds"]])
    }
}
#endif
