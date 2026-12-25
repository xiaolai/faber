import FaberProtocol
import Foundation
import Testing
@testable import FaberCLI

@Suite("CLI route and action fixes")
struct RouteAndActionCLIFixesTests {
    @Test("target set and app route accept --manifest")
    func targetSetAndAppRouteAcceptManifest() throws {
        let cmd = try CLIParser.parseTarget(["set", "--id", "ios", "--route", "vault", "--manifest", "/tmp/faber.yaml", "--json"])
        #expect(cmd == .target(.set(id: "ios", theme: nil, route: "vault", posture: nil, viewport: nil, manifest: "/tmp/faber.yaml", json: true)))

        let appCmd = try CLIParser.parseApp(["route", "--target", "ios", "--route", "vault", "--manifest", "/tmp/faber.yaml", "--json"])
        #expect(appCmd == .app(.run(op: "route", target: "ios", manifest: "/tmp/faber.yaml", route: "vault", url: nil, workspace: nil, lens: nil, json: true)))
    }

    @Test("target up preserves manifestPath even when --bundle-id is passed")
    func targetUpPreservesManifestWithBundleId() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("faber-target-up-\(UUID().uuidString).yaml")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let yaml = """
        version: 1
        project:
          id: demo
          name: Demo
        targets:
          ios:
            platform: ios
            app: com.example.app
        routes:
          home:
            title: Home
            ios: { open: "demo://home" }
        """
        try Data(yaml.utf8).write(to: tmp)
        let cmd = try CLIParser.parseTarget([
            "up", "--id", "ios", "--platform", "ios", "--bundle-id", "com.example.app",
            "--manifest", tmp.path, "--json",
        ])
        #expect(cmd == .target(.up(
            id: "ios", url: "com.example.app", width: 1920, height: 1080, platform: "ios",
            manifest: tmp.path, device: nil, posture: nil, bundleId: "com.example.app", json: true
        )))
    }

    @Test("actExitCode returns 0 only when --then-inspect returns a linked observation with verified effect")
    func actExitCodeAllowsVerifiedChangeOnTimeout() throws {
        let request = try ActRequest(
            session: "s1", epoch: 1, snapshot: "p1", actionId: "a1",
            action: .init(op: .tap, ref: "@e1"), timeoutMs: 5_000, thenInspect: true
        )
        let obs = try InspectObservation(
            session: "s1", epoch: 1, snapshot: "p2", revision: 2, platform: .android,
            routeObserved: "vault",
            frame: .init(clean: .init(image: "/tmp/a.png", px: [100, 100]), unit: .dp, toPx: [1, 0, 0, 1, 0, 0], captureKind: .sampledPreview),
            nodes: [], consistency: .instrumented, settle: .timeout
        )
        let verifiedWithObs = try ActReceipt(
            session: "s1", epoch: 1, snapshot: "p1", actionId: "a1",
            dispatch: .sent, effect: .verified, settle: .timeout, observation: obs
        )
        #expect(OrthogonalCommands.actExitCode(receipt: verifiedWithObs, request: request) == 0)

        let verifiedWithoutObs = try ActReceipt(
            session: "s1", epoch: 1, snapshot: "p1", actionId: "a1",
            dispatch: .sent, effect: .verified, settle: .timeout
        )
        #expect(OrthogonalCommands.actExitCode(receipt: verifiedWithoutObs, request: request) == 1)

        let webObs = try InspectObservation(
            session: "s1", epoch: 1, snapshot: "p2", revision: 2, platform: .web,
            routeObserved: "vault",
            frame: .init(clean: .init(image: "/tmp/a.png", px: [100, 100]), unit: .csspx, toPx: [1, 0, 0, 1, 0, 0], captureKind: .continuousVideo),
            nodes: [], consistency: .instrumented, settle: .timeout
        )
        let webTimeout = try ActReceipt(
            session: "s1", epoch: 1, snapshot: "p1", actionId: "a1",
            dispatch: .sent, effect: .verified, settle: .timeout, observation: webObs
        )
        #expect(OrthogonalCommands.actExitCode(receipt: webTimeout, request: request) == 1)

        let failedReceipt = try ActReceipt(
            session: "s1", epoch: 1, snapshot: "p1", actionId: "a1",
            dispatch: .sent, effect: .failed, settle: .stable, observation: obs
        )
        #expect(OrthogonalCommands.actExitCode(receipt: failedReceipt, request: request) == 1)
    }
}
