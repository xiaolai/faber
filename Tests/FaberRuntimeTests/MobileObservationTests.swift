import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberRuntime

@Suite("Qualified mobile observation")
struct MobileObservationTests {
    @Test("Opt-in read-only scrcpy, UiAutomation and log proof on an idle emulator",
          .enabled(if: ProcessInfo.processInfo.environment["FABER_AVD_SMOKE_SERIAL"] != nil))
    func liveAVDObservation() throws {
        let env = ProcessInfo.processInfo.environment
        let serial = try #require(env["FABER_AVD_SMOKE_SERIAL"])
        let name = try #require(env["FABER_AVD_SMOKE_NAME"])
        let session = LiveSession(sessionId: "avd-smoke", platform: .android, device: serial, posture: .phone,
            host: "local", status: "running", startedAt: "", metadata: [
                "serial": serial, "avdName": name, "bundleId": env["FABER_AVD_SMOKE_BUNDLE"] ?? "com.android.systemui"
            ])
        let driver = MobileObservationDriver()
        defer { driver.close(session) }
        let first = try driver.frame(session)
        #expect(first.captureKind == .continuousVideo)
        #expect(first.png.starts(with: [137,80,78,71,13,10,26,10]))
        #expect(first.scale > 0)
        let nodes = try driver.tree(session)
        #expect(!nodes.isEmpty)
        if env["FABER_AVD_SMOKE_IDLE"] == "1" { Thread.sleep(forTimeInterval: 11) }
        let second = try driver.frame(session)
        #expect(second.captureKind == .continuousVideo)
        #expect(second.scale == first.scale)
        let logs = try driver.logs(session)
        #expect(logs.count <= 2000)
        print("scrcpy PNG bytes \(first.png.count), \(second.png.count), scale \(first.scale), roots \(nodes.count), log lines \(logs.count)")
    }
}

extension MobileObservationTests {
    private func android(_ device: String = "emulator-5554", avd: String = "TestFold") -> LiveSession {
        .init(sessionId: "avd", platform: .android, device: device, posture: .folded, host: "local", status: "running",
              startedAt: "", metadata: ["serial": device, "avdName": avd, "bundleId": "org.example.app"])
    }

    private func harmony(_ device: String = "127.0.0.1:14800") -> LiveSession {
        .init(sessionId: "hvd", platform: .harmony, device: device, posture: .phone, host: "local", status: "running",
              startedAt: "", metadata: ["target": device, "emulatorName": "TestHVD", "canary": "sampled"])
    }

    @Test("Android inspection uses the bound guest's lossless PNG and preserves exact bytes")
    func androidInspectionFrame() throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let mock = MockCommandExecutor { spec in
            switch Array(spec.arguments.dropFirst(2)) {
            case ["emu", "avd", "name"]: return .init(exitCode: 0, stdoutString: "TestFold\nOK\n")
            case ["shell", "getprop", "sys.boot_completed"]: return .init(exitCode: 0, stdoutString: "1")
            case ["shell", "wm", "density"]: return .init(exitCode: 0, stdoutString: "Physical density: 320")
            case ["exec-out", "screencap", "-p"]: return .init(exitCode: 0, stdout: png)
            default: return .init(exitCode: 1)
            }
        }
        let driver = MobileObservationDriver(executor: mock)
        let frame = try driver.inspectionFrame(android())
        #expect(frame.png == png && frame.scale == 2 && frame.captureKind == .settledStill)
        #expect(throws: LiveRuntimeError.self) { try driver.inspectionFrame(android(avd: "Other")) }
        #expect(mock.executedSpecs.allSatisfy { $0.arguments.prefix(2) == ["-s", "emulator-5554"] })
        #expect(mock.executedSpecs.filter { $0.arguments.contains("screencap") }.count == 1)
    }

    @Test("Android launch requires the declared package on the same emulator")
    func androidLaunch() throws {
        let app = "org.example.app"
        let name = "avd:TestFold"
        let serial = "emulator-5554"
        let script = ["TestFold", "priority=0\norg.example.app/.Main", "TestFold", "Status: ok\nComplete"]
        func executor(_ lines: [String]) -> MockCommandExecutor {
            let index = Mutex(0)
            return MockCommandExecutor { _ in
                let i = index.withLock { n in n += 1; return n - 1 }
                guard i < lines.count else { return .init(exitCode: 1) }
                return .init(exitCode: 0, stdoutString: lines[i])
            }
        }
        let success = executor(script)
        try AndroidLiveAdapter(executor: success).launchInstalledApp(android(), selection: name, app: app)
        let intent = ["-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-p", app]
        let prefix = ["-s", serial]
        #expect(success.executedSpecs.map(\.arguments) == [
            prefix + ["emu", "avd", "name"],
            prefix + ["shell", "cmd", "package", "resolve-activity", "--brief"] + intent,
            prefix + ["emu", "avd", "name"],
            prefix + ["shell", "am", "start", "-W", "-a", "android.intent.action.MAIN",
                      "-c", "android.intent.category.LAUNCHER", "-n", "org.example.app/.Main"]
        ])
        let absent = executor(["TestFold", "No activity found", "TestFold"])
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter(executor: absent).launchInstalledApp(android(), selection: serial, app: app)
        }
        #expect(absent.executedSpecs.count == 3)
        for response in ["", "org.other.app/.Main", app + "/", app + "/.Main -d other", app + "/.A;B", app + "/.A/B"] {
            let mock = executor(["TestFold", response, "TestFold"])
            #expect(throws: LiveRuntimeError.self) {
                try AndroidLiveAdapter(executor: mock).launchInstalledApp(android(), selection: serial, app: app)
            }
            #expect(mock.executedSpecs.count == 3)
        }
        for response in [script[1], "No activity found"] {
            let changed = executor(["TestFold", response, "Other"])
            #expect(throws: LiveRuntimeError.self) {
                try AndroidLiveAdapter(executor: changed).launchInstalledApp(android(), selection: name, app: app)
            }
            #expect(changed.executedSpecs.count == 3)
        }
        let timedOut = executor(["TestFold", script[1], "TestFold", "Status: timeout"])
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter(executor: timedOut).launchInstalledApp(android(), selection: name, app: app)
        }
        #expect(timedOut.executedSpecs.count == 4)
        let denied = executor([])
        let adapter = AndroidLiveAdapter(executor: denied)
        #expect(throws: LiveRuntimeError.self) { try adapter.launchInstalledApp(android("physical"), selection: name, app: app) }
        #expect(throws: LiveRuntimeError.self) { try adapter.launchInstalledApp(android(), selection: name, app: "org.other") }
        #expect(throws: LiveRuntimeError.self) { try adapter.launchInstalledApp(android(), selection: "avd:Other", app: app) }
        #expect(denied.executedSpecs.isEmpty)
    }

    @Test("No physical or ambiguous device may receive daemon operations")
    func rejectsUnknownDevices() throws {
        let mock = MockCommandExecutor { _ in .init(exitCode: 0, stdoutString: "ok") }
        let driver = MobileObservationDriver(executor: mock)
        for invalid in ["emulator-", "emulator-0000", "emulator-65536", "emulator-5554:usb", "physical"] {
            #expect(!AndroidLiveAdapter.isEmulatorSerial(invalid))
            #expect(throws: LiveRuntimeError.self) { try driver.send(.key(name: "enter"), session: android(invalid)) }
        }
        #expect(throws: LiveRuntimeError.self) { try driver.tree(harmony("USB_device")) }
        #expect(mock.executedSpecs.isEmpty)
        #expect(throws: LiveRuntimeError.self) { try driver.send(.key(name: "enter"), session: android()) }
        #expect(!mock.executedSpecs.contains { $0.arguments.contains("input") })
        #expect(throws: LiveRuntimeError.self) { try AndroidLiveAdapter(executor: mock).start(options: .init()) }
        #expect(throws: LiveRuntimeError.self) { try AndroidLiveAdapter(executor: mock).capture(outputPath: "/dev/null", session: nil) }
        #expect(!mock.executedSpecs.contains { $0.arguments.contains("screencap") })
        #expect(MobileObservationDriver.scrcpyPin("scrcpy 5.1 <upstream>") == "5.1")
        #expect(MobileObservationDriver.scrcpyPin("scrcpy 5.1.99") == nil)
        #expect(MobileObservationDriver.scrcpyPin("scrcpy 5.1-preview") == nil)
        #expect(AndroidLiveAdapter.runningAVDName("OK") == nil)
        #expect(AndroidLiveAdapter.runningAVDName("Fold\nKO: failure") == nil)
        #expect(AndroidLiveAdapter.runningAVDName("Fold\nOK\n") == "Fold")
    }

    @Test("An existing emulator must be booted before a posture command")
    func attachBootGuard() {
        let mock = MockCommandExecutor { spec in
            if spec.arguments == ["devices"] { return .init(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554 device\n") }
            if spec.arguments.last == "name" { return .init(exitCode: 0, stdoutString: "Fold\nOK") }
            if spec.arguments.last == "sys.boot_completed" { return .init(exitCode: 0, stdoutString: "0") }
            return .init(exitCode: 1)
        }
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter(executor: mock).start(options: .init(device: "emulator-5554", posture: .folded))
        }
        #expect(!mock.executedSpecs.contains { $0.arguments.contains("device_state") })
    }

    @Test("Only a killed UiAutomator read retries, with a new identity check", arguments: [137, 1])
    func failedDump(_ status: Int32) throws {
        let mock = MockCommandExecutor { spec in
            switch spec.arguments.last {
            case "name": return .init(exitCode: 0, stdoutString: "TestFold\nOK\n")
            case "sys.boot_completed": return .init(exitCode: 0, stdoutString: "1")
            case "density": return .init(exitCode: 0, stdoutString: "Physical density: 320")
            default: return .init(exitCode: status)
            }
        }
        let driver = MobileObservationDriver(executor: mock)
        #expect(throws: LiveRuntimeError.self) { try driver.tree(android()) }
        let dumps = mock.executedSpecs.filter { $0.arguments.last?.contains("uiautomator dump") == true }
        #expect(dumps.count == (status == 137 ? 2 : 1))
        #expect(mock.executedSpecs.filter { $0.arguments.last == "name" }.count == dumps.count)
        #expect(!mock.executedSpecs.contains { $0.arguments.contains("input") })
    }

    @Test("ADB uses the selected AVD, scales pixels to dp and back, and scopes logs to the app PID")
    func androidObservation() throws {
        let mock = MockCommandExecutor { spec in
            let args = spec.arguments
            guard args.prefix(2) == ["-s", "emulator-5554"] else { return .init(exitCode: 8) }
            if args.last == "name" { return .init(exitCode: 0, stdoutString: "TestFold\nOK\n") }
            if args.last == "sys.boot_completed" { return .init(exitCode: 0, stdoutString: "1\n") }
            if args.last == "density" { return .init(exitCode: 0, stdoutString: "Physical density: 480\nOverride density: 320") }
            if args.last?.contains("uiautomator dump") == true {
                return .init(exitCode: 0, stdoutString: #"<hierarchy><node text="Save" resource-id="save" class="android.view.View" clickable="true" enabled="true" bounds="[24,48][88,144]"/></hierarchy>"#)
            }
            if args.contains("pidof") { return .init(exitCode: 0, stdoutString: "343\n") }
            if args.contains("--pid=343") {
                return .init(exitCode: 0, stdoutString: "--------- beginning of main\n12.1 Info Bearer example\n--------- switch to system\n")
            }
            if args.contains("input") { return .init(exitCode: 0) }
            return .init(exitCode: 4)
        }
        let driver = MobileObservationDriver(executor: mock)
        let session = android()
        let node = try #require(driver.tree(session).first)
        #expect(node.nativeId == "save" && node.interactive && node.enabled)
        #expect(node.x == 12 && node.y == 24 && node.width == 32 && node.height == 48)
        try driver.send(.tap(x: 28, y: 48, target: nil), session: session)
        #expect(mock.executedSpecs.last?.arguments.suffix(3) == ["tap", "56", "96"])
        try driver.send(.swipe(x1: 5, y1: 6, x2: 35, y2: 95, durationMs: 280), session: session)
        #expect(mock.executedSpecs.last?.arguments.suffix(6) == ["swipe", "10", "12", "70", "190", "280"])
        #expect(try driver.logs(session).map(\.message) == ["12.1 Info Bearer [REDACTED]"])
        #expect(throws: LiveRuntimeError.self) { try driver.tree(android(avd: "AnotherAVD")) }
    }

    @Test("Simulator logs exclude query headers and redact before the UTF-8 byte cap")
    func simulatorLogHeaders() throws {
        let id = UUID().uuidString
        let live = LiveSession(sessionId: "sim", platform: .ios, device: id, posture: .phone, host: "local",
            status: "running", startedAt: "", metadata: ["simulator": id, "bundleId": "org.example.demo"])
        let padding = String(repeating: "x", count: 4089) + " "
        let mock = MockCommandExecutor { spec in
            if spec.arguments == ["simctl", "spawn", id, "launchctl", "list"] {
                return .init(exitCode: 0, stdoutString: """
                322   0   UIKitApplication:org.example.demo.extension[abcd][rb-legacy]
                328   0   UIKitApplication:org.example.demo[abcd][rb-legacy]
                """)
            }
            guard spec.arguments.prefix(5) == ["simctl", "spawn", id, "log", "show"],
                  spec.arguments.last == "processIdentifier == 328" else { return .init(exitCode: 7) }
            return .init(exitCode: 0, stdoutString: """
            Filtering the log data using "subsystem BEGINSWITH..."
            Skipping info and debug messages, pass --info and/or --debug to include.
            Timestamp               Ty Process[PID:TID]
            \(padding)sk-\(String(repeating: "a", count: 18))
            2026-01-01 app changed
            """)
        }
        let lines = try MobileObservationDriver(executor: mock).logs(live)
        #expect(lines.map(\.message) == [padding + "[REDAC", "2026-01-01 app changed"])
    }

    @Test("Postures are applied once, and only an observed transition succeeds")
    func postures() throws {
        for (posture, state, mode, status) in [(DevicePosture.folded, "0", "-p", "FOLDED"),
            (.halfOpen, "1", "-z", "HALF_FOLD"), (.unfolded, "2", "-y", "EXPAND")] {
            let mock = MockCommandExecutor { spec in
                if spec.arguments.last == "name" { return .init(exitCode: 0, stdoutString: "TestFold\nOK") }
                if spec.arguments.last == "print-state" { return .init(exitCode: 0, stdoutString: state) }
                if spec.arguments.last == "DisplayManagerService" { return .init(exitCode: 0, stdoutString: " -p |switch to fold status\n -z |switch to fold half status\n -y |switch to expand status") }
                if spec.arguments.contains(where: { $0.contains(HarmonyOSLiveAdapter.postureExitStatusMarker) }) {
                    return .init(exitCode: 0, stdoutString: "PhysicalFoldStatus: EXPAND\nDisplayFoldStatus: \(status)\n__FABER_RC__=0\n")
                }
                if spec.arguments.contains("hidumper") { return .init(exitCode: 0, stdoutString: "PhysicalFoldStatus: EXPAND\nDisplayFoldStatus: \(status)") }
                return .init(exitCode: 0)
            }
            let avd = AndroidLiveAdapter(executor: mock)
            _ = try avd.input(action: .posture(posture), session: android())
            #expect(mock.executedSpecs[1].arguments.suffix(2) == ["device_state", "print-states"])
            #expect(mock.executedSpecs[2].arguments.suffix(3) == ["device_state", "state", state])
            let h = HarmonyOSLiveAdapter(executor: mock)
            _ = try h.input(action: .posture(posture), session: harmony())
            #expect(mock.executedSpecs[5].arguments == [
                "-t", "127.0.0.1:14800", "shell",
                "hidumper -s DisplayManagerService -a \(mode); printf '\\n__FABER_RC__=%s\\n' $?",
            ])
            #expect(mock.executedSpecs[6].arguments.suffix(2) == ["-a", "-a"])
            #expect(mock.executedSpecs.count == 7)
        }
        let wrong = MockCommandExecutor { spec in
            .init(exitCode: 0, stdoutString: spec.arguments.last == "name" ? "TestFold\nOK" : "Base state: 2")
        }
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter(executor: wrong).input(action: .posture(.unfolded), session: android())
        }
        #expect(wrong.executedSpecs.filter { $0.arguments.contains("state") }.count == 1)
    }

    @Test("Android foldable device_state resolves dynamically for both 0/1/2 and API 36 1/2/3 tables")
    func androidDynamicDeviceStateTables() throws {
        let legacyTable = """
        Supported states: [
          DeviceState{identifier=0, name='CLOSED', app_accessible=true},
          DeviceState{identifier=1, name='HALF_OPENED', app_accessible=true},
          DeviceState{identifier=2, name='OPENED', app_accessible=true},
        ]
        """
        let api36Table = """
        Supported states: [
          DeviceState{identifier=1, name='CLOSED', properties=[PROPERTY_FOLDABLE_DISPLAY_CONFIGURATION_OUTER_PRIMARY]},
          DeviceState{identifier=2, name='HALF_OPENED', properties=[PROPERTY_FOLDABLE_DISPLAY_CONFIGURATION_INNER_PRIMARY]},
          DeviceState{identifier=3, name='FLAT', properties=[PROPERTY_FOLDABLE_DISPLAY_CONFIGURATION_INNER_PRIMARY]},
        ]
        """

        #expect(DevicePosture.folded.androidDeviceStateID(fromPrintStates: legacyTable) == 0)
        #expect(DevicePosture.halfOpen.androidDeviceStateID(fromPrintStates: legacyTable) == 1)
        #expect(DevicePosture.unfolded.androidDeviceStateID(fromPrintStates: legacyTable) == 2)

        #expect(DevicePosture.folded.androidDeviceStateID(fromPrintStates: api36Table) == 1)
        #expect(DevicePosture.halfOpen.androidDeviceStateID(fromPrintStates: api36Table) == 2)
        #expect(DevicePosture.unfolded.androidDeviceStateID(fromPrintStates: api36Table) == 3)

        // Fallback to legacy 0/1/2 when print-states is empty or unavailable.
        #expect(DevicePosture.folded.androidDeviceStateID(fromPrintStates: nil) == 0)
        #expect(DevicePosture.halfOpen.androidDeviceStateID(fromPrintStates: "") == 1)
        #expect(DevicePosture.unfolded.androidDeviceStateID(fromPrintStates: "unknown") == 2)

        for (table, expected) in [
            (legacyTable, [(DevicePosture.folded, "0"), (.halfOpen, "1"), (.unfolded, "2")]),
            (api36Table, [(DevicePosture.folded, "1"), (.halfOpen, "2"), (.unfolded, "3")]),
        ] {
            for (posture, stateID) in expected {
                let mock = MockCommandExecutor { spec in
                    if spec.arguments.last == "name" { return .init(exitCode: 0, stdoutString: "TestFold\nOK") }
                    if spec.arguments.last == "print-states" { return .init(exitCode: 0, stdoutString: table) }
                    if spec.arguments.last == "print-state" {
                        return .init(exitCode: 0, stdoutString: "Current state: DeviceState{identifier=\(stateID), name='OPENED'}")
                    }
                    return .init(exitCode: 0)
                }
                let avd = AndroidLiveAdapter(executor: mock)
                _ = try avd.input(action: .posture(posture), session: android())
                #expect(mock.executedSpecs.contains { $0.arguments.suffix(3) == ["device_state", "state", stateID] })
            }
        }
    }

    @Test("Unadvertised and ambiguous fold controls never pass as a confirmed transition")
    func harmonyPostureProof() throws {
        let mock = MockCommandExecutor { _ in .init(exitCode: 0, stdoutString: " -yy |expand both axes") }
        #expect(throws: LiveRuntimeError.self) {
            try HarmonyOSLiveAdapter(executor: mock).input(action: .posture(.unfolded), session: harmony())
        }
        #expect(mock.executedSpecs.count == 1)
        for invalid in ["PhysicalFoldStatus: FOLDED", "FoldStatus: UNKNOWN", "FoldStatus: 1\nFoldStatus: 2",
                        "DisplayFoldStatus: 2abc", "FoldStatus: 11", "FoldStatus: FOLD_STATE_EXPAND_WITH_SECOND_EXPAND"] {
            #expect(HarmonyOSLiveAdapter.observedPosture(invalid) == nil)
        }
        #expect(HarmonyOSLiveAdapter.observedPosture("FoldStatus: 3") == .halfOpen)
        let spec = try HarmonyOSLiveAdapter(executor: mock).buildStartEmulatorCommand(
            emulatorName: "Fold", host: nil, hdcPort: 14561, noWindow: true)
        #expect(spec.arguments.last?.contains("-noWindow -hdcPort 14561") == true)
    }

    @Test("The DevEco CLI needs positive evidence and rejects conflicting versions")
    func headlessGuard() {
        for bad in [nil, "", "ok", "DevEco Emulator 5.0", "6.x.1", "6.1-preview", "-list", "-start",
                    "Android emulator version 36", "Unknown option -list -start"] as [String?] {
            #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: bad, sdkPackageVersion: nil))
        }
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "6.1", sdkPackageVersion: "6.a.1"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "6.0", sdkPackageVersion: "6.2"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "6.x.0", sdkPackageVersion: "6.2"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "-list -start", sdkPackageVersion: "5.0"))
        #expect(HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "HarmonyOS Emulator :6.1.1.200", sdkPackageVersion: nil))
        #expect(HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: nil, sdkPackageVersion: "6.1"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "Emulator 5.0 -list -start", sdkPackageVersion: "6.2"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "HarmonyOS Emulator :5.0.1\n-list -start", sdkPackageVersion: "6.2"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "5.0.1\n-list -start", sdkPackageVersion: "6.2"))
        #expect(HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "Emulator 6.1 -list -start", sdkPackageVersion: nil))
        #expect(HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "HarmonyOS Emulator :6.1.1.200\n-list -start", sdkPackageVersion: nil))
        #expect(HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "Emulator [-start <name>]\n-list: available HVDs", sdkPackageVersion: "6.1.1.200"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "Emulator [-startup <name>]\n-list: available HVDs", sdkPackageVersion: "6.1.1.200"))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "Usage:\n -list\n -start <name>", sdkPackageVersion: nil))
    }

    @Test("A failed or contradicted DevEco probe cannot enumerate or launch a guest", arguments: [true, false])
    func failedProbe(nonzero: Bool) {
        let mock = MockCommandExecutor { spec in
            if spec.executable == "which" { return .init(exitCode: 0, stdoutString: "/opt/sdk/\(spec.arguments[0])") }
            if spec.arguments == ["-version"] {
                return .init(exitCode: nonzero ? 1 : 0, stdoutString: "HarmonyOS Emulator 6.1.1",
                             stderrString: nonzero ? "" : "Unknown option -version")
            }
            if spec.arguments == ["list", "targets"] { return .init(exitCode: 0, stdoutString: "[Empty]") }
            return .init(exitCode: 0, stdoutString: "TestHVD")
        }
        let adapter = HarmonyOSLiveAdapter(executor: mock, emulatorBootWaitMilliseconds: 0)
        #expect(throws: LiveRuntimeError.self) { try adapter.start(options: .init(device: "emulator:TestHVD")) }
        #expect(!mock.executedSpecs.contains { $0.arguments == ["-list"] || $0.executable == "/bin/sh" })
    }

    @Test("Harmony canary takes a real sampled route and does not request recording")
    func harmonyObservation() throws {
        let mock = MockCommandExecutor { spec in
            let args = spec.arguments
            guard args.prefix(2) == ["-t", "127.0.0.1:14800"] else { return .init(exitCode: 7) }
            if args.last == "const.display.density" { return .init(exitCode: 0, stdoutString: "320") }
            if args.contains("recv"), let path = args.last {
                let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
                try? png?.write(to: URL(fileURLWithPath: path))
            }
            if args.last?.contains("dumpLayout") == true {
                return .init(exitCode: 0, stdoutString: #"{"attributes":{"id":"field","type":"TextInput","clickable":"true","focused":"true","bounds":"[20,40][100,120]"}}"#)
            }
            return .init(exitCode: 0)
        }
        let driver = MobileObservationDriver(executor: mock)
        let frame = try driver.frame(harmony())
        #expect(frame.captureKind == .sampledPreview && frame.scale == 2)
        #expect(mock.executedSpecs.contains { $0.arguments.contains("screenCap") })
        #expect(!mock.executedSpecs.contains { $0.arguments.contains("send") })
        let root = try #require(driver.tree(harmony()).first)
        #expect(root.x == 10 && root.y == 20 && root.nativeId == "field")
        try driver.send(.type(text: "two words", target: nil), session: harmony())
        #expect(mock.executedSpecs.last?.arguments.suffix(4) == ["inputText", "60", "80", "'two words'"])
    }

    @Test("MJPEG and PNG framing handle chunk boundaries and multiple frames")
    func framing() throws {
        let jpeg = Data([255,216,7,8,255,217])
        let png = Data([137,80,78,71,13,10,26,10,0,73,69,78,68,174,66,96,130])
        #expect(throws: LiveRuntimeError.self) { try MobileImageStream.decoded(png) }
        for (format, image) in [(MobileImageStream.Format.jpeg, jpeg), (.png, png)] {
            var parser = MobileImageStream(format)
            var decoded: [Data] = []
            let header = format == .jpeg ? Data("--Boundary\r\nContent-Type: image/jpeg\r\n\r\n".utf8) : Data()
            for byte in header + image + header + image {
                try parser.append(Data([byte])) { decoded.append($0) }
            }
            #expect(decoded == [image, image])
        }
    }

    @Test("Only sequenced, consented raw RGBA screen packets become PNGs")
    func permission() throws {
        var parser = MobileImageStream(.consentedRGBA)
        var output = Data()
        let payload = Data("FSC1".utf8) + Data([0,0,0,1, 0,0,0,1, 0,0,0,1, 45,0,12,255])
        try parser.append(payload.prefix(17)) { _ in Issue.record("An incomplete frame was emitted") }
        try parser.append(payload.suffix(3)) { output = $0 }
        #expect(output.starts(with: [137,80,78,71,13,10,26,10]))
        #expect(throws: LiveRuntimeError.self) { try parser.append(payload) { _ in } }
        var denied = MobileImageStream(.consentedRGBA)
        #expect(throws: LiveRuntimeError.self) { try denied.append(Data("permission denied".utf8)) { _ in } }
    }

    @Test("iOS semantic fallback and input are bound to idb's specific simulator")
    func simulator() throws {
        let id = UUID().uuidString
        let mock = MockCommandExecutor { spec in
            guard spec.executable == "idb", spec.arguments.suffix(2) == ["--udid", id] else { return .init(exitCode: 7) }
            return .init(exitCode: 0, stdoutString: #"[{"AXLabel":"Go","type":"Button","frame":{"x":10,"y":12,"width":40,"height":44}}]"#)
        }
        let driver = MobileObservationDriver(executor: mock)
        let live = LiveSession(sessionId: "sim", platform: .ios, device: id, posture: .phone, host: "local",
            status: "running", startedAt: "", metadata: ["simulator": id])
        let item = try #require(driver.tree(live).first)
        #expect(item.name == "Go" && item.x == 10 && item.interactive)
        try driver.send(.tap(x: 30, y: 34, target: nil), session: live)
        #expect(mock.executedSpecs.last?.arguments == ["ui", "tap", "30", "34", "--udid", id])
        let source = Data(#"{"value":{"rawIdentifier":"go","name":"Go","type":"Button","isVisible":"0","rect":{"x":1,"y":2,"width":24,"height":44}}}"#.utf8)
        let node = try IOSLiveAdapter.parseWDASourceJSON(source)
        #expect(node.automationId == "go" && node.isOffscreen == true)
    }

    @Test("Only stale WDA viewport reads retry, exactly once")
    func staleViewport() throws {
        let base = try #require(URL(string: "http://127.0.0.1:8100/session/sim"))
        let stale = Data(#"{"value":{"error":"stale element reference"}}"#.utf8)
        let calls = Mutex(0)
        let adapter = IOSLiveAdapter { method, url, _ in
            #expect(method == "GET" && url.path == "/session/sim/window/size")
            let n = calls.withLock { $0 += 1; return $0 }
            if n == 2 { return (200, Data(#"{"value":{"width":400,"height":820}}"#.utf8)) }
            if n == 5 { return (404, Data(#"{"value":{"error":"invalid session id"}}"#.utf8)) }
            return (404, stale)
        }
        #expect(try adapter.wdaViewport(base).width == 400)
        #expect(throws: LiveRuntimeError.self) { try adapter.wdaViewport(base) }
        #expect(throws: LiveRuntimeError.self) { try adapter.wdaViewport(base) }
        #expect(calls.withLock { $0 } == 5)
        let attempts = Mutex(0)
        let failing = IOSLiveAdapter { _, _, _ in
            attempts.withLock { $0 += 1 }
            return (404, stale)
        }
        #expect(throws: LiveRuntimeError.self) { try failing.startWDASession(base) }
        #expect(attempts.withLock { $0 } == 1)
    }

    @Test("WDA navigates back using the active viewport and uses text keys for return")
    func simulatorBack() throws {
        let base = try #require(URL(string: "http://127.0.0.1:8100/session/sim"))
        let adapter = IOSLiveAdapter { method, url, body in
            switch (method, url.path) {
            case ("GET", "/session/sim/window/size"):
                return (200, Data(#"{"value":{"width":400,"height":820}}"#.utf8))
            case ("POST", "/session/sim/wda/dragfromtoforduration"):
                let values = try JSONDecoder().decode([String: Double].self, from: body ?? Data())
                #expect(values["fromX"] == 0 && values["toX"] == 340)
                #expect(values["fromY"] == 410 && values["toY"] == 410)
            case ("POST", "/session/sim/wda/keys"):
                let values = try JSONDecoder().decode([String: [String]].self, from: body ?? Data())
                #expect(values["value"] == ["\n"])
            default: Issue.record("Unexpected WDA input route")
            }
            return (200, Data())
        }
        _ = try adapter.executeWDAInput(action: .key(name: "back"), baseURL: base, sessionBase: base)
        _ = try adapter.executeWDAInput(action: .key(name: "enter"), baseURL: base, sessionBase: base)
    }

    @Test("WDA uses dedicated ports and accepts standard physical status responses")
    func wdaRunner() throws {
        #expect(MobileVideo.isReadySimulator(Data(#"{"value":{"ready":true,"ios":{"simulatorVersion":"26.1"}}}"#.utf8)))
        for other in [#"{"value":{"ready":true,"ios":{}}}"#, #"{"value":{"ready":false,"ios":{"simulatorVersion":"26.1"}}}"#,
                      #"{"value":{"ready":true,"ios":{"simulatorVersion":"unknown"}}}"#, "ok"] {
            #expect(!MobileVideo.isReadySimulator(Data(other.utf8)))
        }
        // Standard WebDriverAgent /status returns value.device as a string (e.g. "iphone"), never an object.
        #expect(MobileVideo.isReady(Data(#"{"value":{"ready":true,"device":"iphone","os":{"name":"iOS","version":"26.1"}}}"#.utf8), isPhysicalDevice: true))
        #expect(MobileVideo.isReady(Data(#"{"value":{"ready":true}}"#.utf8), isPhysicalDevice: true))
        #expect(!MobileVideo.isReady(Data(#"{"value":{"ready":true,"ios":{"simulatorVersion":"26.1"}}}"#.utf8), isPhysicalDevice: true))
        #expect(!MobileVideo.isReady(Data(#"{"value":{"ready":false,"device":"iphone"}}"#.utf8), isPhysicalDevice: true))
        #expect(!MobileVideo.isReady(Data("ok".utf8), isPhysicalDevice: true))
        #expect(MobileVideo.isReady(Data(#"{"value":{"ready":true,"ios":{"simulatorVersion":"26.1"}}}"#.utf8), isPhysicalDevice: false))
        #expect(!MobileVideo.isReady(Data(#"{"value":{"ready":true,"device":"iphone"}}"#.utf8), isPhysicalDevice: false))
        #expect(throws: LiveRuntimeError.self) { try MobileVideo.loopback("https://example.org:8100") }
        #expect(throws: LiveRuntimeError.self) { try MobileVideo.loopback("http://localhost:8100/?device=x") }
        let input = ["WebDriverAgentRunner": ["TestBundlePath": "__TESTROOT__/WebDriverAgentRunner.xctest"]]
        let data = try PropertyListSerialization.data(fromPropertyList: input, format: .binary, options: 0)
        let vars = ["USE_PORT": "12345", "MJPEG_SERVER_PORT": "12346"]
        let configured = try MobileVideo.configuredTests(data, variables: vars)
        let decoded = try #require(PropertyListSerialization.propertyList(from: configured, format: nil) as? [String: [String: Any]])
        #expect(decoded["WebDriverAgentRunner"]?["EnvironmentVariables"] as? [String: String] == vars)
    }

    @Test("Physical iOS logs reports unavailable capability without invoking simctl")
    func physicalIOSLogsUnavailable() throws {
        let executor = MockCommandExecutor { _ in
            Issue.record("Physical iOS logs must not execute simctl or shell commands")
            return RuntimeCommandOutput(exitCode: 1)
        }
        let driver = MobileObservationDriver(executor: executor)
        let session = LiveSession(
            sessionId: "ios-phys-1",
            platform: .ios,
            device: "00008130-001234567890001e",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: [
                "connectionMode": MachineConnectionMode.physicalDevice.rawValue,
                "deviceUDID": "00008130-001234567890001e",
                "bundleId": "com.example.app",
            ]
        )
        do {
            _ = try driver.logs(session)
            Issue.record("Expected LiveRuntimeError.unavailable for physical iOS logs")
        } catch let error as LiveRuntimeError {
            guard case .unavailable = error else {
                Issue.record("Expected LiveRuntimeError.unavailable, got \(error)")
                return
            }
        }
        #expect(executor.executedSpecs.isEmpty)
    }
}

extension MobileObservationTests {
    @Test("AVD hinge geometry follows actual display rotation and is never actionable")
    func rotatedHinge() throws {
        let size = "Physical size: 1800x2400"
        let feature = try #require(MobileObservationDriver.foldingFeature("hinge-[890,0,910,2400]",
                                                                         size: size, rotation: 1, scale: 2))
        #expect(feature.role == "FoldingFeature" && !feature.interactive && !feature.enabled)
        #expect(feature.x == 0 && feature.y == 445 && feature.width == 1200 && feature.height == 10)
        #expect(MobileObservationDriver.foldingFeature("null", size: size, rotation: 0, scale: 2) == nil)
        #expect(MobileObservationDriver.foldingFeature("fold-[2000,0,2000,2400]", size: size, rotation: 0, scale: 2) == nil)
    }
}

extension MobileObservationTests {
    /// A pre-existing device and an unrelated handset may be present throughout.
    /// Only a successful spawn returns a scoped cancellation operation.
    private final class StartupProbe: MobileGuestLaunching, @unchecked Sendable {
        let existing: Bool
        let timesOut: Bool
        var spawned: RuntimeCommandSpec?
        var stopped = 0
        var unsafeStop = false
        var poisonRegistry: URL?
        init(existing: Bool = false, timesOut: Bool = false) {
            self.existing = existing
            self.timesOut = timesOut
        }

        func launchMobileGuest(_ command: RuntimeCommandSpec) throws -> () -> Bool {
            spawned = command
            if let poisonRegistry {
                try FileManager.default.createDirectory(at: poisonRegistry.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("unreadable".utf8).write(to: poisonRegistry)
            }
            return { self.stopped += 1; return true }
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            let args = spec.arguments
            if args.contains("-stop") || args.contains("kill") { unsafeStop = true }
            if spec.executable == "which" { return .init(exitCode: 0, stdoutString: "/opt/sdk/bin/\(args[0])") }
            if args == ["-version"] { return .init(exitCode: 0, stdoutString: "HarmonyOS Emulator 6.1.1") }
            if args == ["-list"] { return .init(exitCode: 0, stdoutString: "Fold") }
            if args == ["list", "targets"] {
                var list = "USB_phone\n127.0.0.1:9000"
                if !timesOut, let spawn = spawned, let port = spawn.arguments.last { list += "\n127.0.0.1:\(port)" }
                return .init(exitCode: 0, stdoutString: list)
            }
            if args == ["devices"] {
                var list = "List of devices attached\nemulator-5554 device\n"
                if !timesOut && spawned != nil { list += "emulator-5556 device\n" }
                return .init(exitCode: 0, stdoutString: list)
            }
            if args.last == "name" {
                let name = existing || args.contains("emulator-5556") ? "Fold" : "Other"
                return .init(exitCode: 0, stdoutString: name + "\nOK")
            }
            if args.last == "sys.boot_completed" { return .init(exitCode: 0, stdoutString: "1") }
            return .init(exitCode: 0, stdoutString: "unconfirmed")
        }
    }

    @Test("Failed boot or posture confirmation stops only the launched process", arguments: [false, true])
    func rollbackFailedStart(timesOut: Bool) {
        let android = StartupProbe(timesOut: timesOut)
        let avd = AndroidLiveAdapter(executor: android, bootTimeoutSeconds: 0.05, bootPollIntervalMilliseconds: 5)
        #expect(throws: LiveRuntimeError.self) { try avd.start(options: .init(device: "avd:Fold", posture: .halfOpen)) }
        #expect(android.spawned?.arguments.prefix(2) == ["-avd", "Fold"])
        #expect(android.stopped == 1 && !android.unsafeStop)
        let harmony = StartupProbe(timesOut: timesOut)
        let hvd = HarmonyOSLiveAdapter(executor: harmony, emulatorBootWaitMilliseconds: 0)
        #expect(throws: LiveRuntimeError.self) { try hvd.start(options: .init(device: "emulator:Fold", posture: .halfOpen)) }
        #expect(harmony.spawned?.arguments.prefix(2) == ["-start", "Fold"])
        #expect(harmony.spawned?.arguments.contains("-hdcPort") == true)
        #expect(harmony.spawned?.arguments.contains("-noWindow") == false)
        #expect(harmony.stopped == 1 && !harmony.unsafeStop)
    }

    @Test("Failed session registration preserves the registry and public error", arguments: [true, false])
    func failedRegistration(reserved: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "sessions.json")
        let probe = StartupProbe()
        probe.poisonRegistry = file
        let manager = LiveSessionManager(executor: probe, sessionsFileURL: file)
        if reserved {
            #expect(throws: VerifiedGuestRollback.self) {
                try manager.startReserved(platform: .android, options: .init(device: "avd:Fold"), source: "studio")
            }
        } else {
            #expect(throws: LiveRuntimeError.self) {
                try manager.start(platform: .android, options: .init(device: "avd:Fold"), source: "studio")
            }
        }
        #expect(probe.stopped == 1 && !probe.unsafeStop)
        #expect(try Data(contentsOf: file) == Data("unreadable".utf8))
    }

    @Test("Only a verified owned shutdown produces a one-use rollback receipt")
    func rollbackReceipt() {
        let failure = LiveRuntimeError.ioFailed("boot interrupted")
        for verified in [true, false] {
            let attempt = MobileGuestStartup()
            attempt.simulatorBooted { verified }
            let result = attempt.rollback(failure, reportStop: true)
            #expect((result is VerifiedGuestRollback) == verified)
            #expect(!(attempt.rollback(failure, reportStop: true) is VerifiedGuestRollback))
        }
    }

    @Test("A failed attach never acquires permission to stop an existing guest")
    func existingGuestSurvives() {
        let probe = StartupProbe(existing: true)
        #expect(throws: LiveRuntimeError.self) {
            try AndroidLiveAdapter(executor: probe).start(options: .init(device: "avd:Fold", posture: .folded))
        }
        #expect(throws: LiveRuntimeError.self) {
            try HarmonyOSLiveAdapter(executor: probe).start(options: .init(device: "127.0.0.1:9000", posture: .folded))
        }
        #expect(probe.spawned == nil && probe.stopped == 0 && !probe.unsafeStop)
    }

    @Test("A Simulator startup failure rolls back only our own successful UDID boot", arguments: [false, true])
    func simulatorRollback(raced: Bool) {
        let udid = UUID().uuidString
        let mock = MockCommandExecutor { spec in
            switch spec.arguments {
            case ["simctl", "list", "devices", "booted", "-j"]: return .init(exitCode: 0, stdoutString: #"{"devices":{}}"#)
            case ["simctl", "boot", udid]:
                return raced ? .init(exitCode: 149, stdoutString: "", stderrString: "Already Booted") : .init(exitCode: 0)
            case ["simctl", "bootstatus", udid, "-b"]: return .init(exitCode: 1, stdoutString: "", stderrString: "Failed to start")
            case ["simctl", "shutdown", udid]: return .init(exitCode: 0)
            case ["simctl", "list", "devices", "-j"]:
                return .init(exitCode: 0, stdoutString: #"{"devices":{"iOS":[{"udid":"\#(udid)","state":"Shutdown"}]}}"#)
            default: Issue.record("Unexpected Simulator command"); return .init(exitCode: 1)
            }
        }
        let adapter = IOSLiveAdapter(executor: mock)
        #expect(throws: LiveRuntimeError.self) { try adapter.start(options: .init(device: udid)) }
        #expect(mock.executedSpecs.filter { $0.arguments.contains("shutdown") }.count == (raced ? 0 : 1))
        #expect(mock.executedSpecs.filter { $0.arguments == ["simctl", "list", "devices", "-j"] }.count == (raced ? 0 : 1))
    }

    @Test("HarmonyOS density falls back to emulator config.ini hw.lcd.density when const.display.density fails (#2290)")
    func harmonyDensityFallback() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "faber-harmony-density-\(UUID().uuidString)")
        let hvdDir = tempRoot.appending(path: "faber_harmony")
        try FileManager.default.createDirectory(at: hvdDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try """
        name=faber_harmony
        os.apiVersion=17
        hw.lcd.density=560
        hw.lcd.single.width=1320
        """.write(to: hvdDir.appending(path: "config.ini"), atomically: true, encoding: .utf8)

        let png = Data([
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
            0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
            0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
            0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
            0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
            0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ])
        let mock = MockCommandExecutor { spec in
            if spec.arguments.contains("const.display.density") {
                return .init(exitCode: 0, stdoutString: #"Get parameter "const.display.density" fail! errNum is:1002!"#)
            }
            if spec.arguments.contains("recv"), let localPath = spec.arguments.last {
                try? png.write(to: URL(fileURLWithPath: localPath))
                return .init(exitCode: 0)
            }
            return .init(exitCode: 0)
        }
        let session = LiveSession(
            sessionId: "harmony-density-test",
            platform: .harmony,
            device: "127.0.0.1:14899",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: ["target": "127.0.0.1:14899", "emulatorName": "faber_harmony", "canary": "sampled"]
        )
        let driver = MobileObservationDriver(executor: mock, harmonyDeployedDirectory: tempRoot)
        let frame = try driver.frame(session)
        #expect(frame.scale == 3.5)

        // Missing config.ini + failing const.display.density + empty hidumper must still fail strictly.
        let missingSession = LiveSession(
            sessionId: "harmony-density-missing",
            platform: .harmony,
            device: "127.0.0.1:14899",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: ["target": "127.0.0.1:14899", "emulatorName": "nonexistent_hvd", "canary": "sampled"]
        )
        #expect(throws: LiveRuntimeError.self) {
            _ = try driver.frame(missingSession)
        }
    }

    @Test("HarmonyOS Emulator launch sets QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM=1 locally and via SSH (#3179)")
    func harmonyHeadlessLaunchEnvironment() throws {
        let probe = StartupProbe()
        let adapter = HarmonyOSLiveAdapter(executor: probe)

        let localBuild = try adapter.buildStartEmulatorCommand(emulatorName: "faber_harmony", host: nil, hdcPort: 15235)
        #expect(localBuild.environment["QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM"] == "1")

        let remoteBuild = try adapter.buildStartEmulatorCommand(emulatorName: "faber_harmony", host: "macmini-000", hdcPort: 15235)
        #expect(remoteBuild.executable == "/usr/bin/ssh")
        #expect(remoteBuild.arguments.last?.contains("QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM='1'") == true)

        let session = try adapter.start(options: .init(device: "emulator:Fold"))
        #expect(session.platform == .harmony)
        #expect(probe.spawned?.environment["QT_MAC_DISABLE_FOREGROUND_APPLICATION_TRANSFORM"] == "1")
    }

    @Test("HarmonyOSWindowHider is strictly PID-scoped and degrades cleanly without Accessibility trust (#3179)")
    func harmonyWindowHiderSafety() {
        let hiddenPIDs = Mutex<[pid_t]>([])
        func bridge(
            selfPID: pid_t = 9001,
            alive: @escaping @Sendable (pid_t) -> Bool = { _ in true },
            identity: (@Sendable (pid_t) -> HarmonyOSWindowHider.ProcessIdentity?)? = nil,
            trusted: Bool = true,
            windowCounts: @escaping @Sendable (pid_t) -> Int? = { _ in 0 }
        ) -> HarmonyOSWindowHider.SystemBridge {
            HarmonyOSWindowHider.SystemBridge(
                currentProcessIdentifier: { selfPID },
                isProcessAlive: alive,
                processIdentity: identity,
                isAccessibilityTrusted: { trusted },
                onscreenWindowCount: windowCounts,
                setApplicationHidden: { pid in
                    hiddenPIDs.withLock { $0.append(pid) }
                    return true
                },
                sleep: { _ in }
            )
        }

        // Invalid PIDs (<= 1 or own PID) must never call Accessibility APIs.
        #expect(HarmonyOSWindowHider.hideOnce(pid: 0, bridge: bridge()) == .invalidPID)
        #expect(HarmonyOSWindowHider.hideOnce(pid: 1, bridge: bridge()) == .invalidPID)
        #expect(HarmonyOSWindowHider.hideOnce(pid: 9001, bridge: bridge(selfPID: 9001)) == .invalidPID)
        #expect(HarmonyOSWindowHider.watchAndHide(pid: 9001, timeout: 0.1, bridge: bridge(selfPID: 9001)) == .invalidPID)

        // Missing Accessibility permission must degrade gracefully without throwing or hiding anything.
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: bridge(trusted: false, windowCounts: { _ in 1 })) == .accessibilityNotTrusted)
        #expect(HarmonyOSWindowHider.watchAndHide(pid: 4242, timeout: 0.1, bridge: bridge(trusted: false, windowCounts: { _ in 1 })) == .accessibilityNotTrusted)

        // Already hidden window (0 onscreen windows) is a safe no-op.
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: bridge(windowCounts: { _ in 0 })) == .alreadyHidden)

        // Window enumeration failure (nil) must NEVER masquerade as alreadyHidden.
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: bridge(windowCounts: { _ in nil })) == .windowEnumerationFailed)
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: bridge(windowCounts: { _ in nil })).isFailure)

        // PID reuse (different kernel start identity) aborts hiding with .processExited.
        let originalIdentity = HarmonyOSWindowHider.ProcessIdentity(pid: 4242, startSeconds: 100, startMicroseconds: 1)
        let reusedIdentity = HarmonyOSWindowHider.ProcessIdentity(pid: 4242, startSeconds: 200, startMicroseconds: 2)
        #expect(HarmonyOSWindowHider.hideOnce(
            pid: 4242,
            expectedIdentity: originalIdentity,
            bridge: bridge(identity: { _ in reusedIdentity }, windowCounts: { _ in 1 })
        ) == .processExited)
        #expect(hiddenPIDs.withLock { $0 }.isEmpty)

        // Dead process exits immediately without hiding.
        #expect(HarmonyOSWindowHider.watchAndHide(pid: 4242, timeout: 0.1, bridge: bridge(alive: { _ in false })) == .processExited)
        #expect(hiddenPIDs.withLock { $0 }.isEmpty)

        // Polls until the target PID opens an onscreen window, then verifies it cleared to 0.
        let polls = Mutex(0)
        let outcome = HarmonyOSWindowHider.watchAndHide(
            pid: 4242,
            timeout: 1.0,
            pollInterval: 0.01,
            bridge: bridge(windowCounts: { pid in
                #expect(pid == 4242)
                return polls.withLock { n in
                    n += 1
                    // Return 1 on poll 3 (triggers hide), then 0 on poll 4 (post-hide confirmation).
                    return n == 3 ? 1 : 0
                }
            })
        )
        #expect(outcome == .hidden)
        #expect(hiddenPIDs.withLock { $0 } == [4242])

        // AX setter returning true while window remains onscreen (count stays 1) must report .axHideFailed.
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: bridge(windowCounts: { _ in 1 })) == .axHideFailed)

        // AX rejection surfaces distinctly as .axHideFailed (never silently treated as .timedOut).
        let failingBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in 1 },
            setApplicationHidden: { _ in false },
            sleep: { _ in }
        )
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: failingBridge) == .axHideFailed)
        let failCallbacks = Mutex<[HarmonyOSWindowHider.HideOutcome]>([])
        let failOutcome = HarmonyOSWindowHider.watchAndHide(
            pid: 4242,
            timeout: 0.03,
            pollInterval: 0.01,
            onOutcome: { o in failCallbacks.withLock { $0.append(o) } },
            bridge: failingBridge
        )
        #expect(failOutcome == .axHideFailed)
        #expect(failCallbacks.withLock { $0 }.contains(.axHideFailed))

        // Intentional cancellation before any hide returns .cancelled (not a failure/.timedOut).
        let cancelOutcome = HarmonyOSWindowHider.watchAndHide(
            pid: 4242,
            timeout: 5.0,
            pollInterval: 0.01,
            keepWatching: true,
            shouldStop: { true },
            bridge: bridge(windowCounts: { _ in 0 })
        )
        #expect(cancelOutcome == .cancelled)
        #expect(!cancelOutcome.isFailure)

        // Earlier verified hide must NOT mask a subsequent persistent AX failure.
        let flakyPolls = Mutex(0)
        let flakyBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in
                flakyPolls.withLock { n in
                    n += 1
                    // Poll 1: 1, Poll 2: 0 (verified hide #1), Poll 3+: 1 (AX fails).
                    return n == 2 ? 0 : 1
                }
            },
            setApplicationHidden: { _ in flakyPolls.withLock { $0 <= 1 } },
            sleep: { _ in }
        )
        let maskedCheck = HarmonyOSWindowHider.watchAndHide(
            pid: 4242,
            timeout: 0.05,
            pollInterval: 0.01,
            keepWatching: true,
            shouldStop: { flakyPolls.withLock { $0 >= 5 } },
            bridge: flakyBridge
        )
        #expect(maskedCheck == .axHideFailed)

        // keepWatching catches both a late first window and a second window after the first hide,
        // confirming each disappears (count returns 0) and reporting every distinct hide.
        let latePolls = Mutex(0)
        let lateHidden = Mutex<[pid_t]>([])
        let lateHideCallbacks = Mutex(0)
        let lateBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in
                latePolls.withLock { n in
                    n += 1
                    // Poll 3 -> 1 (hide -> poll 4 -> 0), Poll 6 -> 1 (hide -> poll 7 -> 0).
                    return (n == 3 || n == 6) ? 1 : 0
                }
            },
            setApplicationHidden: { pid in
                lateHidden.withLock { $0.append(pid) }
                return true
            },
            sleep: { _ in }
        )
        let stopFlag = Mutex(false)
        let lateOutcome = HarmonyOSWindowHider.watchAndHide(
            pid: 4242,
            timeout: 5.0,
            pollInterval: 0.01,
            keepWatching: true,
            shouldStop: { latePolls.withLock { $0 >= 8 } || stopFlag.withLock { $0 } },
            onOutcome: { o in if o == .hidden { lateHideCallbacks.withLock { $0 += 1 } } },
            bridge: lateBridge
        )
        stopFlag.withLock { $0 = true }
        #expect(lateOutcome == .hidden)
        #expect(lateHidden.withLock { $0 } == [4242, 4242])
        #expect(lateHideCallbacks.withLock { $0 } == 2)

        // Missing process identity fails closed (refuses to touch any PID without pinned identity).
        let hiddenCountBeforeNoId = hiddenPIDs.withLock { $0 }.count
        let noIdentityBridge = bridge(identity: { _ in nil }, windowCounts: { _ in 1 })
        #expect(HarmonyOSWindowHider.hideOnce(pid: 4242, bridge: noIdentityBridge) == .processExited)
        let noIdSession = HarmonyOSWindowHider.WatchSession(pid: 4242, timeout: 0.1, bridge: noIdentityBridge)
        #expect(!noIdSession.isRunning)
        #expect(noIdSession.hideNowIfNeeded() == .processExited)
        #expect(hiddenPIDs.withLock { $0 }.count == hiddenCountBeforeNoId)

        // WatchSession preserves unrecovered failure outcome even when hideNowIfNeeded transitions to 0 windows.
        let winState = Mutex(1)
        let transitionBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in winState.withLock { $0 } },
            setApplicationHidden: { _ in false },
            sleep: { _ in }
        )
        let sessionOutcomes = Mutex<[HarmonyOSWindowHider.HideOutcome]>([])
        let watchSession = HarmonyOSWindowHider.WatchSession(
            pid: 4242,
            timeout: 0.5,
            pollInterval: 0.05,
            keepWatching: true,
            onOutcome: { o in sessionOutcomes.withLock { $0.append(o) } },
            bridge: transitionBridge
        )
        #expect(watchSession.hideNowIfNeeded() == .axHideFailed)
        winState.withLock { $0 = 0 }
        #expect(watchSession.hideNowIfNeeded() == .alreadyHidden)
        #expect(watchSession.lastFailureOutcome == .axHideFailed)
        #expect(watchSession.lastOutcome == .axHideFailed)
        #expect(sessionOutcomes.withLock { $0 }.contains(.axHideFailed))
        watchSession.stop()

        // extendDeadline keeps the watcher alive past the original deadline to hide a late window.
        let delayedVisible = Mutex(false)
        let delayedPolls = Mutex(0)
        let delayedBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in
                guard delayedVisible.withLock({ $0 }) else { return 0 }
                return delayedPolls.withLock { n in n += 1; return n == 1 ? 1 : 0 }
            },
            setApplicationHidden: { _ in true },
            sleep: { _ in }
        )
        let extSession = HarmonyOSWindowHider.WatchSession(
            pid: 4242,
            timeout: 0.06,
            pollInterval: 0.01,
            keepWatching: true,
            bridge: delayedBridge
        )
        extSession.extendDeadline(by: 1.0)
        Thread.sleep(forTimeInterval: 0.12)
        #expect(extSession.isRunning)
        delayedVisible.withLock { $0 = true }
        for _ in 0..<40 {
            if extSession.hiddenCount >= 1 { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(extSession.hiddenCount == 1)
        extSession.stop()

        // WatchSession accurately counts repeated verified hides across zero-window polls.
        let repeatPolls = Mutex(0)
        let repeatBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in
                repeatPolls.withLock { n in
                    n += 1
                    // Poll 1 -> 1 (hide -> poll 2 -> 0), Poll 4 -> 1 (hide -> poll 5 -> 0).
                    return (n == 1 || n == 4) ? 1 : 0
                }
            },
            setApplicationHidden: { _ in true },
            sleep: { _ in }
        )
        let countSession = HarmonyOSWindowHider.WatchSession(
            pid: 4242,
            timeout: 2.0,
            pollInterval: 0.01,
            keepWatching: true,
            bridge: repeatBridge
        )
        for _ in 0..<80 {
            if countSession.hiddenCount >= 2 { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(countSession.hiddenCount == 2)
        countSession.stop()
    }

    @Test("Wave 1 (#3179): WatchSession unifies state and hideNowCapturingState reads priorFailure atomically")
    func watchSessionUnifiedStateSnapshot() {
        let winState = Mutex(1)
        let hideResult = Mutex(false)
        let events = Mutex<[HarmonyOSWindowHider.HideOutcome]>([])
        let bridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in winState.withLock { $0 } },
            setApplicationHidden: { _ in hideResult.withLock { $0 } },
            sleep: { _ in }
        )
        let session = HarmonyOSWindowHider.WatchSession(
            pid: 4242,
            timeout: 1.0,
            pollInterval: 0.05,
            keepWatching: true,
            onOutcome: { o in events.withLock { $0.append(o) } },
            bridge: bridge
        )
        // First failure recorded and emitted once.
        let first = session.hideNowCapturingState()
        #expect(first.immediate == .axHideFailed)
        #expect(session.lastFailureOutcome == .axHideFailed)
        let second = session.hideNowCapturingState()
        #expect(second.priorFailure == .axHideFailed)
        #expect(second.immediate == .axHideFailed)
        #expect(events.withLock { $0.filter { $0 == .axHideFailed }.count } == 1)

        // Transitioning to 0 windows without verified hide preserves priorFailure atomically.
        winState.withLock { $0 = 0 }
        let third = session.hideNowCapturingState()
        #expect(third.priorFailure == .axHideFailed)
        #expect(third.immediate == .alreadyHidden)
        #expect(session.lastFailureOutcome == .axHideFailed)
        #expect(session.lastOutcome == .axHideFailed)

        // Once a window appears and hides cleanly, state clears failure and increments hiddenCount.
        winState.withLock { $0 = 1 }
        hideResult.withLock { $0 = true }
        let calls = Mutex(0)
        let clearBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in calls.withLock { n in n += 1; return n == 1 ? 1 : 0 } },
            setApplicationHidden: { _ in true },
            sleep: { _ in }
        )
        let clearSession = HarmonyOSWindowHider.WatchSession(
            pid: 4242,
            timeout: 1.0,
            pollInterval: 0.05,
            keepWatching: false,
            bridge: clearBridge
        )
        for _ in 0..<40 {
            if clearSession.hiddenCount >= 1 { break }
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(clearSession.hiddenCount == 1)
        #expect(clearSession.lastFailureOutcome == nil)
        #expect(clearSession.lastOutcome == .hidden)
        session.stop()
        clearSession.stop()

        // Synchronous hide accepted by AX with delayed clear sets pendingHideVerification;
        // subsequent zero-window check consumes verification, clears failure, and increments hiddenCount.
        let delayedWin = Mutex(1)
        let pendingEvents = Mutex<[HarmonyOSWindowHider.HideOutcome]>([])
        let bgAsleep = DispatchSemaphore(value: 0)
        let releaseBG = DispatchSemaphore(value: 0)
        defer { releaseBG.signal() }
        let pendingBridge = HarmonyOSWindowHider.SystemBridge(
            currentProcessIdentifier: { 9001 },
            isProcessAlive: { _ in true },
            isAccessibilityTrusted: { true },
            onscreenWindowCount: { _ in delayedWin.withLock { $0 } },
            setApplicationHidden: { _ in true },
            sleep: { interval in
                if interval >= 1.0 {
                    bgAsleep.signal()
                    _ = releaseBG.wait(timeout: .now() + 5.0)
                }
            }
        )
        let pendingSession = HarmonyOSWindowHider.WatchSession(
            pid: 4242,
            timeout: nil,
            pollInterval: 60.0,
            keepWatching: true,
            onOutcome: { o in pendingEvents.withLock { $0.append(o) } },
            bridge: pendingBridge
        )
        // Wait for the initial background poll to enter its 60s sleep before mutating delayedWin.
        _ = bgAsleep.wait(timeout: .now() + 2.0)
        let acceptedPending = pendingSession.hideNowCapturingState()
        #expect(acceptedPending.immediate == .axHideFailed)
        #expect(pendingSession.lastFailureOutcome == .axHideFailed)
        delayedWin.withLock { $0 = 0 }
        let verifiedClear = pendingSession.hideNowCapturingState()
        #expect(verifiedClear.priorFailure == .axHideFailed)
        #expect(verifiedClear.immediate == .hidden)
        #expect(verifiedClear.hiddenCount == 1)
        #expect(pendingSession.lastFailureOutcome == nil)
        #expect(pendingSession.lastOutcome == .hidden)
        #expect(pendingEvents.withLock { $0.contains(.hidden) })
        pendingSession.stop()
    }

    @Test("IOSLiveAdapter auto-accepts SpringBoard 'Open in ...?' alert via WDA and fails honestly if acceptance fails")
    func iosSpringBoardOpenInAlertHandling() throws {
        #expect(IOSLiveAdapter.isSpringBoardOpenInAlert(#"Open in "Claviger"?"#))
        #expect(IOSLiveAdapter.isSpringBoardOpenInAlert("Open in \u{201C}Claviger\u{201D}?"))
        #expect(IOSLiveAdapter.isSpringBoardOpenInAlert(#"Open this page in "Claviger"?"#))
        #expect(!IOSLiveAdapter.isSpringBoardOpenInAlert(#"Delete "Vault"?"#))
        #expect(!IOSLiveAdapter.isSpringBoardOpenInAlert(#"Allow "Claviger" to send notifications?"#))

        let route = RouteDefinition(
            id: "vault",
            title: "Vault",
            group: "Primary",
            deepLink: "claviger://vault",
            fixtures: [],
            platforms: [.ios]
        )
        let bootedJSON = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"udid":"11111111-1111-1111-1111-111111111111","name":"iPhone 17","state":"Booted","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}}"#
        let exec = MockCommandExecutor { spec in
            if spec.arguments.contains("list") {
                return .init(exitCode: 0, stdoutString: bootedJSON)
            }
            return .init(exitCode: 0)
        }
        let session = LiveSession(
            sessionId: "ios-alert-test",
            platform: .ios,
            device: "11111111-1111-1111-1111-111111111111",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: ["wdaURL": "http://127.0.0.1:8100", "wdaUDID": "11111111-1111-1111-1111-111111111111"]
        )

        // 1. Matching "Open in 'Claviger'?" alert (even delayed 1 poll) is auto-accepted via POST /alert/accept.
        let callsOK = Mutex<[String]>([])
        let textPolls = Mutex(0)
        let wdaOK = IOSLiveAdapter(executor: exec, alertPollAttempts: 3, alertPollIntervalMilliseconds: 5) { method, url, _ in
            callsOK.withLock { $0.append("\(method) \(url.path)") }
            if method == "POST" && url.path == "/session" {
                return (200, Data(#"{"sessionId":"abc123"}"#.utf8))
            }
            if method == "GET" && url.path == "/session/abc123/alert/text" {
                let n = textPolls.withLock { c -> Int in c += 1; return c }
                if n == 1 {
                    return (404, Data(#"{"value":{"error":"no such alert"}}"#.utf8))
                }
                return (200, Data(#"{"value":"Open in \"Claviger\"?"}"#.utf8))
            }
            if method == "POST" && url.path == "/session/abc123/alert/accept" {
                return (200, Data(#"{"value":null}"#.utf8))
            }
            return (404, Data())
        }
        let receipt = try wdaOK.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: session)
        #expect(receipt.ok)
        #expect(receipt.detail.contains("SpringBoard confirmation alert"))
        #expect(callsOK.withLock { $0.contains("POST /session/abc123/alert/accept") })
        #expect(callsOK.withLock { $0.contains("DELETE /session/abc123") })

        // 2. Non-matching alert (e.g. Delete Vault?) must NOT be auto-accepted, and one-shot session must still be deleted.
        let callsIgnore = Mutex<[String]>([])
        let wdaIgnore = IOSLiveAdapter(executor: exec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0) { method, url, _ in
            callsIgnore.withLock { $0.append("\(method) \(url.path)") }
            if method == "POST" && url.path == "/session" {
                return (200, Data(#"{"sessionId":"abc123"}"#.utf8))
            }
            if method == "GET" && url.path == "/session/abc123/alert/text" {
                return (200, Data(#"{"value":"Delete \"Vault\"?"}"#.utf8))
            }
            return (404, Data())
        }
        let ignoreReceipt = try wdaIgnore.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: session)
        #expect(ignoreReceipt.ok)
        #expect(!callsIgnore.withLock { $0.contains("POST /session/abc123/alert/accept") })
        #expect(callsIgnore.withLock { $0.contains("DELETE /session/abc123") })

        // 3. Acceptance failure MUST fail honestly (throw LiveRuntimeError.ioFailed).
        let wdaFail = IOSLiveAdapter(executor: exec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0) { method, url, _ in
            if method == "POST" && url.path == "/session" {
                return (200, Data(#"{"sessionId":"abc123"}"#.utf8))
            }
            if method == "GET" && url.path == "/session/abc123/alert/text" {
                return (200, Data(#"{"value":"Open in \"Claviger\"?"}"#.utf8))
            }
            if method == "POST" && url.path == "/session/abc123/alert/accept" {
                return (500, Data(#"{"value":{"error":"unable to accept"}}"#.utf8))
            }
            return (404, Data())
        }
        #expect(throws: LiveRuntimeError.self) {
            try wdaFail.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: session)
        }

        // 4. Stale WDA session HTTP 404 (invalid session id) MUST fail honestly, NOT pretend no alert exists.
        let wdaStale = IOSLiveAdapter(executor: exec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0) { method, url, _ in
            if method == "POST" && url.path == "/session" {
                return (200, Data(#"{"sessionId":"abc123"}"#.utf8))
            }
            if method == "GET" && url.path == "/session/abc123/alert/text" {
                return (404, Data(#"{"value":{"error":"invalid session id"}}"#.utf8))
            }
            return (404, Data())
        }
        #expect(throws: LiveRuntimeError.self) {
            try wdaStale.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: session)
        }

        // 5. Mismatched wdaUDID MUST NEVER invoke WDA against another simulator.
        let mismatchedSession = LiveSession(
            sessionId: "ios-alert-mismatch",
            platform: .ios,
            device: "11111111-1111-1111-1111-111111111111",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: ["wdaURL": "http://127.0.0.1:8100", "wdaUDID": "22222222-2222-2222-2222-222222222222"]
        )
        let mismatchedCalls = Mutex(0)
        let wdaMismatch = IOSLiveAdapter(executor: exec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0) { _, _, _ in
            mismatchedCalls.withLock { $0 += 1 }
            return (200, Data(#"{"sessionId":"abc123"}"#.utf8))
        }
        let mismatchReceipt = try wdaMismatch.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: mismatchedSession)
        #expect(mismatchReceipt.ok)
        #expect(mismatchedCalls.withLock { $0 } == 0)

        // 6. idb fallback ignores unrelated Open button outside an Alert container, taps only scoped Alert Open button.
        let flatAX = #"[{"type":"Button","AXLabel":"Open","enabled":true,"frame":{"x":10,"y":10,"width":60,"height":30}},{"type":"StaticText","AXLabel":"Open in \"Claviger\"?","enabled":true,"frame":{"x":50,"y":200,"width":200,"height":40}}]"#
        let idbFlatExec = MockCommandExecutor { spec in
            if spec.arguments.contains("list") { return .init(exitCode: 0, stdoutString: bootedJSON) }
            if spec.executable == "which" { return .init(exitCode: 0, stdoutString: "/usr/local/bin/idb\n") }
            if spec.arguments.contains("describe-all") { return .init(exitCode: 0, stdoutString: flatAX) }
            return .init(exitCode: 0)
        }
        let noWDA = LiveSession(sessionId: "ios-idb-flat", platform: .ios, device: "11111111-1111-1111-1111-111111111111", posture: .phone, host: "local", status: "running", startedAt: "")
        let flatReceipt = try IOSLiveAdapter(executor: idbFlatExec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0)
            .navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: noWDA)
        #expect(flatReceipt.ok)
        #expect(!idbFlatExec.executedSpecs.contains { $0.arguments.contains("tap") })

        let scopedAX = #"[{"type":"Button","AXLabel":"Open","enabled":true,"frame":{"x":10,"y":10,"width":60,"height":30}},{"type":"Alert","AXLabel":"Alert","enabled":true,"frame":{"x":40,"y":200,"width":300,"height":160},"children":[{"type":"StaticText","AXLabel":"Open in \"Claviger\"?","enabled":true,"frame":{"x":50,"y":210,"width":280,"height":40}},{"type":"Button","AXLabel":"Open","enabled":true,"frame":{"x":200,"y":300,"width":100,"height":40}}]}]"#
        let idbScopedExec = MockCommandExecutor { spec in
            if spec.arguments.contains("list") { return .init(exitCode: 0, stdoutString: bootedJSON) }
            if spec.executable == "which" { return .init(exitCode: 0, stdoutString: "/usr/local/bin/idb\n") }
            if spec.arguments.contains("describe-all") { return .init(exitCode: 0, stdoutString: scopedAX) }
            return .init(exitCode: 0)
        }
        let scopedReceipt = try IOSLiveAdapter(executor: idbScopedExec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0)
            .navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: noWDA)
        #expect(scopedReceipt.ok)
        #expect(scopedReceipt.detail.contains("SpringBoard confirmation alert"))
        #expect(idbScopedExec.executedSpecs.contains { $0.arguments.contains("tap") && $0.arguments.contains("250") && $0.arguments.contains("320") })
    }

    @Test("IOSLiveAdapter passes --nested to idb describe-all and scopes deep nested alert containers cleanly")
    func iosIDBNestedAlertContainment() throws {
        let adapter = IOSLiveAdapter(executor: MockCommandExecutor { _ in .init(exitCode: 0) })
        let bootedSpec = try adapter.buildIDBAXTreeCommand(device: "booted", host: nil)
        #expect(bootedSpec.arguments == ["ui", "describe-all", "--json", "--nested"])
        let udidSpec = try adapter.buildIDBAXTreeCommand(device: "11111111-1111-1111-1111-111111111111", host: nil)
        #expect(udidSpec.arguments == ["ui", "describe-all", "--json", "--nested", "--udid", "11111111-1111-1111-1111-111111111111"])

        let bootedJSON = #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-0":[{"udid":"11111111-1111-1111-1111-111111111111","name":"iPhone 17","state":"Booted","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}}"#
        let route = RouteDefinition(id: "vault", title: "Vault", group: "Primary", deepLink: "claviger://vault", fixtures: [], platforms: [.ios])
        let session = LiveSession(sessionId: "ios-idb-nested", platform: .ios, device: "11111111-1111-1111-1111-111111111111", posture: .phone, host: "local", status: "running", startedAt: "")

        // Deep (>8 levels) nested SpringBoard tree with role_description="alert" on an "Other" container + empty AXLabel with title="Open",
        // plus an unrelated sibling Alert holding a different "Open" button that must NOT be tapped unless paired with Open-in text.
        let deepNestedAX = """
        {
          "type": "Application",
          "frame": {"x": 0, "y": 0, "width": 390, "height": 844},
          "children": [
            {
              "type": "Alert",
              "frame": {"x": 10, "y": 10, "width": 100, "height": 80},
              "children": [
                {"type": "StaticText", "AXLabel": "Delete Vault?", "frame": {"x": 12, "y": 12, "width": 90, "height": 20}},
                {"type": "Button", "AXLabel": "Open", "enabled": true, "frame": {"x": 15, "y": 40, "width": 50, "height": 30}}
              ]
            },
            {
              "type": "Window",
              "frame": {"x": 0, "y": 0, "width": 390, "height": 844},
              "children": [
                {"type": "Other", "frame": {"x": 0, "y": 0, "width": 390, "height": 844}, "children": [
                  {"type": "Other", "frame": {"x": 0, "y": 0, "width": 390, "height": 844}, "children": [
                    {"type": "Other", "frame": {"x": 0, "y": 0, "width": 390, "height": 844}, "children": [
                      {"type": "Other", "role_description": "alert", "frame": {"x": 40, "y": 240, "width": 310, "height": 180}, "children": [
                        {"type": "ScrollView", "frame": {"x": 40, "y": 240, "width": 310, "height": 120}, "children": [
                          {"type": "Other", "frame": {"x": 50, "y": 250, "width": 290, "height": 80}, "children": [
                            {"type": "StaticText", "AXLabel": "", "AXValue": "Open in \\"Claviger\\"?", "frame": {"x": 55, "y": 260, "width": 280, "height": 40}}
                          ]}
                        ]},
                        {"type": "CollectionView", "frame": {"x": 40, "y": 360, "width": 310, "height": 60}, "children": [
                          {"type": "Cell", "frame": {"x": 200, "y": 365, "width": 140, "height": 50}, "children": [
                            {"type": "Button", "AXLabel": "", "title": "Open", "enabled": true, "frame": {"x": 210, "y": 370, "width": 120, "height": 40}}
                          ]}
                        ]}
                      ]}
                    ]}
                  ]}
                ]}
              ]
            }
          ]
        }
        """
        let exec = MockCommandExecutor { spec in
            if spec.arguments.contains("list") { return .init(exitCode: 0, stdoutString: bootedJSON) }
            if spec.executable == "which" { return .init(exitCode: 0, stdoutString: "/usr/local/bin/idb\n") }
            if spec.arguments.contains("describe-all") {
                #expect(spec.arguments.contains("--nested"))
                return .init(exitCode: 0, stdoutString: deepNestedAX)
            }
            return .init(exitCode: 0)
        }
        let receipt = try IOSLiveAdapter(executor: exec, alertPollAttempts: 1, alertPollIntervalMilliseconds: 0)
            .navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: session)
        #expect(receipt.ok)
        #expect(receipt.detail.contains("SpringBoard confirmation alert"))
        #expect(exec.executedSpecs.contains { $0.arguments.contains("tap") && $0.arguments.contains("270") && $0.arguments.contains("390") })
        #expect(!exec.executedSpecs.contains { $0.arguments.contains("tap") && $0.arguments.contains("40") && $0.arguments.contains("55") })
    }

    @Test("IOSLiveAdapter reuses cached WDA sessions, retries once on 404 invalid session, and cleans up via DELETE")
    func iosWDASessionReuseRetryAndCleanup() throws {
        let base = try #require(URL(string: "http://127.0.0.1:8100"))
        let requests = Mutex<[(method: String, path: String)]>([])
        let createdCount = Mutex(0)
        let expireFirstSession = Mutex(false)
        let adapter = IOSLiveAdapter(executor: MockCommandExecutor { _ in .init(exitCode: 0) }) { method, url, _ in
            requests.withLock { $0.append((method, url.path)) }
            if method == "POST" && url.path == "/session" {
                let n = createdCount.withLock { $0 += 1; return $0 }
                return (200, Data(#"{"sessionId":"sess-\#(n)"}"#.utf8))
            }
            if url.path.hasPrefix("/session/sess-1/") && expireFirstSession.withLock({ $0 }) {
                return (404, Data(#"{"value":{"error":"invalid session id"}}"#.utf8))
            }
            if method == "DELETE" && url.path.hasPrefix("/session/") {
                return (200, Data(#"{"value":null}"#.utf8))
            }
            return (200, Data(#"{"value":null}"#.utf8))
        }

        // 1. Multiple calls reuse sess-1 (single POST /session).
        _ = try adapter.executeWDAInput(action: .tap(x: 10, y: 20, target: nil), baseURL: base)
        _ = try adapter.executeWDAInput(action: .type(text: "hi", target: nil), baseURL: base)
        #expect(createdCount.withLock { $0 } == 1)
        #expect(requests.withLock { $0.contains { $0 == ("POST", "/session/sess-1/wda/tap") } })
        #expect(requests.withLock { $0.contains { $0 == ("POST", "/session/sess-1/wda/keys") } })

        // 2. When cached sess-1 expires (404 invalid session id), adapter starts sess-2 and retries once.
        expireFirstSession.withLock { $0 = true }
        _ = try adapter.executeWDAInput(action: .tap(x: 30, y: 40, target: nil), baseURL: base)
        #expect(createdCount.withLock { $0 } == 2)
        #expect(requests.withLock { $0.contains { $0 == ("POST", "/session/sess-2/wda/tap") } })

        // 3. One-shot helper always deletes its session even when the body throws.
        #expect(throws: LiveRuntimeError.self) {
            try adapter.withOneShotWDASession(base) { _ in
                throw LiveRuntimeError.ioFailed("boom")
            }
        }
        #expect(requests.withLock { $0.contains { $0 == ("DELETE", "/session/sess-3") } })

        // 4. stop() cleans up the remaining cached sess-2 via DELETE /session/sess-2.
        _ = try adapter.stop(sessionId: "ios-test", host: nil)
        #expect(requests.withLock { $0.contains { $0 == ("DELETE", "/session/sess-2") } })
    }
}
