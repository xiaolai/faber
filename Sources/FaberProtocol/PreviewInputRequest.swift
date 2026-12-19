import Foundation

/// Human input bound to the displayed guest surface. No element selectors,
/// implicit target selection, snapshot dependency, or automatic replay.
public struct PreviewInputRequest: Codable, Hashable, Sendable {
    public let session: String
    public let epoch: UInt64
    public let width, height: Int
    public let action: ActRequest.Action

    public init(session: String, epoch: UInt64, width: Int, height: Int, action: ActRequest.Action) throws {
        func inside(_ point: [Double]?) -> Bool {
            guard let point else { return false }
            return (0..<Double(width)).contains(point[0]) && (0..<Double(height)).contains(point[1])
        }
        guard !session.isEmpty, (1...65535).contains(width), (1...65535).contains(height),
              action.ref == nil, action.target == nil else { throw AgentContractError.invalid("Invalid preview surface") }
        let valid = switch action.op {
        case .tap: action.norm != nil
        case .scroll: action.norm != nil && action.delta?.allSatisfy { abs($0) <= 65535 } == true
        case .swipe: inside(action.xy) && inside(action.endXY) && (action.durationMs ?? 250) <= 5000
        case .type: action.xy == nil && action.norm == nil && (1...4096).contains(action.text?.utf8.count ?? 0)
        case .key: (1...64).contains(action.key?.utf8.count ?? 0)
        default: false
        }
        guard valid else { throw AgentContractError.invalid("Invalid preview input") }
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
