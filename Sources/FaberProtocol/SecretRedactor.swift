import FaberRust
import Foundation

/// Scrubs credentials and RFC1918 addresses before a log line is stored or returned.
public struct FaberLogRedactor: Sendable {
    public init() {}

    private static let patterns: [(NSRegularExpression, String)] = {
        var rules: [(NSRegularExpression, String)] = []
        while let pattern = faber_log_rule_v1(rules.count, false),
              let replacement = faber_log_rule_v1(rules.count, true) {
            rules.append((try! NSRegularExpression(pattern: String(cString: pattern)), String(cString: replacement)))
        }
        return rules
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
        var text = safe
        return text.withUTF8 { bytes in
            let count = faber_log_prefix_v1(bytes.baseAddress, bytes.count, max(0, maxBytes))
            return String(decoding: bytes.prefix(count), as: UTF8.self)
        }
    }
}
