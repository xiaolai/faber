import FaberProtocol
import FaberSpecRegistry
import Foundation

/// A pinned project's evaluator receives the actual locked rule metadata. An
/// archived release must never be evaluated against the newest on-disk pack.
struct ProjectAuditPolicy: Encodable {
    let metadata: [String: JSONValue]
    let excluded: Set<String>

    static func resolve(target: URL?, platform: PlatformID, objects: URL) throws -> Self? {
        guard let target else { return nil }
        let startDir = (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            ? target.deletingLastPathComponent().standardizedFileURL : target.standardizedFileURL
        // Locate faber.yaml / faber.lock.json at target or its nearest project ancestor (stopping at .git).
        let fm = FileManager.default
        var root = startDir
        var cursor = startDir
        while true {
            let hasYaml = fm.fileExists(atPath: cursor.appending(path: FaberManifest.defaultRelativePath).path)
            let hasLock = fm.fileExists(atPath: cursor.appending(path: "faber.lock.json").path)
            if hasYaml || hasLock {
                root = cursor
                break
            }
            if fm.fileExists(atPath: cursor.appending(path: ".git").path) {
                break
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path { break }
            cursor = parent
        }
        let yaml = root.appending(path: FaberManifest.defaultRelativePath)
        let lock = root.appending(path: "faber.lock.json")
        let manifest: FaberManifest
        do {
            manifest = try FaberManifest.load(from: yaml)
        } catch CocoaError.fileReadNoSuchFile {
            // Preserve direct source-file and pre-manifest spike audits. A
            // project pin without its matching manifest is never a legacy input.
            let fields: [String: JSONValue]
            do {
                fields = try JSONDecoder().decode([String: JSONValue].self, from: Data(contentsOf: lock))
            } catch CocoaError.fileReadNoSuchFile { return nil }
            if fields["guidelinesRelease"] != nil || fields["guidelinesSHA256"] != nil {
                throw GuidelinesLockError.invalid("faber.yaml (missing project eras)")
            }
            return nil
        }
        let eras = try manifest.requirePlatformEras()
        guard let os = FaberPlatform(rawValue: platform.guidelinesKey) else {
            throw GuidelinesLockError.invalid("platform")
        }
        _ = try eras.targetVersion(for: os)
        guard let data = try? Data(contentsOf: lock), let pin = try? JSONDecoder().decode(GuidelinesPin.self, from: data) else {
            throw GuidelinesLockError.invalid("faber.lock.json (run faber spec lock --project <dir>)")
        }
        let registry = try FaberSpecRegistry.resolve(pin: pin, objects: objects)
        guard let rules = registry.rulePacks[platform] else {
            throw GuidelinesLockError.invalid("missing \(platform.guidelinesKey) rule pack for \(pin.guidelinesRelease)")
        }
        return try Self(data: rules, platform: os, eras: eras)
    }

    init(data: Data, platform: FaberPlatform, eras: PlatformEras) throws {
        let invalid = GuidelinesLockError.invalid("guidelines/\(platform.specPlatformID.guidelinesKey)/rules.yaml")
        guard let source = String(data: data, encoding: .utf8),
              case .object(let pack) = try YAMLParser.parse(source),
              case .string(let name) = pack["platform"], name == platform.specPlatformID.guidelinesKey,
              case .array(let rules) = pack["rules"], !rules.isEmpty else { throw invalid }
        var metadata = [String: JSONValue]()
        var excluded = Set<String>()
        for rule in rules {
            guard case .object(let fields) = rule, case .string(let id) = fields["id"],
                  case .array(let aliases) = fields["legacy_aliases"] ?? .array([]) else { throw invalid }
            // Existing Wave 1 rules are unbounded. New bounds must be explicit
            // and strictly typed. An invalid range cannot silently enable a rule.
            let included: Bool
            switch (fields["since"], fields["until"]) {
            case (nil, nil): included = true
            case (.string(let since), nil): included = try eras.applies(to: platform, since: since)
            case (.string(let since), .string(let until)):
                included = try eras.applies(to: platform, since: since, until: until)
            default: throw invalid
            }
            let engines = fields["engine_id"].map { [$0] } ?? []
            for key in [.string(id)] + aliases + engines {
                guard case .string(let key) = key, !key.isEmpty, metadata[key] == nil else { throw invalid }
                metadata[key] = rule
                if !included { excluded.insert(key) }
            }
        }
        self.metadata = metadata
        self.excluded = excluded
    }
}
