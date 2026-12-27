import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Route and action bug fixes")
struct RouteAndActionFixesTests {
    @Test("PlaywrightBridge fails closed on HTTP >= 400 in open and navigate")
    func playwrightRejectsHTTPErrors() throws {
        let script = PlaywrightBridge.script
        #expect(script.contains("response.status() >= 400"))
        #expect(script.contains("NAVIGATION_FAILED"))

        guard let node = PlaywrightBridge.resolveNodeExecutable() else { return }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-pw-404-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let fakePW = tempDir.appendingPathComponent("node_modules/playwright")
        try FileManager.default.createDirectory(at: fakePW, withIntermediateDirectories: true)
        let fakeJS = #"""
        module.exports = {
          chromium: {
            launch: async () => ({
              newContext: async () => ({
                newPage: async () => ({
                  on: () => {},
                  setViewportSize: async () => {},
                  emulateMedia: async () => {},
                  goto: async (url) => ({ status: () => url.includes('/missing') ? 404 : 200 }),
                }),
                newCDPSession: async () => ({ detach: async () => {}, on: () => {}, off: () => {}, send: async () => {} }),
                close: async () => {},
              }),
              close: async () => {},
            }),
          },
        };
        """#
        try Data(fakeJS.utf8).write(to: fakePW.appendingPathComponent("index.js"))
        let scriptFile = tempDir.appendingPathComponent("bridge.cjs")
        try Data(script.utf8).write(to: scriptFile)

        let payload = [
            #"{"id":1,"op":"open","session":"s404","url":"http://127.0.0.1/missing","width":800,"height":600}"#,
            #"{"id":2,"op":"open","session":"s200","url":"http://127.0.0.1/ok","width":800,"height":600}"#,
            #"{"id":3,"op":"navigate","session":"s200","url":"http://127.0.0.1/missing","width":800,"height":600}"#,
        ].joined(separator: "\n") + "\n"

        let payloadFile = tempDir.appendingPathComponent("input.ndjson")
        try Data(payload.utf8).write(to: payloadFile)
        let inputHandle = try FileHandle(forReadingFrom: payloadFile)
        defer { try? inputHandle.close() }

        let result = try SafeSubprocess.run(
            executable: node,
            arguments: [scriptFile.path],
            environment: ["NODE_PATH": tempDir.appendingPathComponent("node_modules").path],
            stdin: inputHandle,
            timeout: 15.0
        )
        let lines = result.stdoutString.split(whereSeparator: \.isNewline).compactMap { line -> [String: Any]? in
            try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }
        #expect(lines.count == 3)
        let byID = Dictionary(uniqueKeysWithValues: lines.compactMap { row -> (Int, [String: Any])? in
            guard let id = row["id"] as? Int else { return nil }
            return (id, row)
        })
        #expect(byID[1]?["ok"] as? Bool == false)
        #expect(byID[1]?["code"] as? String == "NAVIGATION_FAILED")
        #expect(byID[1]?["status"] as? Int == 404)
        #expect(byID[2]?["ok"] as? Bool == true)
        #expect(byID[3]?["ok"] as? Bool == false)
        #expect(byID[3]?["code"] as? String == "NAVIGATION_FAILED")
        #expect(byID[3]?["status"] as? Int == 404)
    }

    @Test("WorkbenchRequests does not override explicit route fixture= with default typical")
    func workbenchDoesNotOverrideExplicitFixture() throws {
        let yaml = """
        version: 1
        project:
          id: demo
          name: Demo
        targets:
          ios:
            platform: ios
            app: com.example.demo
        routes:
          vault:
            title: Vault
            ios: { open: "demo://vault?fixture=populated" }
          plain:
            title: Plain
            ios: { open: "demo://plain" }
        """
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-wb-fixture-\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data(yaml.utf8).write(to: tmp)
        let manifest = try FaberManifest.load(from: tmp)
        let requests = try WorkbenchRequests(manifest: manifest, id: "ios", path: nil)
        let defaultChange = try requests.change(session: "s1", route: "vault")
        #expect(defaultChange.fixture == nil)
        let typicalChange = try requests.change(session: "s1", route: "vault", selection: .init(fixture: "typical"))
        #expect(typicalChange.fixture == nil)
        let explicitOverride = try requests.change(session: "s1", route: "vault", selection: .init(fixture: "empty"))
        #expect(explicitOverride.fixture == "empty")
        let plainDefault = try requests.change(session: "s1", route: "plain")
        #expect(plainDefault.fixture == "typical")
    }

    @Test("RuntimeSessions.resolvedManifestPath applies explicit -> session -> workbench -> cwd fallback and skips unrelated manifests")
    func manifestPathFallbackOrder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("faber-manifest-fallback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        func writeManifest(name: String, targetId: String) throws -> URL {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("faber.yaml")
            let yaml = """
            version: 1
            project:
              id: \(name)
              name: \(name)
            targets:
              \(targetId):
                platform: ios
                app: com.example.\(name)
            routes:
              home:
                title: Home
                \(targetId): { open: "\(name)://home" }
            """
            try Data(yaml.utf8).write(to: url)
            return url
        }

        let explicitURL = try writeManifest(name: "explicit", targetId: "ios")
        let sessionURL = try writeManifest(name: "session", targetId: "ios")
        let workbenchURL = try writeManifest(name: "workbench", targetId: "ios")
        let otherURL = try writeManifest(name: "other", targetId: "webonly")

        let paths = DaemonPaths(rootURL: root.appendingPathComponent("daemon"))
        let runtime = RuntimeSessions(paths: paths)
        let boundSession = SQLiteLedger.Session(
            session: "s1", targetId: "ios", platform: .ios, device: nil, posture: nil,
            captureKind: .sampledPreview, epoch: 1, status: "running", manifestPath: sessionURL.path
        )
        let unboundSession = SQLiteLedger.Session(
            session: "s2", targetId: "ios", platform: .ios, device: nil, posture: nil,
            captureKind: .sampledPreview, epoch: 1, status: "running", manifestPath: nil
        )

        #expect(runtime.resolvedManifestPath(explicit: explicitURL.path, session: boundSession) == explicitURL.path)
        #expect(runtime.resolvedManifestPath(explicit: nil, session: boundSession) == sessionURL.path)

        let stateURL = paths.rootURL.appendingPathComponent(WorkbenchStateStore.fileName)
        try FileManager.default.createDirectory(at: paths.rootURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(WorkbenchStateRecord(seq: 1, manifestPath: workbenchURL.path, source: "test"))
            .write(to: stateURL)
        #expect(runtime.resolvedManifestPath(explicit: nil, session: unboundSession) == workbenchURL.path)

        try JSONEncoder().encode(WorkbenchStateRecord(seq: 2, manifestPath: otherURL.path, source: "test"))
            .write(to: stateURL)
        #expect(runtime.resolvedManifestPath(explicit: nil, session: unboundSession) == nil)
    }

    @Test("DaemonRouter classifies Android unsupported intents and device states as non-retryable UNSUPPORTED")
    func androidErrorClassification() throws {
        let intentErr = DaemonRouter.classifyLiveRuntimeError(
            .commandFailed(
                command: "adb shell am start",
                exitCode: 0,
                stderr: "Error: Activity not started, unable to resolve Intent { act=android.intent.action.VIEW dat=claviger://vault }"
            )
        )
        #expect(intentErr.code == -32602)
        if case .object(let data)? = intentErr.data {
            #expect(data["code"] == .string("UNSUPPORTED"))
            #expect(data["exitCode"] == .integer(2))
            #expect(data["retryable"] == .bool(false))
        } else {
            Issue.record("Expected structured error data for unable to resolve Intent")
        }

        let stateErr = DaemonRouter.classifyLiveRuntimeError(
            .commandFailed(
                command: "adb shell cmd device_state state 2",
                exitCode: 1,
                stderr: "IllegalArgumentException: Requested state: 2 is not supported"
            )
        )
        #expect(stateErr.code == -32602)
        if case .object(let data)? = stateErr.data {
            #expect(data["code"] == .string("UNSUPPORTED"))
            #expect(data["exitCode"] == .integer(2))
            #expect(data["retryable"] == .bool(false))
        } else {
            Issue.record("Expected structured error data for Requested state not supported")
        }

        let invalidErr = DaemonRouter.classifyLiveRuntimeError(.invalidInput("bad target"))
        if case .object(let data)? = invalidErr.data {
            #expect(data["code"] == .string("INVALID_PARAMS"))
            #expect(data["retryable"] == .bool(false))
        } else {
            Issue.record("Expected INVALID_PARAMS error data")
        }

        struct StubExecutor: RuntimeCommandExecutor {
            let handler: @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput { handler(spec) }
        }
        // Verify the production AndroidLiveAdapter.navigate path rejects exit-0 unresolved Intent output.
        let androidMock = StubExecutor { spec in
            if spec.arguments.contains("devices") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554\tdevice\n")
            }
            if spec.arguments.contains("am") {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: "Error: Activity not started, unable to resolve Intent { act=android.intent.action.VIEW dat=claviger://vault }\n"
                )
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        let androidAdapter = AndroidLiveAdapter(executor: androidMock)
        let route = RouteDefinition(id: "vault", title: "Vault", group: "Primary", deepLink: "claviger://vault", fixtures: [], platforms: [.android])
        let androidSession = LiveSession(
            sessionId: "android-intent-test",
            platform: .android,
            device: "emulator-5554",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: ""
        )
        do {
            _ = try androidAdapter.navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: androidSession)
            Issue.record("Expected AndroidLiveAdapter.navigate to fail closed on exit-0 unable to resolve Intent")
        } catch let error as LiveRuntimeError {
            let classified = DaemonRouter.classifyLiveRuntimeError(error)
            #expect(classified.code == -32602)
            if case .object(let data)? = classified.data {
                #expect(data["code"] == .string("UNSUPPORTED"))
                #expect(data["retryable"] == .bool(false))
            } else {
                Issue.record("Expected UNSUPPORTED error data from AndroidLiveAdapter.navigate failure")
            }
        }
        // Verify exit-1 stdout unresolved Intent preserves UNSUPPORTED classification,
        // and singleTop START_DELIVERED_TO_TOP succeeds cleanly.
        let exit1Mock = StubExecutor { spec in
            if spec.arguments.contains("devices") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554\tdevice\n")
            }
            if spec.arguments.contains("am") {
                return RuntimeCommandOutput(
                    exitCode: 1,
                    stdoutString: "Error: Activity not started, unable to resolve Intent { act=android.intent.action.VIEW dat=claviger://missing }\n"
                )
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        do {
            _ = try AndroidLiveAdapter(executor: exit1Mock).navigate(route: route, deepLink: "claviger://missing", fixture: nil, theme: nil, session: androidSession)
            Issue.record("Expected AndroidLiveAdapter.navigate to fail closed on exit-1 stdout unable to resolve Intent")
        } catch let error as LiveRuntimeError {
            let classified = DaemonRouter.classifyLiveRuntimeError(error)
            if case .object(let data)? = classified.data {
                #expect(data["code"] == .string("UNSUPPORTED"))
                #expect(data["retryable"] == .bool(false))
            } else {
                Issue.record("Expected UNSUPPORTED error data for exit-1 stdout unresolved Intent")
            }
        }

        let deliveredMock = StubExecutor { spec in
            if spec.arguments.contains("devices") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "List of devices attached\nemulator-5554\tdevice\n")
            }
            if spec.arguments.contains("am") {
                return RuntimeCommandOutput(
                    exitCode: 0,
                    stdoutString: "Warning: Activity not started, intent has been delivered to currently running top-most instance.\nStatus: ok\n"
                )
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        let deliveredReceipt = try AndroidLiveAdapter(executor: deliveredMock)
            .navigate(route: route, deepLink: "claviger://vault", fixture: nil, theme: nil, session: androidSession)
        #expect(deliveredReceipt.ok)
    }

    @Test("DaemonRouter classifies HarmonyOS unsupported foldable postures as non-retryable UNSUPPORTED")
    func harmonyUnsupportedPostureClassification() throws {
        struct StubExecutor: RuntimeCommandExecutor {
            let handler: @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput
            func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput { handler(spec) }
        }
        let emuSession = LiveSession(
            sessionId: "harmony-posture-test",
            platform: .harmony,
            device: "127.0.0.1:14800",
            posture: .phone,
            host: "local",
            status: "running",
            startedAt: "",
            metadata: ["emulatorName": "Huawei_Phone"]
        )
        // 1. Unadvertised fold flag on guest hidumper -> UNSUPPORTED (exit 2, retryable: false).
        let unadvertised = HarmonyOSLiveAdapter(executor: StubExecutor { _ in
            RuntimeCommandOutput(exitCode: 0, stdoutString: " -yy |expand both axes")
        })
        do {
            _ = try unadvertised.input(action: .posture(.unfolded), session: emuSession)
            Issue.record("Expected HarmonyOS unadvertised fold control to fail")
        } catch let error as LiveRuntimeError {
            let classified = DaemonRouter.classifyLiveRuntimeError(error)
            #expect(classified.code == -32602)
            if case .object(let data)? = classified.data {
                #expect(data["code"] == .string("UNSUPPORTED"))
                #expect(data["exitCode"] == .integer(2))
                #expect(data["retryable"] == .bool(false))
            } else {
                Issue.record("Expected UNSUPPORTED error data")
            }
        }

        // 2. Guest rejecting posture command with "not supported" -> UNSUPPORTED (distinguish -y from -a query).
        let rejected = HarmonyOSLiveAdapter(executor: StubExecutor { spec in
            if spec.arguments.contains(where: { $0.contains(" -a -y") }) {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Fold posture is not supported on this device\n__FABER_RC__=1\n")
            }
            if spec.arguments.suffix(2) == ["-a", "-a"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "FoldStatus: 2")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: " -y |expand")
        })
        do {
            _ = try rejected.input(action: .posture(.unfolded), session: emuSession)
            Issue.record("Expected HarmonyOS rejected posture change to fail")
        } catch let error as LiveRuntimeError {
            let classified = DaemonRouter.classifyLiveRuntimeError(error)
            #expect(classified.code == -32602)
            if case .object(let data)? = classified.data {
                #expect(data["code"] == .string("UNSUPPORTED"))
                #expect(data["exitCode"] == .integer(2))
                #expect(data["retryable"] == .bool(false))
            } else {
                Issue.record("Expected UNSUPPORTED error data")
            }
        }

        // 3. Physical device reporting zero fold state on exit-0 hidumper -> UNSUPPORTED.
        let physicalNoFold = HarmonyOSLiveAdapter(executor: StubExecutor { spec in
            if spec.arguments.contains("list") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "FMR0224101000123\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "DisplayManagerService: non-foldable display")
        })
        do {
            _ = try physicalNoFold.start(options: LiveStartOptions(device: "physical:FMR0224101000123", posture: .unfolded))
            Issue.record("Expected physical non-foldable HarmonyOS device to reject unfolded posture")
        } catch let error as LiveRuntimeError {
            let classified = DaemonRouter.classifyLiveRuntimeError(error)
            #expect(classified.code == -32602)
            if case .object(let data)? = classified.data {
                #expect(data["code"] == .string("UNSUPPORTED"))
                #expect(data["exitCode"] == .integer(2))
                #expect(data["retryable"] == .bool(false))
            } else {
                Issue.record("Expected UNSUPPORTED error data")
            }
        }

        // 4. Ambiguous FoldStatus reading MUST remain retryable INFRA_UNAVAILABLE (not UNSUPPORTED).
        let physicalAmbiguous = HarmonyOSLiveAdapter(executor: StubExecutor { spec in
            if spec.arguments.contains("list") {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "FMR0224101000123\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "FoldStatus: UNKNOWN")
        })
        do {
            _ = try physicalAmbiguous.start(options: LiveStartOptions(device: "physical:FMR0224101000123", posture: .unfolded))
            Issue.record("Expected ambiguous FoldStatus to fail")
        } catch let error as LiveRuntimeError {
            let classified = DaemonRouter.classifyLiveRuntimeError(error)
            #expect(classified.code == -32003)
            if case .object(let data)? = classified.data {
                #expect(data["exitCode"] == .integer(3))
            } else {
                Issue.record("Expected retryable exitCode=3 error data")
            }
        }
    }
}
