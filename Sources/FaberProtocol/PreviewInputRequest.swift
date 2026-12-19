import FaberRust
import Foundation

/// Human input bound to the displayed guest surface. No element selectors,
/// implicit target selection, snapshot dependency, or automatic replay.
public struct PreviewInputRequest: Codable, Hashable, Sendable {
    public let session: String
    public let epoch: UInt64
    public let width, height: Int
    public let action: ActRequest.Action

    public init(session: String, epoch: UInt64, width: Int, height: Int, action: ActRequest.Action) throws {
        let input = FaberSurfaceInput(
            session: !session.isEmpty, selector: action.ref != nil || action.target != nil,
            norm: action.norm != nil, xy: action.xy != nil, op: action.op.wireTag,
            width: Int64(width), height: Int64(height), duration: UInt64(action.durationMs ?? 0),
            text: action.text?.utf8.count ?? 0, key: action.key?.utf8.count ?? 0,
            x: action.xy?.first ?? .nan, y: action.xy?.last ?? .nan,
            end_x: action.endXY?.first ?? .nan, end_y: action.endXY?.last ?? .nan,
            dx: action.delta?.first ?? .nan, dy: action.delta?.last ?? .nan)
        switch faber_surface_input_v1(input) {
        case 0: break
        case 1: throw AgentContractError.invalid("Invalid preview surface")
        default: throw AgentContractError.invalid("Invalid preview input")
        }
        self.session = session
        self.epoch = epoch
        self.width = width
        self.height = height
        self.action = action
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.strictFields(CodingKeys.self)
        try self.init(session: c.decode(String.self, forKey: .session), epoch: c.decode(UInt64.self, forKey: .epoch),
                      width: c.decode(Int.self, forKey: .width), height: c.decode(Int.self, forKey: .height),
                      action: c.decode(ActRequest.Action.self, forKey: .action))
    }
}

package struct PreviewInputAck: Decodable {
    private let dispatched: Bool
    private let effect: String
    private let session: String?
    package let epoch, seq: UInt64?

    package func accepts(_ request: PreviewInputRequest) -> Bool {
        faber_preview_ack_v1(dispatched, effect == "unverified", session == nil || session == request.session,
                             epoch == nil || epoch == request.epoch)
    }
}
