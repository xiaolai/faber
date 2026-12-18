#if !FABER_APP_STORE
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

@Suite("CLI doctor --cached and daemon target provision parity")
struct TargetLifecycleCLITests {
    @Test("CLIParser parses doctor --cached --platform --json")
    func parseDoctorCached() throws {
        let cmd = try CLIParser.parse(["doctor", "--cached", "--platform", "macos", "--json"])
        guard case .doctor(let platform, let deep, let fix, let cached, let json) = cmd else {
            Issue.record("Expected .doctor command")
            return
        }
        #expect(platform == .macos)
        #expect(deep == false)
        #expect(fix == false)
        #expect(cached == true)
        #expect(json == true)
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
}
#endif
