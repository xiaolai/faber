@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberCLI

@Suite("CLI doctor --cached and daemon target provision parity")
struct TargetLifecycleCLITests {
    @Test("CLIParser parses doctor --cached --platform --json")
    func parseDoctorCached() throws {
        let cmd = try CLIParser.parse(["doctor", "--cached", "--platform", "macos", "--json"])
        guard case .doctor(let options) = cmd else {
            Issue.record("Expected .doctor command")
            return
        }
        #expect(options.platform == .macos)
        #expect(options.deep == false)
        #expect(options.fix == false)
        #expect(options.cached == true)
        #expect(options.json == true)
    }

    @Test("doctor --cached --json reads daemon runtime.capabilities and local ledger identically")
    func doctorCachedDaemonAndLocalParity() throws {
        let root = URL(fileURLWithPath: "/tmp/fb-doc-\(String(UUID().uuidString.prefix(8)).lowercased())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths)
        try service.start()
        defer { service.stop() }

        let ledger = try SQLiteLedger(url: paths.databaseURL)
        try ledger.saveRuntimeCapability(RuntimeCapability(
            platform: .macos,
            fingerprint: String(repeating: "c", count: 64),
            checkedAt: "2026-12-18T22:10:00Z",
            status: "VERIFIED",
            passed: ["clone", "boot"],
            quarantined: [],
            remediation: nil
        ))

        let client = FaberDaemonClient(paths: paths, timeout: 5)
        let raw = try client.callResult(method: "runtime.capabilities", params: [:])
        #expect(raw.exitCode == 0)

        struct Envelope: Decodable {
            let capabilities: [String: DaemonRuntimeCapability]
        }
        let fromDaemon = try JSONDecoder().decode(Envelope.self, from: raw.data)
        let fromLocal = try SQLiteLedger.cachedRuntimeCapabilities(paths: paths)
        #expect(fromDaemon.capabilities == fromLocal)
        #expect(fromDaemon.capabilities["macos"]?.status == "VERIFIED")
        #expect(fromDaemon.capabilities["web"]?.status == "UNKNOWN")
    }

    @Test("target.provision dry-run succeeds over daemon RPC")
    func targetProvisionDaemonRPC() throws {
        let root = URL(fileURLWithPath: "/tmp/fb-prv-\(String(UUID().uuidString.prefix(8)).lowercased())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths)
        try service.start()
        defer { service.stop() }

        let client = FaberDaemonClient(paths: paths, timeout: 10)
        let result = try client.callResult(method: "target.provision", params: [
            "platform": "web",
            "dryRun": true,
        ])
        #expect(result.exitCode == 0)
        let receipt = try JSONDecoder().decode(TargetProvisionReceipt.self, from: result.data)
        #expect(receipt.ok == true)
        #expect(receipt.status == "planned")
        #expect(receipt.platform == "web")
    }

    @Test("faber target up preserves exit code 2 for INVALID_PARAMS and normalizes exitCode 0 failures to 1")
    func targetUpCLISubprocessPreservesDaemonFailureExitCodes() throws {
        let cli = try currentBuildCLI()
        func runTargetUp(serverError: JSONRPCError) throws -> (Int32, [String: Any]) {
            let dir = URL(fileURLWithPath: "/tmp/fb-cli-\(String(UUID().uuidString.prefix(8)).lowercased())", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: dir) }
            let paths = DaemonPaths(rootURL: dir)
            let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL) { _, _ in
                throw serverError
            }
            try server.start()
            defer { server.stop() }

            let proc = Process()
            proc.executableURL = cli
            proc.arguments = ["target", "up", "--id", "linux", "--platform", "linux", "--json"]
            proc.environment = try TestFaberEnvironment.isolated(
                root: dir,
                overrides: [
                    "FABER_CONTROL_MODE": "daemon",
                    "FABER_CONTROL_SOCK": paths.controlURL.path,
                    "FABER_DAEMON_DIR": dir.path,
                ]
            )
            let outPipe = Pipe()
            let errPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = errPipe
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return (proc.terminationStatus, obj)
        }

        let (invalidExit, invalidObj) = try runTargetUp(serverError: JSONRPCError.invalid("Invalid Linux preview recipe."))
        #expect(invalidExit == 2)
        #expect(invalidObj["ok"] as? Bool == false)
        let err = try #require(invalidObj["error"] as? [String: Any])
        #expect(err["code"] as? String == "INVALID_PARAMS")
        #expect((err["message"] as? String)?.contains("Invalid Linux preview recipe.") == true)

        let (zeroExit, zeroObj) = try runTargetUp(serverError: JSONRPCError(code: -32000, message: "Zero exit", data: .object(["exitCode": .integer(0)])))
        #expect(zeroExit == 1)
        #expect(zeroObj["ok"] as? Bool == false)
        #expect(zeroObj["exitCode"] as? Int == 1)
    }

    @Test("faber target up forwards bare_metal_ssh Linux custom manifest with default and explicit device overrides")
    func targetUpForwardsBareMetalLinuxRequests() throws {
        let cli = try currentBuildCLI()
        let dir = URL(fileURLWithPath: "/tmp/fb-bmcli-\(String(UUID().uuidString.prefix(8)).lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let machinesURL = dir.appendingPathComponent("machines.json")
        let machinesJSON = """
        {"schemaVersion":1,"machines":[{"id":"bm","name":"bm","kind":"lan_ssh","platforms":["linux"],"host":"bm.example","transport":"ssh","linuxRemoteKind":"bare_metal_ssh","enabled":true}],"platforms":{"linux":{"activeMode":"lan_ssh","selectedMachineId":"bm"}}}
        """
        try Data(machinesJSON.utf8).write(to: machinesURL)
        let manifestURL = dir.appendingPathComponent("faber.yaml")
        try """
        version: 1
        project: {id: custom, name: Custom}
        routes: {}
        targets:
          linux:
            platform: linux
            desktop: gnome
            app: target/release/custom
            sourcePaths: [src]
            build: {on: target, argv: [cargo, build], timeoutMs: 300000}
        """.write(to: manifestURL, atomically: true, encoding: .utf8)

        let captured = Mutex<[[String: JSONValue]]>([])
        let paths = DaemonPaths(rootURL: dir)
        let server = DaemonServer(controlURL: paths.controlURL, mediaURL: paths.mediaURL) { method, params in
            if method == "session.start", case .object(let dict) = params {
                captured.withLock { $0.append(dict) }
                return .object(["ok": .bool(true), "session": .string("linux-ssh-test")])
            }
            throw JSONRPCError.invalid("Unexpected method \(method)")
        }
        try server.start()
        defer { server.stop() }

        func runUp(extra: [String]) throws -> Int32 {
            let proc = Process()
            proc.executableURL = cli
            proc.arguments = ["target", "up", "--id", "linux", "--platform", "linux", "--manifest", manifestURL.path, "--json"] + extra
            proc.environment = try TestFaberEnvironment.isolated(
                root: dir,
                overrides: [
                    "FABER_CONTROL_MODE": "daemon",
                    "FABER_CONTROL_SOCK": paths.controlURL.path,
                    "FABER_DAEMON_DIR": dir.path,
                    "FABER_MACHINES_CONFIG_PATH": machinesURL.path,
                ]
            )
            proc.standardOutput = Pipe()
            proc.standardError = Pipe()
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        }

        #expect(try runUp(extra: []) == 0)
        #expect(try runUp(extra: ["--device", "override.example"]) == 0)
        let reqs = captured.withLock { $0 }
        #expect(reqs.count == 2)
        #expect(reqs[0]["platform"] == .string("linux"))
        #expect(reqs[0]["manifestPath"] == .string(manifestURL.path))
        #expect(reqs[1]["device"] == .string("override.example"))
    }
}
