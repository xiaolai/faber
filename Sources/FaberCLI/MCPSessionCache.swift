import FaberProtocol
import Foundation

/// Thread-safe target→session cache for long-lived `faber mcp` processes.
/// Avoids issuing a redundant `session.list` RPC before every `faber_act` / `faber_inspect`.
final class MCPSessionCache: @unchecked Sendable {
    static let shared = MCPSessionCache()

    private struct Entry: Sendable {
        let summary: DaemonSessionSummary
        let expiresAt: ContinuousClock.Instant
    }

    private let lock = NSLock()
    private var enabled = false
    private var entries: [String: Entry] = [:]
    private let defaultTTL: Duration

    init(defaultTTL: Duration = .seconds(2)) {
        self.defaultTTL = defaultTTL
    }

    func setEnabled(_ value: Bool) {
        lock.withLock {
            enabled = value
            if !value { entries.removeAll() }
        }
    }

    var isEnabled: Bool {
        lock.withLock { enabled }
    }

    func get(targetOrSession: String) -> DaemonSessionSummary? {
        let now = ContinuousClock.now
        return lock.withLock {
            guard enabled, let entry = entries[targetOrSession] else { return nil }
            guard now < entry.expiresAt else {
                entries.removeValue(forKey: targetOrSession)
                return nil
            }
            return entry.summary
        }
    }

    func store(_ summary: DaemonSessionSummary, key: String? = nil, ttl: Duration? = nil) {
        let expiry = ContinuousClock.now.advanced(by: ttl ?? defaultTTL)
        let entry = Entry(summary: summary, expiresAt: expiry)
        lock.withLock {
            guard enabled else { return }
            entries[summary.session] = entry
            entries[summary.targetId] = entry
            if let key, !key.isEmpty { entries[key] = entry }
        }
    }

    func invalidate(targetOrSession: String) {
        lock.withLock {
            let removed = entries.removeValue(forKey: targetOrSession)
            let sessionToClear = removed?.summary.session
            entries = entries.filter { key, entry in
                if let sessionToClear, entry.summary.session == sessionToClear { return false }
                if entry.summary.session == targetOrSession || entry.summary.targetId == targetOrSession { return false }
                return key != targetOrSession
            }
        }
    }

    func invalidateAll() {
        lock.withLock { entries.removeAll() }
    }
}

/// Short-TTL in-memory cache for idempotent `faber_inspect` and non-deep `faber_doctor` MCP calls.
/// Mutating calls invalidate affected scopes immediately.
final class MCPReadCache: @unchecked Sendable {
    static let shared = MCPReadCache()

    private struct Entry {
        let key: String
        let scope: String
        let result: [String: Any]
        let expiresAt: ContinuousClock.Instant
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let maxEntries = 64

    func get(key: String) -> [String: Any]? {
        let now = ContinuousClock.now
        return lock.withLock {
            guard let entry = entries[key] else { return nil }
            guard now < entry.expiresAt else {
                entries.removeValue(forKey: key)
                return nil
            }
            return entry.result
        }
    }

    func set(key: String, scope: String, result: [String: Any], ttlMs: Int) {
        guard ttlMs > 0 else { return }
        guard (result["isError"] as? Bool) != true else { return }
        let expiry = ContinuousClock.now.advanced(by: .milliseconds(ttlMs))
        lock.withLock {
            if entries.count >= maxEntries, let oldest = entries.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                entries.removeValue(forKey: oldest)
            }
            entries[key] = Entry(key: key, scope: scope, result: result, expiresAt: expiry)
        }
    }

    func invalidate(scope: String) {
        lock.withLock {
            entries = entries.filter { $0.value.scope != scope }
        }
    }

    func invalidateAll() {
        lock.withLock { entries.removeAll() }
    }

    static func inspectKey(target: String, arguments: [String: Any]) -> String {
        let fields = ["mode", "includeImage", "som", "logs", "after", "depth", "limit", "interactive", "sinceSnapshot", "imageFormat", "scale", "roi"]
        let filtered = fields.reduce(into: [String: Any]()) { acc, key in
            if let value = arguments[key] { acc[key] = value }
        }
        let encoded = (try? JSONSerialization.data(withJSONObject: filtered, options: [.sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return "inspect:\(target):\(encoded)"
    }

    static func doctorKey(arguments: [String: Any]) -> String {
        let op = (arguments["op"] as? String) ?? "doctor"
        let platform = (arguments["platform"] as? String) ?? "all"
        let layer = (arguments["layer"] as? String) ?? "all"
        let dir = (arguments["dir"] as? String) ?? ""
        let cached = (arguments["cached"] as? Bool) == true
        return "doctor:\(op):\(platform):\(layer):\(dir):\(cached)"
    }
}
