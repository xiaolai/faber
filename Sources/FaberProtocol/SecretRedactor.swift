import Foundation

/// Scrubs credentials and RFC1918 addresses before a log line is stored or returned.
public struct FaberLogRedactor: Sendable {
    public init() {}

    private static let patterns: [(NSRegularExpression, String)] = {
        let rules = [
            (#"(?i)\bBearer\s+[A-Za-z0-9._\-+/=]+"#, "Bearer [REDACTED]"),
            (#"\bsk-[A-Za-z0-9_-]{8,}"#, "[REDACTED]"),
            (#"\bghp_[A-Za-z0-9_-]{8,}"#, "[REDACTED]"),
            (#"\bAIza[0-9A-Za-z_\-]{8,}"#, "[REDACTED]"),
            (#"\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b"#, "[REDACTED_IP]"),
        ]
        return rules.map { (try! NSRegularExpression(pattern: $0.0), $0.1) }
    }()

    public func redact(_ message: String) -> String {
        var text = message
        for (regex, replacement) in Self.patterns {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
        }
        return text
    }

    // Redact before clipping, including credentials that cross the byte limit.
    package func logField(_ message: String, maxBytes: Int = 4096) -> String {
        clipRedacted(redact(message), maxBytes: maxBytes)
    }

    func clipRedacted(_ safe: String, maxBytes: Int = 4096) -> String {
        var bytes = safe.utf8.prefix(maxBytes)
        if bytes.count == safe.utf8.count { return safe }
        while let last = bytes.last, last >= 0x80, String(bytes: bytes, encoding: .utf8) == nil {
            bytes = bytes.dropLast()
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}
