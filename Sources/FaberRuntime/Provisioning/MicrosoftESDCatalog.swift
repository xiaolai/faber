import Foundation

/// Official Windows 11 ARM64 ESD links from a Microsoft catalog document.
///
/// Hosts are limited to `*.download.prss.microsoft.com` and `dl.delivery.mp.microsoft.com`.
/// An ARM64 entry that points anywhere else rejects the whole document.
public enum MicrosoftESDCatalog {
    public static let officialCatalogURL = URL(
        string: "https://software-static.download.prss.microsoft.com/dbazure/9980.0.0.0/products.xml"
    )!

    public struct Selection: Equatable, Sendable {
        public let links: [URL]
        public let rejectedHost: String?

        public var accepted: Bool { rejectedHost == nil && !links.isEmpty }
    }

    public static func isOfficialHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "dl.delivery.mp.microsoft.com" || lower == "download.prss.microsoft.com" {
            return true
        }
        return lower.hasSuffix(".download.prss.microsoft.com")
    }

    public static func selectARM64(xml: String) -> Selection {
        let chunks = xml.components(separatedBy: "<File")
        var links: [URL] = []
        var seen = Set<String>()
        for chunk in chunks.dropFirst() {
            let text = String(chunk.prefix(8_000))
            let lower = text.lowercased()
            let arm = lower.contains("arm64") || lower.contains("aarch64")
            guard arm else { continue }
            let windows = lower.contains("windows") || lower.contains("win11") || lower.contains(".esd") || lower.contains(".iso")
            guard windows else { continue }
            for raw in urls(in: text) {
                guard let url = URL(string: raw), url.scheme?.lowercased() == "https", let host = url.host else {
                    return Selection(links: [], rejectedHost: raw)
                }
                guard isOfficialHost(host) else {
                    return Selection(links: [], rejectedHost: host)
                }
                if seen.insert(url.absoluteString).inserted {
                    links.append(url)
                }
            }
        }
        return Selection(links: links, rejectedHost: nil)
    }

    private static func urls(in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "https://[^\\s<\"']+", options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }
}
