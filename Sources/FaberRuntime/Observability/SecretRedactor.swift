import Foundation

/// Scrubs credentials and RFC1918 addresses before a log line is stored or returned.
public struct SecretRedactor: Sendable {
    public init() {}

    public func redact(_ message: String) -> String {
        var text = message
        let patterns: [(String, String)] = [
            (#"(?i)\bBearer\s+[A-Za-z0-9._\-+/=]+"#, "Bearer [REDACTED]"),
            (#"\bsk-[A-Za-z0-9]{8,}\b"#, "[REDACTED]"),
            (#"\bghp_[A-Za-z0-9]{8,}\b"#, "[REDACTED]"),
            (#"\bAIza[0-9A-Za-z_\-]{8,}\b"#, "[REDACTED]"),
            (#"\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3})\b"#, "[REDACTED_IP]"),
        ]
        for (pattern, replacement) in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
        }
        return text
    }
}
