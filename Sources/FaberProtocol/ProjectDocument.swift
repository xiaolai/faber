import Foundation
import FaberRust

package struct ProjectDocument {
    package let root: URL
    package let source: URL?

    package init(_ location: URL) {
        let url = location.standardizedFileURL
        var isDirectory: ObjCBool = false
        let directory = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        let parent = url.deletingLastPathComponent()
        let locationCode = faber_project_location_v1(directory, url.lastPathComponent == "faber.routes.json",
                                                     parent.lastPathComponent == "contracts")
        if locationCode == 0 {
            root = url
            source = nil
        } else {
            root = locationCode == 2 ? parent.deletingLastPathComponent() : parent
            source = url
        }
    }

    package var available: Bool {
        [FaberManifest.defaultRelativePath, FaberManifest.legacyRelativePath].contains {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
    }

    package func load() throws -> FaberManifest {
        if let source { return try FaberManifest.load(from: source) }
        return try FaberManifest.load(fromRepo: root)
    }

    package func loadResilient() throws -> ManifestLoadResult {
        if let source { return try FaberManifest.loadResilient(from: source) }
        return try FaberManifest.loadResilient(fromRepo: root)
    }

    package var yamlURL: URL? {
        let yaml = source ?? root.appendingPathComponent(FaberManifest.defaultRelativePath)
        let suffix = yaml.pathExtension.lowercased()
        guard faber_project_editable_v1(suffix == "yaml", suffix == "yml",
                                        FileManager.default.fileExists(atPath: yaml.path)) else { return nil }
        return yaml
    }
}

package enum EraEditor {
    package struct Adoption: Equatable, Sendable {
        package let platformKey: String
        package let field: String
        package let previous: String
        package let proposed: String
    }

    private static func lookup(_ operation: UInt8, _ yaml: String = "", _ key: String = "",
                               _ field: String = "", _ proposed: String = "") -> FaberEra {
        guard ![yaml, key, field, proposed].contains(where: { $0.utf8.contains(0) }) else { return FaberEra() }
        return faber_project_era_v1(operation, yaml, key, field, proposed)
    }

    package static func resolvedKey(yaml: String, requested: String) -> String? {
        switch lookup(0, yaml, requested).result {
        case 1: requested
        case 2: "apple"
        default: nil
        }
    }

    package static func currentValue(yaml: String, platformKey: String, field: String) -> String? {
        let range = lookup(1, yaml, platformKey, field)
        guard range.result == 1 else { return nil }
        return String(decoding: yaml.utf8.dropFirst(range.start).prefix(range.size), as: UTF8.self)
    }

    package static func apply(yaml: String, platformKey: String, field: String,
                              proposed: String) -> (yaml: String, adoption: Adoption)? {
        let range = lookup(2, yaml, platformKey, field, proposed)
        guard range.result == 1 else { return nil }
        var bytes = Array(yaml.utf8)
        let span = range.start..<(range.start + range.size)
        let previous = String(decoding: bytes[span], as: UTF8.self)
        bytes.replaceSubrange(span, with: proposed.utf8)
        return (String(decoding: bytes, as: UTF8.self),
                Adoption(platformKey: platformKey, field: field, previous: previous, proposed: proposed))
    }

    /// Validate the complete candidate before replacing any file. Re-read the
    /// original immediately before publication to reject stale previews.
    package static func commit(_ adoption: Adoption, at url: URL) throws -> FaberManifest? {
        let original = try Data(contentsOf: url)
        guard let yaml = String(data: original, encoding: .utf8),
              let change = apply(yaml: yaml, platformKey: adoption.platformKey,
                                 field: adoption.field, proposed: adoption.proposed),
              faber_project_publish_v1(change.adoption == adoption, true, true) else { return nil }
        let parsed = try FaberManifest.parse(yaml: change.yaml)
        guard faber_project_publish_v1(change.adoption == adoption, true, try Data(contentsOf: url) == original) else { return nil }
        try Data(change.yaml.utf8).write(to: url, options: .atomic)
        return parsed
    }

    package static func isSafeProposed(_ value: String) -> Bool { lookup(3, "", "", "", value).result == 1 }
    package static func precedes(_ lhs: String, _ rhs: String) -> Bool { lookup(4, lhs, "", "", rhs).result == 1 }
}
