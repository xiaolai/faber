import FaberProtocol
import Foundation
import Testing

@Suite("Agent IO v1")
struct AgentContractTests {
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws {
        let data = try JSONEncoder().encode(value)
        #expect(try JSONDecoder().decode(T.self, from: data) == value)
        try validateSchema(data, named: "faber-agent-io.v1")
    }

    /// Mutate the wire object, bypassing Swift's validated initializers.
    private func reject<T: Codable>(_ value: T, change: (inout [String: Any]) -> Void) throws {
        let encoded = try JSONEncoder().encode(value)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        change(&object)
        let data = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: (any Error).self) { try JSONDecoder().decode(T.self, from: data) }
        try validateSchema(data, named: "faber-agent-io.v1", valid: false)
    }

    private func observation() throws -> InspectObservation {
        let bounds = try AgentRect(x: 10, y: 22.5, width: 18, height: 18)
        var node = InspectNode(
            ref: "@e1", role: "button", name: "", nativeId: "settings", bounds: bounds,
            hit: bounds, interactive: true, enabled: true
        )
        node.fgColor = "#777777"
        node.bgColor = "#999999"
        return try InspectObservation(
            session: "s1", epoch: 3, snapshot: "p7", revision: 9, platform: .web,
            frame: InspectFrame(
                clean: InspectImage(image: "frame.clean.png", px: [780, 1688]),
                som: InspectImage(image: "frame.som.png", px: [780, 1688]),
                unit: .csspx, toPx: [2, 0, 0, 2, 0, 0], captureKind: .settledStill
            ),
            nodes: [node], consistency: .instrumented, settle: .stable,
            viewport: AgentRect(x: 0, y: 0, width: 390, height: 844),
            logs: InspectLogs(after: 2, next: 5, lost: 2, lines: [.init(seq: 5, level: "error", message: "offline")])
        )
    }

    @Test func inspectFixturesAndBounds() throws {
        let request = try InspectRequest(
            session: "s1", epoch: 3, som: true, logs: .init(after: 2, limit: 200), timeoutMs: 5_000
        )
        try roundTrip(request)
        try reject(request) { $0["logs"] = ["limit": 201] }
        try reject(request) { $0["logs"] = ["limit": 20, "offset": 2] }
        let inspect = try observation()
        #expect(inspect.expiresInMs == 30_000)
        try roundTrip(inspect)
        #expect(inspect.isGradable)
        let unstable = try InspectObservation(
            session: "s1", epoch: 3, snapshot: "p8", revision: 10, platform: .web,
            frame: inspect.frame, nodes: [], consistency: .unstable, settle: .stable
        )
        #expect(!unstable.isGradable)
        #expect(throws: AgentContractError.self) {
            try InspectObservation(
                session: "s1", epoch: 3, snapshot: "p8", revision: 10, platform: .web,
                frame: inspect.frame, nodes: inspect.nodes + inspect.nodes, consistency: .instrumented, settle: .stable
            )
        }
        try reject(inspect) { object in
            var frame = object["frame"] as? [String: Any] ?? [:]
            frame["toPx"] = [1, 0, 0, 1]
            object["frame"] = frame
        }
        try reject(inspect) { $0["consistency"] = "bracketed" }
        try reject(inspect) { object in
            var nodes = object["nodes"] as? [[String: Any]] ?? []
            nodes[0]["ref"] = "@e0"
            object["nodes"] = nodes
        }
        try reject(inspect) { object in
            var nodes = object["nodes"] as? [[String: Any]] ?? []
            nodes[0]["parentRef"] = "@e0"
            object["nodes"] = nodes
        }
        try reject(inspect) { object in
            var nodes = object["nodes"] as? [[String: Any]] ?? []
            nodes[0]["hitBounds"] = nodes[0]["hit"]
            object["nodes"] = nodes
        }
        try reject(inspect) { object in
            let line = ["seq": 1, "level": "info", "message": "ok"] as [String: Any]
            object["logs"] = ["after": 0, "next": 201, "lost": 0, "lines": Array(repeating: line, count: 201)]
        }
        #expect(throws: (any Error).self) { try AgentRect(x: 0, y: 0, width: -1, height: 1) }
        #expect(throws: (any Error).self) { try InspectImage(image: "img", px: [0, 500]) }
        #expect(throws: (any Error).self) {
            try InspectLogs(after: 10, next: 11, lost: 0, lines: [.init(seq: 10, level: "info", message: "")])
        }
    }

    @Test func actionsAndReceipts() throws {
        let request = try ActRequest(
            session: "s1", epoch: 3, snapshot: "p7", actionId: "a1",
            action: .init(op: .tap, ref: "@e1"), expect: .init(route: "settings"),
            timeoutMs: 2_000, thenInspect: true
        )
        try roundTrip(request)
        try reject(request) { $0.removeValue(forKey: "snapshot") }
        try reject(request) { $0["timeoutMs"] = 0 }
        try reject(request) { $0["action"] = ["op": "tap", "norm": [-0.1, 1.1]] }
        try reject(request) { $0["action"] = ["op": "tap", "ref": "@e1", "target": "two"] }
        try reject(request) { $0["action"] = ["op": "tap", "ref": "@e1", "targte": "typo"] }
        try reject(request) { $0["action"] = ["op": "back", "xy": [10, 20]] }
        let receipt = try ActReceipt(
            session: "s1", epoch: 3, snapshot: "p7", actionId: "a1",
            dispatch: .sent, effect: .unverified, settle: .timeout
        )
        try roundTrip(receipt)
        try reject(receipt) { $0["effect"] = "unknown" }
        try reject(receipt) {
            $0["dispatch"] = "rejected"
            $0["effect"] = "verified"
        }
    }

    @Test func unsafeReplayPoliciesAreUnrepresentable() throws {
        let stale = AgentFailure(code: .staleRef, message: "expired", actionId: "a1")
        let unknown = AgentFailure(code: .outcomeUnknown, message: "disconnected", actionId: "a2")
        #expect(stale.retry == .inspect)
        #expect(unknown.retry == .never && unknown.dispatch == .unknown && unknown.effect == .unknown)
        try roundTrip(stale)
        try roundTrip(unknown)
        try reject(unknown) { $0["retry"] = "inspect" }
        try reject(unknown) { $0["dispatch"] = "sent" }
        try reject(stale) { $0["retry"] = "never" }
    }

    @Test func pinScopeAndConfirmation() throws {
        let pin = try PinRecord(
            pinId: "pin1", projectId: "demo", session: "s1", targetId: "webPhone", platform: .web,
            deviceClass: .phone, screenId: "inbox",
            scenario: .init(name: "populated", appearance: "dark", type: "default", locale: "en-US", viewport: [390, 844]),
            nx: 0.1, ny: 0.9, node: observation().nodes.first,
            measuredRuleIds: ["web.target.hit-area"], note: "Increase the hit area",
            nodeCrop: "node.png", contextCrop: "context.png", reproduce: "faber inspect --target webPhone"
        )
        try roundTrip(pin)
        try reject(pin) { $0["nx"] = 1.1 }
        try reject(pin) { $0["scope"] = "restyle everything" }
    }

    @Test func onlyMeasuredFailuresCanFailAnAudit() throws {
        let inferred = try AuditFinding(
            ruleId: "layout.clip", tier: .runtime, severity: .error, confidence: .inferred, message: "Check clipping"
        )
        let advisory = try AuditFinding(
            ruleId: "web.density", tier: .rubric, severity: .error, confidence: .advisory, message: "Tight spacing"
        )
        let measured = try AuditFinding(
            ruleId: "web.target.hit-area", tier: .runtime, severity: .error, confidence: .measured,
            message: "18 × 18 CSS px", ref: "@e1"
        )
        let passing = try AuditReceipt(platform: .web, findings: [inferred, advisory])
        let failing = try AuditReceipt(platform: .web, findings: [measured])
        let skipped = try AuditReceipt(platform: .web, findings: [], skipReason: "UNSETTLED")
        #expect(passing.exitCode == 0 && failing.exitCode == 1 && skipped.exitCode == 3)
        try roundTrip(passing)
        try roundTrip(failing)
        try roundTrip(skipped)
        let unavailable = try AuditReceipt(platform: .web, findings: [measured], skipReason: "offline")
        #expect(unavailable.status == .skipped && unavailable.exitCode == 3)
        try roundTrip(unavailable)
        try reject(passing) { $0["exitCode"] = 1 }
        try reject(skipped) { $0["skipReason"] = "" }
    }

    @Test func suppressionRequiresAnExplanation() throws {
        let finding = try AuditFinding(
            ruleId: "layout.clip", tier: .runtime, severity: .error, confidence: .measured,
            message: "Overflow", mutedReason: "Marquee intentionally clips text"
        )
        let muted = try AuditReceipt(platform: .web, findings: [finding])
        #expect(muted.exitCode == 0)
        try roundTrip(muted)
        try reject(muted) { object in
            var findings = object["findings"] as? [[String: Any]] ?? []
            findings[0]["mutedReason"] = "   "
            object["findings"] = findings
        }
    }
}
