import FaberRust
import CryptoKit
import Foundation

// MARK: - Baseline Errors

public enum VisualBaselineError: Error, LocalizedError, Equatable, Sendable {
    case invalidComponent(field: String, value: String)
    case imageNotFound(String)
    case baselineNotFound(id: String, directory: String)
    case metadataCorrupted(String)

    public var errorDescription: String? {
        switch self {
        case .invalidComponent(let field, let value):
            return "Invalid baseline \(field) '\(value)': must be non-empty and contain only alphanumeric, '-', '_', or '.' characters."
        case .imageNotFound(let path):
            return "Baseline image file not found at '\(path)'."
        case .baselineNotFound(let id, let directory):
            return "No canonical baseline found for '\(id)' under '\(directory)'."
        case .metadataCorrupted(let path):
            return "Failed to decode baseline metadata at '\(path)'."
        }
    }
}

// MARK: - Models

public struct BaselineRecord: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let platform: String
    public let name: String
    public let theme: String
    public let posture: String
    public let imagePath: String
    public let metadataPath: String
    public let sha256: String
    public let dhash: String
    public let width: Int
    public let height: Int
    public let scale: Double
    public let osVersion: String
    public let savedAt: String
    public let ignoreRegions: [IgnoreRegion]

    public init(
        id: String,
        platform: String,
        name: String,
        theme: String,
        posture: String,
        imagePath: String,
        metadataPath: String,
        sha256: String,
        dhash: String,
        width: Int,
        height: Int,
        scale: Double,
        osVersion: String,
        savedAt: String,
        ignoreRegions: [IgnoreRegion] = []
    ) {
        self.id = id
        self.platform = platform
        self.name = name
        self.theme = theme
        self.posture = posture
        self.imagePath = imagePath
        self.metadataPath = metadataPath
        self.sha256 = sha256
        self.dhash = dhash
        self.width = width
        self.height = height
        self.scale = scale
        self.osVersion = osVersion
        self.savedAt = savedAt
        self.ignoreRegions = ignoreRegions
    }
}

public struct BaselineSaveReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let action: String
    public let baselinesDir: String
    public let baseline: BaselineRecord

    public init(ok: Bool = true, action: String = "saved", baselinesDir: String, baseline: BaselineRecord) {
        self.ok = ok
        self.action = action
        self.baselinesDir = baselinesDir
        self.baseline = baseline
    }
}

public struct BaselineCheckReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let passed: Bool
    public let baselinesDir: String
    public let baseline: BaselineRecord
    public let candidatePath: String
    public let diff: VisualDiffReceipt

    public init(
        ok: Bool,
        passed: Bool,
        baselinesDir: String,
        baseline: BaselineRecord,
        candidatePath: String,
        diff: VisualDiffReceipt
    ) {
        self.ok = ok
        self.passed = passed
        self.baselinesDir = baselinesDir
        self.baseline = baseline
        self.candidatePath = candidatePath
        self.diff = diff
    }
}

public struct BaselineListReceipt: Codable, Equatable, Hashable, Sendable {
    public let ok: Bool
    public let baselinesDir: String
    public let platformFilter: String?
    public let count: Int
    public let baselines: [BaselineRecord]

    public init(
        ok: Bool = true,
        baselinesDir: String,
        platformFilter: String? = nil,
        count: Int,
        baselines: [BaselineRecord]
    ) {
        self.ok = ok
        self.baselinesDir = baselinesDir
        self.platformFilter = platformFilter
        self.count = count
        self.baselines = baselines
    }
}

// MARK: - Canonical Baseline Store

/// Manages canonical multi-platform visual baselines under `<root>/<platform>/<name>/<theme>-<posture>.{png,json}`.
public struct VisualBaselineStore: Sendable {
    public static let envDirectoryKey = "FABER_BASELINES_DIR"
    public static let defaultRelativePath = ".faber/baselines"

    public let rootURL: URL

    public init(rootURL: URL? = nil) {
        if let rootURL {
            self.rootURL = rootURL.standardizedFileURL
        } else {
            self.rootURL = Self.defaultDirectoryURL()
        }
    }

    public static func defaultDirectoryURL() -> URL {
        if let env = ProcessInfo.processInfo.environment[envDirectoryKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty
        {
            return URL(fileURLWithPath: env, isDirectory: true).standardizedFileURL
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return cwd.appendingPathComponent(defaultRelativePath, isDirectory: true).standardizedFileURL
    }

    /// Saves (or promotes/updates) a canonical baseline PNG and metadata JSON.
    public func save(
        imageURL: URL,
        platform: String,
        name: String,
        theme: String = "light",
        posture: String = "default",
        scale: Double = 1.0,
        osVersion: String? = nil,
        ignoreRegions: [IgnoreRegion] = []
    ) throws -> BaselineSaveReceipt {
        let p = try sanitizeComponent(platform, field: "platform")
        let n = try sanitizeComponent(name, field: "name")
        let t = try sanitizeComponent(theme, field: "theme")
        let pos = try sanitizeComponent(posture, field: "posture")

        let fm = FileManager.default
        let resolvedSource = imageURL.standardizedFileURL
        guard fm.fileExists(atPath: resolvedSource.path) else {
            throw VisualBaselineError.imageNotFound(resolvedSource.path)
        }

        let imageData = try Data(contentsOf: resolvedSource)
        let cgImage = try RasterImageCodec.cgImage(from: imageData)
        let dhashValue = try VisualDiffEngine.computeDHash64(image: cgImage)
        let digest = SHA256.hash(data: imageData)
        let shaHex = digest.map { String(format: "%02x", $0) }.joined()

        let paths = try baselinePaths(p, n, t, pos)
        let destImageURL = paths.image
        let destMetaURL = paths.metadata
        try fm.createDirectory(at: destImageURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let existed = fm.fileExists(atPath: destImageURL.path)
        try imageData.write(to: destImageURL, options: .atomic)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let savedAt = formatter.string(from: Date())

        let resolvedOS = osVersion ?? ProcessInfo.processInfo.operatingSystemVersionString
        let record = BaselineRecord(
            id: paths.id,
            platform: p,
            name: n,
            theme: t,
            posture: pos,
            imagePath: destImageURL.standardizedFileURL.path,
            metadataPath: destMetaURL.standardizedFileURL.path,
            sha256: shaHex,
            dhash: String(format: "%016llx", dhashValue),
            width: cgImage.width,
            height: cgImage.height,
            scale: scale,
            osVersion: resolvedOS,
            savedAt: savedAt,
            ignoreRegions: ignoreRegions
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let metaBytes = try encoder.encode(record)
        try metaBytes.write(to: destMetaURL, options: .atomic)

        return BaselineSaveReceipt(
            ok: true,
            action: existed ? "updated" : "saved",
            baselinesDir: rootURL.path,
            baseline: record
        )
    }

    /// Loads a single canonical baseline record.
    public func loadRecord(
        platform: String,
        name: String,
        theme: String = "light",
        posture: String = "default"
    ) throws -> BaselineRecord {
        let p = try sanitizeComponent(platform, field: "platform")
        let n = try sanitizeComponent(name, field: "name")
        let t = try sanitizeComponent(theme, field: "theme")
        let pos = try sanitizeComponent(posture, field: "posture")
        let (id, imageURL, metaURL) = try baselinePaths(p, n, t, pos)

        let fm = FileManager.default
        guard fm.fileExists(atPath: metaURL.path), fm.fileExists(atPath: imageURL.path) else {
            throw VisualBaselineError.baselineNotFound(id: id, directory: rootURL.path)
        }
        let data = try Data(contentsOf: metaURL)
        do {
            return try JSONDecoder().decode(BaselineRecord.self, from: data)
        } catch {
            throw VisualBaselineError.metadataCorrupted(metaURL.path)
        }
    }

    /// Compares a candidate PNG against its canonical baseline using SSIM + pixel diff.
    public func check(
        imageURL: URL,
        platform: String,
        name: String,
        theme: String = "light",
        posture: String = "default",
        threshold: Double = VisualDiffEngine.defaultThreshold,
        minSSIM: Double = VisualDiffEngine.defaultSSIMThreshold,
        heatmapOutputURL: URL? = nil,
        contactSheetOutputURL: URL? = nil,
        extraIgnoreRegions: [IgnoreRegion] = []
    ) throws -> BaselineCheckReceipt {
        let resolvedCandidate = imageURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: resolvedCandidate.path) else {
            throw VisualBaselineError.imageNotFound(resolvedCandidate.path)
        }
        let record = try loadRecord(platform: platform, name: name, theme: theme, posture: posture)
        let baselineImageURL = URL(fileURLWithPath: record.imagePath)

        let base = record.ignoreRegions.map(\.native)
        let extra = extraIgnoreRegions.map(\.native)
        var regions = [FaberVisualRegion](repeating: .init(), count: base.count + extra.count)
        let count = faber_visual_merge_v1(base, base.count, extra, extra.count, &regions)
        let mergedIgnores = regions.prefix(count).map {
            IgnoreRegion(x: Int($0.x), y: Int($0.y), width: Int($0.width), height: Int($0.height))
        }

        let diff = try VisualDiffEngine.diffImages(
            beforeURL: baselineImageURL,
            afterURL: resolvedCandidate,
            outputContactSheetURL: contactSheetOutputURL,
            heatmapOutputURL: heatmapOutputURL,
            threshold: threshold,
            ssimThreshold: minSSIM,
            ignoreRegions: mergedIgnores
        )

        return BaselineCheckReceipt(
            ok: diff.passed,
            passed: diff.passed,
            baselinesDir: rootURL.path,
            baseline: record,
            candidatePath: resolvedCandidate.path,
            diff: diff
        )
    }

    /// Lists all canonical baselines stored under `rootURL`, optionally filtered by platform.
    public func list(platform: String? = nil) throws -> BaselineListReceipt {
        let platformFilter: String?
        if let platform {
            platformFilter = try sanitizeComponent(platform, field: "platform")
        } else {
            platformFilter = nil
        }

        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else {
            return BaselineListReceipt(
                ok: true,
                baselinesDir: rootURL.path,
                platformFilter: platformFilter,
                count: 0,
                baselines: []
            )
        }

        let scanRoot: URL
        if let platformFilter {
            scanRoot = rootURL.appendingPathComponent(platformFilter, isDirectory: true)
            guard fm.fileExists(atPath: scanRoot.path) else {
                return BaselineListReceipt(
                    ok: true,
                    baselinesDir: rootURL.path,
                    platformFilter: platformFilter,
                    count: 0,
                    baselines: []
                )
            }
        } else {
            scanRoot = rootURL
        }

        var records: [BaselineRecord] = []
        if let enumerator = fm.enumerator(
            at: scanRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            let decoder = JSONDecoder()
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension.lowercased() == "json" else { continue }
                guard let data = try? Data(contentsOf: fileURL),
                      let rec = try? decoder.decode(BaselineRecord.self, from: data)
                else {
                    continue
                }
                records.append(rec)
            }
        }

        records.sort { $0.id < $1.id }
        return BaselineListReceipt(
            ok: true,
            baselinesDir: rootURL.path,
            platformFilter: platformFilter,
            count: records.count,
            baselines: records
        )
    }

    private func sanitizeComponent(_ raw: String, field: String) throws -> String {
        guard !raw.utf8.contains(0), let value = faber_visual_component_v1(raw) else {
            throw VisualBaselineError.invalidComponent(field: field, value: raw)
        }
        defer { faber_visual_release_v1(value) }
        return String(cString: value)
    }

    private func baselinePaths(_ platform: String, _ name: String, _ theme: String, _ posture: String)
        throws -> (id: String, image: URL, metadata: URL) {
        func field(_ kind: UInt8) throws -> String {
            guard let value = faber_visual_baseline_v1(platform, name, theme, posture, kind) else {
                throw VisualBaselineError.invalidComponent(field: "name", value: name)
            }
            defer { faber_visual_release_v1(value) }
            return String(cString: value)
        }
        return try (field(0), rootURL.appendingPathComponent(field(1)), rootURL.appendingPathComponent(field(2)))
    }
}
