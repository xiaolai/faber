import FaberRust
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
        self.capacity = faber_log_capacity_v1(Int64(capacity))
    }

    public var count: Int { lines.count }
    public var newestSeq: UInt64 { nextSeq }

    /// A transport overflow precedes its retained tail. Keep the ring contiguous
    /// so the next page accounts for both the skipped lines and the old prefix.
    mutating func recordDropped(_ count: UInt64) {
        let plan = faber_log_effect_v1(nextSeq, lines.count, capacity, true, count)
        guard plan.effect == 3 else { return }
        lines.removeAll(keepingCapacity: true)
        nextSeq = plan.next
    }

    public mutating func append(level: String, message: String) {
        let plan = faber_log_effect_v1(nextSeq, lines.count, capacity, false, 0)
        guard plan.effect != 0 else { return }
        nextSeq = plan.next
        if plan.effect == 2 { lines.removeFirst() }
        lines.append(InspectLogs.Line(seq: nextSeq, level: redactor.logField(level, maxBytes: 64), message: redactor.logField(message)))
    }

    /// Lines with `seq` in `(after, next]`. Evicted sequence numbers are `lost`.
    public func page(after: UInt64, limit: Int) throws -> InspectLogs {
        let plan = faber_log_page_v1(nextSeq, lines.count, after, Int64(limit))
        return try InspectLogs(after: after, next: plan.next, lost: plan.lost,
                               lines: Array(lines.dropFirst(plan.offset).prefix(plan.count)))
    }
}
