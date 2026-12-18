#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Target lifecycle daemon RPCs (runtime.capabilities & target.provision)")
struct TargetLifecycleRPCTests {
    @Test("runtime.capabilities returns all platforms from SQLiteLedger without side effects")
    func runtimeCapabilitiesRPC() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-cap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))

        struct Envelope: Decodable {
            let capabilities: [String: DaemonRuntimeCapability]
        }

        let initial = try router.handle("runtime.capabilities", .object([:])).decode(Envelope.self)
        #expect(initial.capabilities.count == FaberPlatform.allCases.count)
        for platform in FaberPlatform.allCases {
            #expect(initial.capabilities[platform.rawValue]?.status == "UNKNOWN")
        }

        let verifiedMac = RuntimeCapability(
            platform: .macos,
            fingerprint: String(repeating: "a", count: 64),
            checkedAt: "2026-12-18T22:00:00Z",
            status: "VERIFIED",
            passed: ["clone", "boot", "screenCaptureKit"],
            quarantined: [],
            remediation: nil
        )
        let incompatibleAndroid = RuntimeCapability(
            platform: .android,
            fingerprint: String(repeating: "b", count: 64),
            checkedAt: "2026-12-18T22:01:00Z",
            status: "INCOMPATIBLE",
            passed: [],
            quarantined: ["scrcpy"],
            remediation: "Install scrcpy via faber target provision android."
        )
        try router.ledger.saveRuntimeCapability(verifiedMac)
        try router.ledger.saveRuntimeCapability(incompatibleAndroid)

        let updated = try router.handle("runtime.capabilities", .object([:])).decode(Envelope.self)
        #expect(updated.capabilities["macos"]?.status == "VERIFIED")
        #expect(updated.capabilities["macos"]?.checkedAt == "2026-12-18T22:00:00Z")
        #expect(updated.capabilities["macos"]?.quarantined.isEmpty == true)
        #expect(updated.capabilities["android"]?.status == "INCOMPATIBLE")
        #expect(updated.capabilities["android"]?.quarantined == ["scrcpy"])
        #expect(updated.capabilities["android"]?.remediation == "Install scrcpy via faber target provision android.")
        #expect(updated.capabilities["web"]?.status == "UNKNOWN")
    }

    @Test("target.provision dry-run returns a TargetProvisionReceipt and validates platform")
    func targetProvisionRPC() throws {
        let root = URL(fileURLWithPath: "/tmp/faber-prov-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))

        let receipt = try router.handle("target.provision", .object([
            "platform": .string("web"),
            "dryRun": .bool(true),
        ])).decode(TargetProvisionReceipt.self)

        #expect(receipt.ok == true)
        #expect(receipt.status == "planned")
        #expect(receipt.platform == "web")
        #expect(!receipt.steps.isEmpty)

        #expect(throws: JSONRPCError.self) {
            _ = try router.handle("target.provision", .object([
                "platform": .string("   "),
                "dryRun": .bool(true),
            ]))
        }
    }
}
#endif
