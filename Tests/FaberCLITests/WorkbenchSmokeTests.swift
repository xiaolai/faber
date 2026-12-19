import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

struct WorkbenchSmokeTests {
    @Test func sharedCommand() throws {
        let request = try CLIParser.parseTarget(["smoke", "--id", "web", "--manifest", "faber.yaml", "--json"])
        #expect(request == .target(.smoke(id: "web", manifest: "faber.yaml")))
        #expect(try MCPServer.buildTargetCommand(["op": "smoke", "id": "web", "manifest": "faber.yaml"]) == request)
        #expect(throws: (any Error).self) { try MCPServer.buildTargetCommand(["op": "smoke", "manifest": "faber.yaml"]) }
        #expect(throws: (any Error).self) { try CLIParser.parseTarget(["smoke", "--id", "web"]) }
    }

    private struct Preview: SmokePreview {
        let fault: String
        func close() throws {
            if fault == "reset" { throw POSIXError(.ECONNRESET) }
        }
        func frame(epoch: UInt64) throws -> MediaFrame {
            let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")!
            let header = try MediaFrameHeader(codec: .png, captureKind: .settledStill,
                sessionHash: MediaFrameHeader.sessionHash("owned"), generation: fault == "stale" ? 1 : epoch,
                seq: epoch, ptsNs: epoch, width: 1, height: 1, payloadLen: UInt32(png.count))
            return MediaFrame(header: header, payload: fault == "invalid" ? Data() : png)
        }
    }

    @Test(arguments: ["pass", "caseReplay", "malformedFrame", "digest", "wrongDigest", "pathOnly", "duplicate", "wrongPath", "busy", "reuse", "subscribe", "stale", "invalid", "reset", "route", "sampled", "inspect", "audit", "hitArea", "stop"])
    func fullLoop(_ fault: String) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".yaml")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.manifest.write(to: url, atomically: true, encoding: .utf8)
        let shared = try WorkbenchRequests(manifest: FaberManifest.parse(yaml: Self.manifest),
                                           id: "web", path: url.standardizedFileURL.path)
        var epoch: UInt64 = 1
        var stopped: [String] = []
        var routes: [String] = []
        let smoke = WorkbenchSmoke(rpc: { method, params, timeout in
            let fields = try params.decode([String: JSONValue].self)
            switch method {
            case "session.list":
                return .object(["sessions": .array([.object([
                    "targetId": .string(fault == "busy" ? "web" : "other"), "session": .string("existing")
                ])])])
            case "session.start":
                #expect(params == shared.start.params)
                #expect(timeout == shared.start.timeout)
                #expect(fields["baseURL"] == .string("http://fixture.test"))
                return .object(["session": .string(fault == "reuse" ? "existing" : "owned"),
                                "targetId": .string("web"), "platform": .string("web"),
                                "status": .string("running"), "epoch": .unsigned(epoch)])
            case "target.set":
                let route = try #require(fields["routeId"]).decode(String.self)
                let expected = try shared.change(session: "owned", route: route)
                #expect(params == expected.params)
                #expect(timeout == expected.timeout)
                #expect(fields["scope"] == .string("single"))
                #expect(fields["theme"] == .string("light"))
                #expect(fields["fixture"] == .string("typical"))
                #expect(fields["contrast"] == .string("normal"))
                #expect(fields["locale"] == .string("en-US"))
                #expect(try fields["textScale"]?.decode(Double.self) == 1)
                routes.append(route)
                epoch += 1
                if fault == "route" && epoch == 2 { throw JSONRPCError(code: -32602, message: "undeclared route") }
                return .object(["resultsBySession": .object(["owned": .object([
                    "epoch": .unsigned(epoch), "status": .string(fault == "sampled" ? "sampled" : "settled"),
                    "frameSha256": .string(String(repeating: fault == "malformedFrame" ? "z" : (fault == "duplicate" || epoch == 2 ? "a" : (fault == "caseReplay" ? "A" : "b")), count: 64))
                ])])])
            case "inspect":
                let request = try params.decode(InspectRequest.self)
                #expect(request.epoch == epoch)
                #expect(request.includeURLDigest == true)
                let path = fault == "wrongPath" || epoch < 3 ? "/" : "/settings?tab=profile"
                let fullURL = "http://fixture.test" + path
                let digest: String? = switch fault {
                case "digest": WebDriver.urlDigest(fullURL)
                case "wrongDigest": WebDriver.urlDigest(fullURL + "&extra=1")
                default: nil
                }
                let frame = try InspectFrame(clean: InspectImage(image: "test.png", px: [1, 1]), unit: .csspx,
                                             toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
                return try JSONValue(encoding: InspectObservation(session: "owned", epoch: fault == "inspect" ? 0 : epoch,
                    snapshot: "snapshot-\(epoch)", revision: 1, platform: .web,
                    routeObserved: fault == "digest" || fault == "pathOnly" ? String(path.prefix { $0 != "?" }) : fullURL,
                    observedURLSHA256: digest,
                    frame: frame, nodes: [],
                    consistency: .instrumented, settle: .stable))
            case "audit.run":
                #expect(fields["snapshot"] == .string("snapshot-\(epoch)"))
                #expect(fields["live"] == .bool(true))
                let findings = try fault == "hitArea" ? [AuditFinding(ruleId: "web.target.hit-area",
                    tier: .runtime, severity: .error, confidence: .measured, message: "Too small", ref: "@e21")] : []
                return try JSONValue(encoding: AuditReceipt(platform: .web, findings: findings, skipReason: fault == "audit" ? "missing" : nil))
            case "session.stop":
                stopped.append(try #require(fields["session"]).decode(String.self))
                return .object(["ok": .bool(fault != "stop")])
            default: throw POSIXError(.EINVAL)
            }
        }, subscribe: { session in
            #expect(session == "owned")
            if fault == "subscribe" { throw JSONRPCError(code: -32000, message: "No fresh mobile video frame") }
            return Preview(fault: fault)
        })
        let output = try smoke.output(id: "web", path: url.path)
        let report = try JSONDecoder().decode(WorkbenchSmoke.Report.self, from: Data(output.stdout.utf8))
        #expect(report.ok == (fault == "pass" || fault == "digest"), "\(output.stdout)")
        #expect((output.exitCode == 0) == report.ok)
        if report.ok {
            #expect(report.steps.compactMap(\.nextAction) == Array(repeating: ["capture", "inspect", "pin"], count: 3).flatMap { $0 })
        }
        if fault == "subscribe" {
            #expect(report.steps.contains { $0.method == "inspect" && !$0.ok && $0.detail.hasPrefix("Out-of-order") })
        }
        #expect(MCPTransport.toolResult(output)["isError"] as? Bool == !report.ok)
        if fault == "busy" || fault == "reuse" {
            #expect(stopped.isEmpty)
            #expect(routes.isEmpty)
        } else {
            #expect(stopped == ["owned"])
            #expect(routes == ["home", "settings"])
            #expect(report.steps.last?.method == "session.stop")
            if fault == "pass" {
                #expect(report.steps.filter { $0.method == "media.preview" }.count == 3)
                #expect(report.steps.filter { $0.method == "audit.run" }.count == 3)
            }
            if fault == "inspect" { #expect(!report.steps.contains { $0.method == "audit.run" }) }
            if fault == "duplicate" { #expect(report.steps.contains { $0.method == "route.frame" && !$0.ok }) }
            if ["wrongPath", "wrongDigest", "pathOnly"].contains(fault) { #expect(report.steps.contains { $0.method == "route.observed" && !$0.ok }) }
            if fault == "hitArea" { #expect(output.stdout.contains("web.target.hit-area @e21")) }
            if fault == "route" { #expect(output.stdout.contains("-32602 undeclared route")) }
        }
    }

    private static let manifest = """
    version: 1
    project:
      id: demo
      name: Demo
    targets:
      web:
        platform: web
        app: "http://fixture.test"
        viewport: [800, 600]
    routes:
      home:
        title: Home
        web:
          open: /
      settings:
        title: Settings
        web:
          open: "/settings?tab=profile"
    matrix:
      deskLight:
        target: web
        route: home
        theme: light
    """
}
