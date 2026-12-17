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
