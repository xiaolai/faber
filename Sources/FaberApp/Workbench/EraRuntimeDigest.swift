import Foundation
import FaberProtocol

typealias FaberEraTargetEditor = EraEditor

struct EraRuntimeCard: Identifiable, Equatable, Sendable {
    let platformKey: String
    let title: String
    let lines: [String]
    let designChip: String
    let toolsChip: String
    let field: String
    let proposed: String
    let current: String?
    let needsAttention: Bool

    var id: String { platformKey }

    var canAdopt: Bool {
        guard let current, current != proposed, FaberEraTargetEditor.isSafeProposed(proposed) else { return false }
        return FaberEraTargetEditor.precedes(current, proposed)
    }
}

enum FaberEraDigest {
    private struct CatalogEntry {
        let platformKey: String
        let pinsKey: String
        let folders: [String]
        let title: String
        let lines: [String]
        let field: String
        let proposed: String
        let floorField: String?
        let floor: String?
    }

    private static let catalog: [CatalogEntry] = [
        CatalogEntry(
            platformKey: "ios", pinsKey: "ios", folders: ["ios", "apple"],
            title: "What changed in iOS 27",
            lines: [
                "Keep TabView and the 44pt hit floor. Compact navigation stays a native tab bar.",
                "Liquid Glass stays on floating controls. Nested glass and fake bezels stay out.",
                "Adopting 27.0 tags new findings era-shift. It does not call them regressions."
            ],
            field: "targetOS", proposed: "27.0", floorField: "minOS", floor: "26.0"
        ),
        CatalogEntry(
            platformKey: "macos", pinsKey: "macos", folders: ["macos", "apple"],
            title: "What changed in macOS 27",
            lines: [
                "NavigationSplitView, the unified toolbar, and Inspector stay the native shell.",
                "Icon-only toolbar controls keep an accessible name and a 28pt hit area.",
                "Adopting 27.0 writes targetOS only. minOS and virtual machines stay put."
            ],
            field: "targetOS", proposed: "27.0", floorField: "minOS", floor: "26.0"
        ),
        CatalogEntry(
            platformKey: "android", pinsKey: "android", folders: ["android"],
            title: "What changed in Android 36",
            lines: [
                "Material 3 Expressive navigation follows the window size class, not an iOS tab clone.",
                "Foldable postures stay explicit: phone, tablet, folded, half-open, and unfolded.",
                "Runtime canaries must be present before Tools reads Runtime ready."
            ],
            field: "targetSdk", proposed: "36", floorField: nil, floor: nil
        ),
        CatalogEntry(
            platformKey: "windows", pinsKey: "windows", folders: ["windows"],
            title: "What changed in Windows 11",
            lines: [
                "TitleBar, NavigationView, and CommandBar stay Fluent 2. Do not paint a macOS toolbar.",
                "WinAppSDK 1.8 remains the tools pin beside targetOS 10.0.26100.",
                "A missing runtime image keeps the Tools chip on Runtime missing."
            ],
            field: "targetOS", proposed: "10.0.26100", floorField: "minOS", floor: nil
        ),
        CatalogEntry(
            platformKey: "linux", pinsKey: "linux", folders: ["linux"],
            title: "What changed in GNOME Adwaita",
            lines: [
                "Libadwaita windows, header bars, and view switchers stay the native shell.",
                "GTK 4.16 and Libadwaita 1.8 are the current tools pair.",
                "Do not restyle Adwaita controls with iOS grouped lists."
            ],
            field: "gtk", proposed: "4.16", floorField: nil, floor: nil
        ),
        CatalogEntry(
            platformKey: "harmony", pinsKey: "harmony", folders: ["harmony", "harmonyos"],
            title: "What changed in HarmonyOS NEXT",
            lines: [
                "ArkUI navigation and foldable postures follow HarmonyOS Design, not Material clones.",
                "The era target is the Harmony target version. compatible and compile stay untouched.",
                "Sampled capture stays badged until a consented capture runtime is ready."
            ],
            field: "target", proposed: "26.0.0", floorField: nil, floor: nil
        ),
        CatalogEntry(
            platformKey: "web", pinsKey: "web", folders: ["web"],
            title: "What changed in Web Baseline 2026",
            lines: [
                "Landmarks, 24px targets, and visible focus rings stay the web contract.",
                "Baseline 2026 and WCAG 2.2 are the design pin. Do not invent a native titlebar.",
                "A missing browser runtime keeps Tools on Runtime missing."
            ],
            field: "baseline", proposed: "2026", floorField: nil, floor: nil
        ),
    ]

    static func cards(guidelinesDirectory: URL?, projectYAML: String?) -> [EraRuntimeCard] {
        let missing = missingRuntimes(guidelinesDirectory: guidelinesDirectory)
        let stale = hasStaleCitation(guidelinesDirectory: guidelinesDirectory)
        return catalog.map { entry in
            let current = projectYAML.flatMap {
                FaberEraTargetEditor.currentValue(yaml: $0, platformKey: entry.platformKey, field: entry.field)
            }
            let floorValue = entry.floorField.flatMap { field in
                projectYAML.flatMap { FaberEraTargetEditor.currentValue(yaml: $0, platformKey: entry.platformKey, field: field) }
            }
            let runtimeMissing = missing.contains(entry.pinsKey)
            let eraMoved = current.map { FaberEraTargetEditor.precedes($0, entry.proposed) } ?? false
            let floorMoved = entry.floor.flatMap { floor in
                floorValue.map { FaberEraTargetEditor.precedes($0, floor) }
            } ?? false
            let lines = digestLines(guidelinesDirectory: guidelinesDirectory, folders: entry.folders) ?? entry.lines
            let design = eraMoved || current == nil ? "Design · \(entry.proposed)" : "Design · Current"
            return EraRuntimeCard(
                platformKey: entry.platformKey,
                title: entry.title,
                lines: Array(lines.prefix(3)),
                designChip: design,
                toolsChip: runtimeMissing ? "Tools · Runtime missing" : "Tools · Runtime ready",
                field: entry.field,
                proposed: entry.proposed,
                current: current,
                needsAttention: runtimeMissing || eraMoved || floorMoved || stale
            )
        }
    }

    static func needsAttention(guidelinesDirectory: URL?, projectYAML: String?) -> Bool {
        cards(guidelinesDirectory: guidelinesDirectory, projectYAML: projectYAML).contains(where: \.needsAttention)
    }

    private static func digestLines(guidelinesDirectory: URL?, folders: [String]) -> [String]? {
        guard let guidelinesDirectory else { return nil }
        for folder in folders {
            let url = guidelinesDirectory.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("digest.md")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") && $0 != "---" }
            if !lines.isEmpty { return Array(lines.prefix(3)) }
        }
        return nil
    }

    private static func missingRuntimes(guidelinesDirectory: URL?) -> Set<String> {
        guard let guidelinesDirectory else { return [] }
        let url = guidelinesDirectory.appendingPathComponent("pins.lock.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let platforms = root["platforms"] as? [String: Any] else { return [] }
        var missing: Set<String> = []
        for (key, value) in platforms {
            let record = value as? [String: Any]
            let runtime = record?["runtimeImageSHA256"] as? String
            if runtime == nil || runtime?.isEmpty == true {
                missing.insert(key)
            }
        }
        return missing
    }

    private static func hasStaleCitation(guidelinesDirectory: URL?) -> Bool {
        guard let guidelinesDirectory,
              let items = try? FileManager.default.contentsOfDirectory(
                at: guidelinesDirectory,
                includingPropertiesForKeys: nil
              ) else { return false }
        for item in items {
            let citations = item.appendingPathComponent("citations.json")
            if let text = try? String(contentsOf: citations, encoding: .utf8), text.contains("STALE_CITATION") {
                return true
            }
        }
        return false
    }
}
