import Foundation

public struct ConsoleOverlayRequest: Codable, Sendable, Hashable {
    public let session: String
    public let epoch: UInt64
    public let token: String?
    public let seq: UInt64?
    public let x: Double?
    public let y: Double?
    public let width: Double
    public let height: Double
    public let note: String?

    public init(session: String,
                epoch: UInt64,
                token: String? = nil,
                seq: UInt64? = nil,
                x: Double? = nil,
                y: Double? = nil,
                width: Double = 0,
                height: Double = 0,
                note: String? = nil) {
        self.session = session
        self.epoch = epoch
        self.token = token
        self.seq = seq
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.note = note
    }
}

public struct ConsoleAnnotation: Codable, Sendable, Hashable {
    public let id: String
    public let seq: UInt64
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let note: String
    public let digest: String
    public let token: String

    public init(id: String,
                seq: UInt64,
                x: Double,
                y: Double,
                width: Double,
                height: Double,
                note: String,
                digest: String,
                token: String) {
        self.id = id
        self.seq = seq
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.note = note
        self.digest = digest
        self.token = token
    }
}

public struct ConsoleOverlayState: Codable, Sendable, Hashable {
    public let session: String
    public let epoch: UInt64
    public let token: String?
    public let seq: UInt64?
    public let image: Data?
    public let width: Int
    public let height: Int
    public let notes: [ConsoleAnnotation]

    public init(session: String,
                epoch: UInt64,
                token: String? = nil,
                seq: UInt64? = nil,
                image: Data? = nil,
                width: Int = 0,
                height: Int = 0,
                notes: [ConsoleAnnotation] = []) {
        self.session = session
        self.epoch = epoch
        self.token = token
        self.seq = seq
        self.image = image
        self.width = width
        self.height = height
        self.notes = notes
    }
}


public enum ConsoleOperation: String, CaseIterable, Codable, Sendable {
    case activate = "overlay.activate"
    case status = "overlay.status"
    case dismiss = "overlay.dismiss"
    case create = "annotation.create"
    case history = "annotation.list"
    case replay = "annotation.replay"
}

extension ConsoleOverlayRequest {
    public init(from decoder: Decoder) throws {
        let fields = try decoder.strictFields(CodingKeys.self)
        try self.init(session: fields.decode(String.self, forKey: .session),
                      epoch: fields.decode(UInt64.self, forKey: .epoch),
                      token: fields.decodeIfPresent(String.self, forKey: .token),
                      seq: fields.decodeIfPresent(UInt64.self, forKey: .seq),
                      x: fields.decodeIfPresent(Double.self, forKey: .x),
                      y: fields.decodeIfPresent(Double.self, forKey: .y),
                      width: fields.decodeIfPresent(Double.self, forKey: .width) ?? 0,
                      height: fields.decodeIfPresent(Double.self, forKey: .height) ?? 0,
                      note: fields.decodeIfPresent(String.self, forKey: .note))
    }
}
