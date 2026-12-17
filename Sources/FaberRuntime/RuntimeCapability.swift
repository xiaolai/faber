import FaberProtocol
import Foundation

/// Per-operation proof shared by the daemon cache, the CLI and the Live Wall.
/// A missing operation is unknown. It must never be treated as supported.
public struct RuntimeCapability: Codable, Equatable, Hashable, Sendable {
    public let platform: FaberPlatform
    public let fingerprint: String?
    public let checkedAt: String
    public let status: String
    public let passed: [String]
    public let quarantined: [String]
    public let remediation: String?

    public init(platform: FaberPlatform, fingerprint: String?, checkedAt: String, status: String,
                passed: [String], quarantined: [String], remediation: String?) {
        self.platform = platform
        self.fingerprint = fingerprint
        self.checkedAt = checkedAt
        self.status = status
        self.passed = passed
        self.quarantined = quarantined
        self.remediation = remediation
    }
}
