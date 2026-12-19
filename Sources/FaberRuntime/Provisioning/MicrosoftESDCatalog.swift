import FaberRust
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
        !host.utf8.contains(0) && faber_provision_microsoft_v1(host, 0, true)
    }

    public static func selectARM64(xml: String) -> Selection {
        let chunks = xml.components(separatedBy: "<File")
        var links: [URL] = []
        var seen = Set<String>()
        for chunk in chunks.dropFirst() {
            let text = String(chunk.prefix(8_000))
            guard !text.utf8.contains(0) else { continue }
            let arm = faber_provision_windows_name_v1(text, 1)
            let windows = faber_provision_windows_name_v1(text, 4)
            for raw in urls(in: text) {
                let url = URL(string: raw)
                let secure = url?.scheme?.lowercased() == "https"
                let decision = faber_provision_vm_catalog_v1(arm, windows, secure, url?.host.map(isOfficialHost) ?? false)
                if decision == 0 { continue }
                guard decision == 1, let url else {
                    return Selection(links: [], rejectedHost: secure ? (url?.host ?? raw) : raw)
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
