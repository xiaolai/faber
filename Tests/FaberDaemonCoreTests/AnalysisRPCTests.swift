#if !FABER_APP_STORE
import CoreGraphics
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Daemon analysis RPCs")
struct AnalysisRPCTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private func router() throws -> DaemonRouter {
        let paths = DaemonPaths(rootURL: root)
        return try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
    }

    private func png(_ name: String, shade: CGFloat = 1) throws -> URL {
        let ctx = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: shade, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        let file = root.appendingPathComponent(name)
        try LayerNormalizer.pngData(from: #require(ctx.makeImage())).write(to: file)
        return file
    }

    @Test func maskedDiffFailsAndMinSsimIsApplied() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let before = try png("before.png")
        let after = try png("after.png", shade: 0)
        let heatmap = root.appendingPathComponent("heat.png")
        var fields: [String: JSONValue] = [
            "beforePath": .string(before.path), "afterPath": .string(after.path),
            "threshold": .integer(1), "minSsim": .number(0.99), "heatmapOut": .string(heatmap.path),
            "ignoreRegions": try JSONValue(encoding: [IgnoreRegion(x: 0, y: 0, width: 32, height: 32)])
        ]
        do {
            _ = try daemon.handle("diff.run", .object(fields))
            Issue.record("Fully masked diff produced a receipt")
        } catch let error as JSONRPCError {
            #expect(error.code == -32602)
            #expect(error.message == VisualDiffError.fullyMaskedImage.localizedDescription)
        }
        #expect(!FileManager.default.fileExists(atPath: heatmap.path))
        fields["allowSparseCoverage"] = .bool(true)
        #expect(throws: JSONRPCError.self) { try daemon.handle("diff.run", .object(fields)) }
        fields["ignoreRegions"] = try JSONValue(encoding: [IgnoreRegion(x: 0, y: 0, width: 31, height: 32)])
        let sparse = try daemon.handle("diff.run", .object(fields)).decode(VisualDiffReceipt.self)
        #expect(!sparse.passed)
        fields["allowSparseCoverage"] = nil
        #expect(throws: JSONRPCError.self) { try daemon.handle("diff.run", .object(fields)) }
        fields["ignoreRegions"] = nil
        let receipt = try daemon.handle("diff.run", .object(fields)).decode(VisualDiffReceipt.self)
        #expect(!receipt.passed)
        #expect(receipt.ssimThreshold == 0.99)
        #expect(receipt.threshold == 1)
        #expect(FileManager.default.fileExists(atPath: heatmap.path))
    }

    @Test func baselineSaveListCheck() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        var fields: [String: JSONValue] = [
            "op": .string("save"), "imagePath": .string(try png("capture.png").path),
            "platform": .string("web"), "name": .string("inbox")
        ]
        let saved = try daemon.handle("baseline.op", .object(fields)).decode(BaselineSaveReceipt.self)
        #expect(saved.baseline.id == "web/inbox/light/default")
        let listed = try daemon.handle("baseline.op", .object(["op": .string("list")])).decode(BaselineListReceipt.self)
        #expect(listed.baselines == [saved.baseline])
        fields["op"] = .string("check")
        let checked = try daemon.handle("baseline.op", .object(fields)).decode(BaselineCheckReceipt.self)
        #expect(checked.passed)
        fields["imagePath"] = .string(try png("other.png", shade: 0).path)
        let failed = try daemon.handle("baseline.op", .object(fields)).decode(BaselineCheckReceipt.self)
        #expect(!failed.passed)
    }

    @Test func guidelineLookupIncludesAliasAndCrosswalk() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let rule = try daemon.handle("hig.query", .object(["op": .string("rule"), "id": .string("CLIP-001")]))
        guard case .object(let item) = rule else { throw POSIXError(.EPROTO) }
        #expect(item["id"] == .string("layout.clip"))
        let pattern = "action-buttons-and-hit-targets"
        let row = try daemon.handle("hig.query", .object(["op": .string("crosswalk"), "pattern": .string(pattern)]))
        guard case .object(let crosswalk) = row else { throw POSIXError(.EPROTO) }
        #expect(crosswalk["id"] == .string(pattern))
        let search = try daemon.handle("hig.query", .object([
            "op": .string("search"), "query": .string("hit-area"), "platform": .string("web")
        ]))
        guard case .object(let response) = search, case .array(let rules) = response["rules"] else {
            throw POSIXError(.EPROTO)
        }
        #expect(!rules.isEmpty)
    }

    @Test func auditUsesOnlyVerifiedCurrentSessionArtifacts() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let manifest = root.appendingPathComponent("faber.yaml")
        let session = try daemon.ledger.startSession(targetId: "webDesktop", platform: .web, manifestPath: manifest.path)
        let capture = try png("clean.png")
        let frame = try InspectFrame(clean: InspectImage(image: capture.path, px: [32, 32]), unit: .csspx,
                                     toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
        let bounds = try AgentRect(x: 0, y: 0, width: 18, height: 18)
        let node = InspectNode(ref: "@e1", role: "button", name: "", bounds: bounds, hit: bounds,
                               interactive: true, enabled: true)
        let observed = try InspectObservation(session: session.session, epoch: session.epoch, snapshot: "p1",
                                              revision: 1, platform: .web, frame: frame, nodes: [node],
                                              consistency: .instrumented, settle: .stable)
        let clean = try daemon.artifacts.put(Data(contentsOf: capture))
        let tree = try daemon.artifacts.put(JSONEncoder().encode(observed))
        try daemon.ledger.saveSnapshot(observed, cleanSHA256: clean, treeSHA256: tree)
        #expect(try daemon.ledger.snapshotCleanSHA256(session: session.session, snapshot: "p1") == clean)
        try FileManager.default.removeItem(at: capture)
        var fields: [String: JSONValue] = [
            "live": .bool(true), "session": .string(session.session), "snapshot": .string("p1")
        ]
        let audit = try daemon.handle("audit.run", .object(fields)).decode(AuditReceipt.self)
        #expect(audit.exitCode == 1)
        #expect(audit.findings.contains { $0.ruleId == "web.target.hit-area" && $0.ref == "@e1" })
        let review = try daemon.handle("audit.run", .object([
            "rubric": .bool(true), "session": .string(session.session), "strict": .bool(true)
        ])).decode(AuditReceipt.self)
        #expect(review.exitCode == 0 && !review.findings.isEmpty)
        #expect(review.findings.allSatisfy { $0.confidence == .advisory && $0.bounds == bounds })
        guard case .object(let shelf) = review.rubric, case .array(let screens) = shelf["screens"],
              case .object(let screen) = screens.first else {
            Issue.record("Missing screenshot evidence")
            return
        }
        #expect(screens.count == 1 && screen["sha256"] == .string(clean))
        // A live-only run still belongs to the session's project. Missing
        // project era evidence must not fall back to the current Web rules.
        try "version: 1\nproject: {id: demo, name: Demo}\ntargets:\n  webDesktop: {platform: web}\n"
            .write(to: manifest, atomically: true, encoding: .utf8)
        let missingEra = try daemon.handle("audit.run", .object(fields)).decode(AuditReceipt.self)
        #expect(missingEra.exitCode == 3 && missingEra.findings.isEmpty)
        fields["platform"] = .string("ios")
        #expect(throws: JSONRPCError.self) { try daemon.handle("audit.run", .object(fields)) }
        fields["platform"] = nil
        let unstable = try InspectObservation(session: session.session, epoch: session.epoch, snapshot: "p2",
                                              revision: 2, platform: .web, frame: frame, nodes: [],
                                              consistency: .unstable, settle: .timeout)
        let unstableTree = try daemon.artifacts.put(JSONEncoder().encode(unstable))
        try daemon.ledger.saveSnapshot(unstable, cleanSHA256: clean, treeSHA256: unstableTree)
        fields["snapshot"] = nil
        let skipped = try daemon.handle("audit.run", .object(fields)).decode(AuditReceipt.self)
        #expect(skipped.status == .skipped && skipped.exitCode == 3)
        fields["snapshot"] = .string("p1")
        try FileManager.default.removeItem(at: daemon.artifacts.url(for: clean))
        #expect(throws: JSONRPCError.self) { try daemon.handle("audit.run", .object(fields)) }
        _ = try daemon.ledger.advanceEpoch(session.session)
        #expect(throws: JSONRPCError.self) { try daemon.handle("audit.run", .object(fields)) }
    }

    @Test func staticAuditSurfacesMeasuredWebFindings() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let html = root.appendingPathComponent("index.html")
        try #"<div onClick="go()">Open</div>"#.write(to: html, atomically: true, encoding: .utf8)
        let result = try daemon.handle("audit.run", .object([
            "static": .bool(true), "targetPath": .string(html.path), "platform": .string("web")
        ])).decode(AuditReceipt.self)
        #expect(result.exitCode == 1)
        let finding = try #require(result.findings.first { $0.ruleId == "web.a11y.div-click" })
        #expect(finding.path == "index.html")
        #expect(finding.line == 1)
        #expect(finding.snippet?.contains("onClick") == true)
    }
}
#endif
