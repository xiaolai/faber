import FaberProtocol
import Foundation
import Testing

struct ControlIntegrationTests {
    @Test func actAndFailureUseStructuredRPCPayloads() throws {
        let act = try ActRequest(
            session: "s1", epoch: .max, snapshot: "p1", actionId: "a1",
            action: .init(op: .tap, ref: "@e2"), timeoutMs: 500
        )
        let request = JSONRPCMessage.request(id: .integer(1), method: "act", params: try JSONValue(encoding: act))
        let frame = try JSONRPCCodec.encode(request)
        guard case .request(.integer(1), "act", let params?) = try JSONRPCCodec.decode(frame) else {
            Issue.record("Expected an act request")
            return
        }
        #expect(try params.decode(ActRequest.self) == act)

        let failure = AgentFailure(code: .outcomeUnknown, message: "disconnected", actionId: act.actionId)
        let response = JSONRPCMessage.error(
            id: .integer(1),
            error: .init(code: -32000, message: failure.message, data: try JSONValue(encoding: failure))
        )
        guard case .error(.integer(1), let error) = try JSONRPCCodec.decode(JSONRPCCodec.encode(response)) else {
            Issue.record("Expected a JSON-RPC error")
            return
        }
        #expect(try error.data?.decode(AgentFailure.self) == failure)
    }

    @Test func transportDoesNotBypassAgentValidation() throws {
        let params: JSONValue = .object([
            "session": .string("s1"), "epoch": .integer(0), "snapshot": .string("p1"),
            "actionId": .string("a1"), "timeoutMs": .integer(500),
            "action": .object(["op": .string("tap"), "ref": .string("expired")]),
        ])
        #expect(throws: AgentContractError.self) { try params.decode(ActRequest.self) }
    }
}

@Test func actionOutcomeIsBoundToRequestAndSettlement() throws {
    let tap = try ActRequest.Action(op: .tap, norm: [0.4, 0.5])
    let request = try ActRequest(session: "s", epoch: 2, snapshot: "p", actionId: "a", action: tap, timeoutMs: 500)
    func outcome(_ effect: ActReceipt.Effect, _ settle: ActReceipt.Settle = .stable,
                 _ dispatch: ActReceipt.Dispatch = .sent, epoch: UInt64 = 2) throws -> ActReceipt.Outcome {
        try ActReceipt(session: "s", epoch: epoch, snapshot: "p", actionId: "a",
                       dispatch: dispatch, effect: effect, settle: settle).outcome(for: request)
    }
    #expect(try outcome(.verified) == .verified)
    #expect(try outcome(.unverified) == .unverified)
    #expect(try outcome(.unverified, .stable, .rejected) == .failed)
    #expect(try outcome(.failed) == .failed)
    #expect(try outcome(.verified, .timeout) == .failed)
    #expect(try outcome(.verified, epoch: 3) == .failed)

    let preview = try PreviewInputRequest(session: "s", epoch: 2, width: 80, height: 40, action: tap)
    func accepted(_ session: String, _ epoch: UInt64, effect: String = "unverified") throws -> Bool {
        try JSONValue.object(["dispatched": .bool(true), "effect": .string(effect), "session": .string(session),
                              "epoch": .unsigned(epoch)]).decode(PreviewInputAck.self).accepts(preview)
    }
    #expect(try accepted("s", 2))
    #expect(try !accepted("x", 2))
    #expect(try !accepted("s", 1))
    #expect(try !accepted("s", 2, effect: "verified"))
}
