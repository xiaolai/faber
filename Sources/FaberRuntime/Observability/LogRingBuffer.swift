import FaberProtocol
import Foundation

/// Bounded per-session log. `seq` is monotonic. A slow reader learns how many
/// lines the ring evicted via `lost`, and a single response never exceeds 200 lines.
public struct LogRingBuffer: Sendable {
    public let capacity: Int
    private var lines: [InspectLogs.Line] = []
    private var nextSeq: UInt64 = 0
    private let redactor = SecretRedactor()

    public init(capacity: Int = 2_000) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { lines.count }
    public var newestSeq: UInt64 { nextSeq }

    /// A transport overflow precedes its retained tail. Keep the ring contiguous
    /// so the next page accounts for both the skipped lines and the old prefix.
    mutating func recordDropped(_ count: UInt64) {
        guard count > 0 else { return }
        lines.removeAll(keepingCapacity: true)
        nextSeq += count
    }

    public mutating func append(level: String, message: String) {
        nextSeq += 1
        if lines.count >= capacity {
            lines.removeFirst()
        }
        lines.append(InspectLogs.Line(seq: nextSeq, level: redactor.logField(level, maxBytes: 64), message: redactor.logField(message)))
    }

    /// Lines with `seq` in `(after, next]`. Evicted sequence numbers are `lost`.
    public func page(after: UInt64, limit: Int) throws -> InspectLogs {
        let capped = min(max(limit, 1), 200)
        let eligible = lines.filter { $0.seq > after }
        let page = Array(eligible.prefix(capped))
        let next = page.last?.seq ?? after
        let oldest = lines.first?.seq ?? (nextSeq == 0 ? 1 : nextSeq + 1)
        let lost: UInt64 = after < oldest ? oldest - after - 1 : 0
        return try InspectLogs(after: after, next: next, lost: lost, lines: page)
    }
}
