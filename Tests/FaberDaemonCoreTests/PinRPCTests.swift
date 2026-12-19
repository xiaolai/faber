#if !FABER_APP_STORE
import CoreGraphics
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Evidence-backed pins")
struct PinRPCTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func router() throws -> DaemonRouter {
        let paths = DaemonPaths(rootURL: root)
        return try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
    }

    private func capture(_ daemon: DaemonRouter, _ session: SQLiteLedger.Session, ref: String,
                         width: Double = 18, id: String = "save", route: String = "/home") throws -> InspectNode {
        let ctx = try #require(CGContext(data: nil, width: 400, height: 320, bitsPerComponent: 8, bytesPerRow: 1600,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 320))
        let png = try LayerNormalizer.pngData(from: #require(ctx.makeImage()))
        let frame = try InspectFrame(clean: .init(image: "already-removed.png", px: [400, 320]), unit: .csspx,
                                     toPx: [2, 0, 0, 2, 0, 0], captureKind: .settledStill)
        let rect = try AgentRect(x: 2, y: 2, width: width, height: width)
        let node = InspectNode(ref: "@e1", role: "button", name: "Save", nativeId: id,
                               bounds: rect, hit: rect, interactive: true, enabled: true)
        let observation = try InspectObservation(session: session.session, epoch: session.epoch, snapshot: ref,
            revision: 1, platform: .web, routeObserved: route, frame: frame, nodes: [node],
            consistency: .instrumented, settle: .stable)
        try daemon.ledger.saveSnapshot(observation, cleanSHA256: daemon.artifacts.put(png),
                                       treeSHA256: daemon.artifacts.put(JSONEncoder().encode(observation)))
        return node
    }

    private func add(_ session: SQLiteLedger.Session) throws -> [String: JSONValue] {
        let scenario = PinRecord.Scenario(name: "populated", appearance: "dark", type: "default",
                                          locale: "en-US", viewport: [200, 160])
        return ["op": .string("add"), "projectId": .string("project"), "session": .string(session.session),
                "platform": .string("web"), "targetId": .string(session.targetId), "deviceClass": .string("desktop"),
                "screenId": .string("home"), "scenario": try JSONValue(encoding: scenario),
                "nx": .number(0.05), "ny": .number(0.05)]
    }

    private func pin(_ daemon: DaemonRouter, _ fields: [String: JSONValue]) throws -> PinRecord {
        struct Reply: Decodable { let pin: PinRecord }
        return try daemon.handle("pins.op", .object(fields)).decode(Reply.self).pin
    }

    @Test func measuredPinUsesImmutableHiDPICropsAndRequiresExplicitResolution() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let session = try daemon.ledger.startSession(targetId: "webDesktop", platform: .web)
        let node = try capture(daemon, session, ref: "p1")
        var fields = try add(session)
        fields["op"] = .string("candidates")
        struct Choices: Decodable { let snapshot: String; let candidates: [InspectNode] }
        let options = try daemon.handle("pins.op", .object(fields)).decode(Choices.self)
        #expect(options.snapshot == "p1" && options.candidates == [node])
        fields["op"] = .string("add")
        fields["node"] = try JSONValue(encoding: node)
        fields["measuredRuleIds"] = .array([.string("web.target.hit-area")])
        let saved = try pin(daemon, fields)
        #expect(saved.node == node && saved.status == .open)
        let crop = try daemon.artifacts.read(#require(saved.beforeSha256))
        #expect(LayerNormalizer.rasterDimensions(from: crop) == CGSize(width: 36, height: 36))
        let context = try Data(contentsOf: URL(fileURLWithPath: saved.contextCrop))
        #expect(LayerNormalizer.rasterDimensions(from: context) == CGSize(width: 256, height: 256))

        let reopened = try router()
        let pinId = JSONValue.string(saved.pinId)
        func brief() throws -> String {
            struct Export: Decodable { let brief: String }
            return try reopened.handle("pins.op", .object(["op": .string("export"), "projectId": .string("project")]))
                .decode(Export.self).brief
        }
        #expect(try brief().contains("@e1"))
        let verify: [String: JSONValue] = ["op": .string("verify"), "pinId": pinId]
        _ = try capture(reopened, session, ref: "p2")
        #expect(try !brief().contains("@e1"))
        let failing = try pin(reopened, verify)
        #expect(failing.verifyState == .stillFailing)
        _ = try capture(reopened, session, ref: "p3", width: 30)
        let fixed = try pin(reopened, verify)
        #expect(fixed.verifyState == .cleared && fixed.status == .open)
        #expect(fixed.afterSha256 != nil && fixed.afterSha256 != fixed.beforeSha256)
        _ = try capture(reopened, session, ref: "p4", width: 30, id: "another-button")
        #expect(try pin(reopened, verify).verifyState == .needsALook)
        _ = try capture(reopened, session, ref: "p5", width: 30, route: "/other")
        #expect(try pin(reopened, verify).verifyState == .needsALook)
        _ = try capture(reopened, session, ref: "p6", width: 24)
        #expect(try pin(reopened, verify).verifyState == .cleared)
        let resolved = try pin(reopened, ["op": .string("resolve"), "pinId": pinId])
        #expect(resolved.status == .resolved && resolved.resolvedAt != nil)
        #expect(throws: JSONRPCError.self) { try pin(reopened, verify) }
    }

    @Test func invalidIdentityAndFabricatedRulesCannotCreatePins() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let session = try daemon.ledger.startSession(targetId: "webDesktop", platform: .web)
        let node = try capture(daemon, session, ref: "p1")
        var fields = try add(session)
        fields["node"] = try JSONValue(encoding: node)
        fields["targetId"] = .string("other")
        #expect(throws: JSONRPCError.self) { try pin(daemon, fields) }
        fields["targetId"] = .string(session.targetId)
        fields["measuredRuleIds"] = .array([.string("invented.rule")])
        #expect(throws: JSONRPCError.self) { try pin(daemon, fields) }
        fields["measuredRuleIds"] = nil
        fields["node"] = nil
        let area = try pin(daemon, fields)
        #expect(area.measuredRuleIds.isEmpty && area.node == nil)
        let listed = try daemon.handle("pins.op", .object(["op": .string("list"), "projectId": .string("other")]))
        #expect(listed == .object(["pins": .array([])]))
        let exported = try daemon.handle("pins.op", .object(["op": .string("export"), "pinId": .string(area.pinId),
                                                              "format": .string("agent-brief")]))
        guard case .object(let result) = exported, case .string(let brief) = result["brief"] else {
            Issue.record("Missing agent brief")
            return
        }
        #expect(brief.contains(area.scope) && brief.contains("human taste") && brief.contains(area.contextCrop))
    }

    @Test func daemonPinsExportJsonMarkdownAndForwardStateAndSha() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let session = try daemon.ledger.startSession(targetId: "webDesktop", platform: .web)
        _ = try capture(daemon, session, ref: "p1")
        let saved = try pin(daemon, try add(session))

        // P0-3: export supports json, markdown, and agent-brief without -32602
        for format in ["json", "markdown", "agent-brief"] {
            let exported = try daemon.handle("pins.op", .object(["op": .string("export"), "format": .string(format)]))
            guard case .object(let obj) = exported else {
                Issue.record("Expected object for export format \(format)")
                return
            }
            if format == "json" {
                #expect(obj["format"] == .string("json"))
                #expect(obj["pins"] != nil)
            } else if format == "markdown" {
                #expect(obj["format"] == .string("markdown"))
                if case .string(let text) = obj["text"] {
                    #expect(text.contains(saved.pinId))
                } else {
                    Issue.record("Expected markdown text")
                }
            } else {
                #expect(obj["brief"] != nil)
            }
        }

        // P0-4: verify forwards explicit --state and resolve forwards explicit --sha
        let verified = try pin(daemon, ["op": .string("verify"), "pinId": .string(saved.pinId), "state": .string("still-failing")])
        #expect(verified.verifyState == .stillFailing)

        let resolved = try pin(daemon, ["op": .string("resolve"), "pinId": .string(saved.pinId), "sha": .string("abc1234def")])
        #expect(resolved.status == .resolved)
        #expect(resolved.resolvedSha == "abc1234def")
    }
}
#endif
