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
                         width: Double = 18, id: String = "save", route: String? = "/home",
                         mode: String? = nil, unit: InspectFrame.Unit = .csspx,
                         hit: Bool = true, inline: Bool = false, duplicate: Bool = false,
                         label: String = "Save", markerText: String? = nil) throws -> InspectNode {
        let ctx = try #require(CGContext(data: nil, width: 400, height: 320, bitsPerComponent: 8, bytesPerRow: 1600,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 320))
        let png = try LayerNormalizer.pngData(from: #require(ctx.makeImage()))
        let frame = try InspectFrame(clean: .init(image: "already-removed.png", px: [400, 320]), unit: unit,
                                     toPx: [2, 0, 0, 2, 0, 0], captureKind: .settledStill)
        let rect = try AgentRect(x: 2, y: 2, width: width, height: width)
        var node = InspectNode(ref: "@e1", role: "button", name: label, nativeId: id,
                               bounds: rect, hit: hit ? rect : nil, interactive: true, enabled: true)
        node.isInline = inline
        node.visible = true
        var nodes = [node]
        if let mode {
            var marker = InspectNode(ref: "@e2", role: "text", name: mode, nativeId: "faber.inputMode",
                bounds: try AgentRect(x: 150, y: 90, width: 12, height: 10), interactive: false, enabled: true)
            marker.text = markerText
            marker.visible = true
            nodes.append(marker)
        }
        if duplicate {
            nodes.append(InspectNode(ref: "@e3", role: "button", name: "Other", nativeId: id,
                bounds: rect, hit: rect, interactive: true, enabled: true))
        }
        let observation = try InspectObservation(session: session.session, epoch: session.epoch, snapshot: ref,
            revision: 1, platform: session.platform, routeObserved: route, frame: frame, nodes: nodes,
            consistency: .instrumented, settle: .stable)
        if mode == "touch" || mode == "pointer" {
            guard case .object(var forged) = try JSONValue(encoding: observation) else {
                throw AgentContractError.invalid("Malformed fixture")
            }
            forged["inputMode"] = .string(mode == "touch" ? "pointer" : "touch")
            #expect(throws: AgentContractError.self) { try JSONValue.object(forged).decode(InspectObservation.self) }
        }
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

    @Test func windowsMarkerAgreementAndLegacyJSON() throws {
        let rect = try AgentRect(x: 0, y: 0, width: 10, height: 10)
        let frame = try InspectFrame(clean: .init(image: "frame.png", px: [400, 320]), unit: .dip,
                                     toPx: [2, 0, 0, 2, 0, 0], captureKind: .settledStill)
        let cases: [(String, String?, InspectObservation.InputMode?)] = [
            ("touch", "", .touch), ("", "pointer", .pointer), ("pointer", nil, .pointer),
            ("touch", "touch", .touch), ("touch", "pointer", nil), ("pointer", "touch", nil),
            ("other", "touch", nil), ("touch", "other", nil), ("", "", nil)
        ]
        for (name, text, expected) in cases {
            var marker = InspectNode(ref: "@e1", role: "text", name: name, nativeId: "faber.inputMode",
                                     bounds: rect, interactive: false, enabled: true)
            marker.visible = true
            marker.text = text
            let observation = try InspectObservation(session: "session", epoch: 1, snapshot: "snap", revision: 1,
                platform: .windows, frame: frame, nodes: [marker], consistency: .instrumented, settle: .stable)
            #expect(observation.inputMode == expected)
            guard case .object(var legacy) = try JSONValue(encoding: observation) else {
                throw AgentContractError.invalid("Malformed fixture")
            }
            legacy.removeValue(forKey: "inputMode")
            let decoded = try? JSONValue.object(legacy).decode(InspectObservation.self)
            #expect(decoded == observation)
            legacy["inputMode"] = .null
            #expect(throws: AgentContractError.self) { try JSONValue.object(legacy).decode(InspectObservation.self) }
        }
    }

    @Test func mixedWindowsPinPreservesIndependentFailures() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let daemon = try router()
        let session = try daemon.ledger.startSession(targetId: "windows", platform: .windows)
        let node = try capture(daemon, session, ref: "m1", mode: "touch", unit: .dip, label: "")
        var fields = try add(session)
        fields["platform"] = .string("windows")
        fields["node"] = try JSONValue(encoding: node)
        fields["measuredRuleIds"] = .array([.string("windows.target.hit-area"), .string("windows.a11y.name")])
        let saved = try pin(daemon, fields)
        let verify: [String: JSONValue] = ["op": .string("verify"), "pinId": .string(saved.pinId)]
        let tree = try #require(daemon.ledger.snapshotHashes(session: session.session, snapshot: "m1")?.tree)
        let source = try JSONDecoder().decode(InspectObservation.self, from: daemon.artifacts.read(tree))
        for (rule, expected) in [("windows.a11y.name", PinRecord.Verification.stillFailing),
                                 ("windows.target.hit-area", .needsALook)] {
            let finding = try AuditFinding(ruleId: rule, tier: .runtime, severity: .error, confidence: .measured,
                                           message: "Measured", ref: node.ref)
            let audit = try AuditReceipt(platform: .windows, findings: [finding])
            #expect(saved.cachedVerdict(observation: source, audit: audit) == expected)
        }
        let cases: [(String?, String?, String, Double, PinRecord.Verification)] = [
            (nil, nil, "", 50, .stillFailing), ("pointer", nil, "", 50, .stillFailing),
            (nil, nil, "Save", 18, .needsALook), ("touch", "pointer", "Save", 50, .needsALook),
            ("touch", "", "Save", 35, .stillFailing), ("touch", "", "Save", 40, .cleared)
        ]
        for (i, value) in cases.enumerated() {
            let (mode, text, label, width, expected) = value
            _ = try capture(daemon, session, ref: "m\(i + 2)", width: width, mode: mode, unit: .dip,
                            label: label, markerText: text)
            #expect(try pin(daemon, verify).verifyState == expected, "case \(i)")
        }
    }

    @Test(arguments: ["pointer", "touch"])
    func windowsMeasuredPinRequiresComparableDIPAndObservedProfile(_ mode: String) throws {
        let suite = PinRPCTests()
        defer { try? FileManager.default.removeItem(at: suite.root) }
        let daemon = try suite.router()
        let session = try daemon.ledger.startSession(targetId: "windows", platform: .windows)
        let floor: Double = mode == "touch" ? 40 : 28
        let node = try suite.capture(daemon, session, ref: "w1", width: floor - 1, mode: mode, unit: .dip)
        var fields = try suite.add(session)
        fields["platform"] = .string("windows")
        fields["node"] = try JSONValue(encoding: node)
        fields["measuredRuleIds"] = .array([.string("windows.target.hit-area")])
        let saved = try suite.pin(daemon, fields)
        let reopened = try suite.router()
        let verify: [String: JSONValue] = ["op": .string("verify"), "pinId": .string(saved.pinId)]
        func check(_ ref: String, _ expected: PinRecord.Verification, width: Double,
                   profile: String?, unit: InspectFrame.Unit = .dip, route: String? = "/home",
                   hit: Bool = true, inline: Bool = false, duplicate: Bool = false) throws {
            _ = try suite.capture(reopened, session, ref: ref, width: width, route: route, mode: profile,
                                  unit: unit, hit: hit, inline: inline, duplicate: duplicate)
            let result = try suite.pin(reopened, verify)
            #expect(result.verifyState == expected, "snapshot \(ref)")
            #expect(result.beforeSha256 == saved.beforeSha256 && result.status == .open)
        }
        try check("w2", .stillFailing, width: floor - 1, profile: mode)
        try check("w3", .cleared, width: floor, profile: mode)
        try check("w4", .needsALook, width: 50, profile: nil)
        try check("w5", .needsALook, width: 50, profile: mode == "touch" ? "pointer" : "touch")
        try check("w6", .needsALook, width: 50, profile: mode, unit: .dp)
        try check("w7", .needsALook, width: 50, profile: mode, route: nil)
        try check("w8", .needsALook, width: 50, profile: mode, hit: false)
        try check("w9", .needsALook, width: 50, profile: mode, inline: true)
        try check("w10", .needsALook, width: 50, profile: mode, duplicate: true)
        try check("w11", .needsALook, width: 20, profile: nil)
        try check("w12", .needsALook, width: 50, profile: "unknown")
        try check("w13", .needsALook, width: 50, profile: mode, route: "/other")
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
