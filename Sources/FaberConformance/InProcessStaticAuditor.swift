import FaberRust
import FaberProtocol
import FaberSpecRegistry
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// Result of an in-process Static Design-System + Asset-Binary audit.
/// Runs 100% in-process (zero `Process()` spawning) so it works identically inside Mac App Store App Sandbox.
public struct InProcessAuditResult: Equatable, Sendable {
    public let receipt: FaberProtocol.AuditReceipt
    public let sourceFilesScanned: Int
    public let assetFilesScanned: Int
    public let staticFindingCount: Int
    public let assetFindingCount: Int

    public init(
        receipt: FaberProtocol.AuditReceipt,
        sourceFilesScanned: Int,
        assetFilesScanned: Int,
        staticFindingCount: Int,
        assetFindingCount: Int
    ) {
        self.receipt = receipt
        self.sourceFilesScanned = sourceFilesScanned
        self.assetFilesScanned = assetFilesScanned
        self.staticFindingCount = staticFindingCount
        self.assetFindingCount = assetFindingCount
    }
}

/// In-process, App-Sandbox-safe Static Design-System & Asset-Binary auditor.
/// Evaluates source code and binary image/icon assets directly in-process without spawning Python or CLI helpers.
public struct InProcessStaticAuditor: Sendable {
    private static func orderedCatalog(_ key: String) -> [String] {
        let values = String(cString: faber_static_catalog_v1(key))
        return values.split(separator: " ").map(String.init)
    }

    private static func catalog(_ key: String) -> Set<String> {
        Set(orderedCatalog(key))
    }

    private static let ignoredDirectories = catalog("ignore")
    private static let assetImageExtensions = catalog("images")
    private static let tokenPaths = catalog("token-paths")
    private static let maxSourceFiles = faber_static_limit_v1(0)
    private static let maxAssetFiles = faber_static_limit_v1(1)
    private static let maxFindingsPerCategory = faber_static_limit_v1(2)
    private static let maxDesktopFileSize = faber_static_limit_v1(3)
    private static let snippetLimit = faber_static_limit_v1(4)

    public init() {}

    /// Returns `true` when `target` resolves to an unpinned project eligible for fast in-process static auditing
    /// (zero Python subprocess spawn). Returns `false` if a locked rule pack exists or resolution throws.
    public static func isEligibleForUnpinnedStaticAudit(
        target: URL,
        platform: FaberPlatform,
        objects: URL = FaberEnvironment.current.radarObjectsURL
    ) -> Bool {
        do {
            return try ProjectAuditPolicy.resolve(target: target, platform: platform.specPlatformID, objects: objects) == nil
        } catch {
            return false
        }
    }

    /// Runs both Static Design-System checks and Asset-Binary checks on `repoURL` for `platform`.
    public func auditProject(at repoURL: URL, platform: FaberPlatform) throws -> InProcessAuditResult {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: repoURL.path, isDirectory: &isDir), isDir.boolValue else {
            let receipt = try FaberProtocol.AuditReceipt(
                platform: platform,
                findings: [],
                skipReason: "Project directory does not exist or is not accessible: \(repoURL.path)"
            )
            return InProcessAuditResult(
                receipt: receipt,
                sourceFilesScanned: 0,
                assetFilesScanned: 0,
                staticFindingCount: 0,
                assetFindingCount: 0
            )
        }

        let staticResult = try auditStaticDesignSystem(at: repoURL, platform: platform)
        let assetResult = try auditAssetBinaries(at: repoURL, platform: platform)

        let combined = staticResult.findings + assetResult.findings
        let receipt = try FaberProtocol.AuditReceipt(platform: platform, findings: combined)
        return InProcessAuditResult(
            receipt: receipt,
            sourceFilesScanned: staticResult.filesScanned,
            assetFilesScanned: assetResult.filesScanned,
            staticFindingCount: staticResult.findings.count,
            assetFindingCount: assetResult.findings.count
        )
    }

    // MARK: - Static Design-System Audit

    public func auditStaticDesignSystem(
        at repoURL: URL,
        platform: FaberPlatform
    ) throws -> (findings: [AuditFinding], filesScanned: Int) {
        let extensions = Self.catalog(platform.rawValue)
        let files = enumerateFiles(under: repoURL, matchingExtensions: extensions, limit: Self.maxSourceFiles)
        var findings: [AuditFinding] = []

        for fileURL in files {
            guard findings.count < Self.maxFindingsPerCategory else { break }
            guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            let relativePath = relativePathString(of: fileURL, from: repoURL)
            let isTokenFile = isDesignTokenDefinitionFile(relativePath: relativePath)
            let lines = text.components(separatedBy: .newlines)

            for (idx, rawLine) in lines.enumerated() {
                guard findings.count < Self.maxFindingsPerCategory else { break }
                let lineNumber = idx + 1
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                let hex = firstHexColorLiteral(in: trimmed)
                let rule = faber_static_rule_v1(
                    trimmed.isEmpty || trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*"),
                    isTokenFile, hex != nil, platform == .macos || platform == .ios,
                    trimmed.contains("\"") || trimmed.contains("Color"), platform == .web,
                    trimmed.contains(".font(.system(size:") && !trimmed.contains("relativeTo:"),
                    trimmed.contains("WKWebView") || trimmed.contains("import WebKit"),
                    trimmed.contains("<img ") && !trimmed.contains("alt="),
                    trimmed.contains("outline: none") || trimmed.contains("outline:none")
                )
                let id: String, message: String, fix: String
                let severity: AuditFinding.Severity
                switch rule {
                case 1:
                    guard let hexMatch = hex else { continue }
                    id = "\(platform.specPlatformID.rawValue).tokens.no-hardcoded-color"
                    severity = .warning
                    message = "Hardcoded color literal '\(hexMatch)' outside design token definitions."
                    fix = "Use a semantic design token or platform dynamic system color instead of a raw hex literal."
                case 2:
                    id = "\(platform.specPlatformID.rawValue).typography.dynamic-type"
                    severity = .warning
                    message = "Fixed point font size without Dynamic Type scaling."
                    fix = "Prefer semantic text styles (.body, .callout, .headline) or specify a relativeTo text style."
                case 3:
                    id = "\(platform.specPlatformID.rawValue).architecture.native-surface"
                    severity = .warning
                    message = "Embedded WebKit/WKWebView surface detected in native Apple UI target."
                    fix = "Prefer native SwiftUI/AppKit/UIKit controls for primary application chrome."
                case 4:
                    id = "web.accessibility.img-alt"
                    severity = .error
                    message = "Image element missing required 'alt' attribute."
                    fix = "Provide descriptive alt text or alt=\"\" for decorative images."
                case 5:
                    id = "web.accessibility.focus-visible"
                    severity = .warning
                    message = "Focus outline removed without a visible replacement."
                    fix = "Use :focus-visible with a high-contrast focus ring instead of removing focus outlines."
                default: continue
                }
                findings.append(try AuditFinding(
                    ruleId: id, tier: .static, severity: severity, confidence: .measured,
                    message: message, path: relativePath, line: lineNumber,
                    snippet: String(trimmed.prefix(Self.snippetLimit)), nativeFix: fix
                ))
            }
        }

        return (findings, files.count)
    }

    // MARK: - Asset-Binary Audit

    public func auditAssetBinaries(
        at repoURL: URL,
        platform: FaberPlatform
    ) throws -> (findings: [AuditFinding], filesScanned: Int) {
        let assetExts = Self.assetImageExtensions.union(Self.catalog("assets"))
        let files = enumerateFiles(under: repoURL, matchingExtensions: assetExts, limit: Self.maxAssetFiles)
        var findings: [AuditFinding] = []

        for fileURL in files {
            guard findings.count < Self.maxFindingsPerCategory else { break }
            let relativePath = relativePathString(of: fileURL, from: repoURL)
            let ext = fileURL.pathExtension.lowercased()

            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let byteSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0

            let svg = ext == "svg"
            let raster = Self.assetImageExtensions.contains(ext)
            let svgText = svg ? try? String(contentsOf: fileURL, encoding: .utf8) : nil
            var width = 0, height = 0
            #if canImport(ImageIO)
            let decoder = true
            if raster, let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
               CGImageSourceGetCount(source) > 0,
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
                height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
            }
            #else
            let decoder = false
            #endif
            let result = faber_static_asset_v1(
                Int64(byteSize), svg, svgText?.lowercased().contains("<svg") == true, raster, decoder,
                Int64(width), Int64(height), relativePath.contains("AppIcon.appiconset") && relativePath.contains("1024")
            )
            if result == 1 {
                findings.append(try AuditFinding(
                    ruleId: "assets.binary.non-empty",
                    tier: .static,
                    severity: .error,
                    confidence: .measured,
                    message: "Asset file is empty (0 bytes).",
                    path: relativePath,
                    nativeFix: "Regenerate or remove the empty asset binary."
                ))
            }
            if result == 2 {
                findings.append(try AuditFinding(
                    ruleId: "assets.svg.valid-root",
                    tier: .static,
                    severity: .error,
                    confidence: .measured,
                    message: "SVG asset is missing a valid <svg> root element.",
                    path: relativePath,
                    nativeFix: "Export a valid UTF-8 SVG document with an explicit viewBox."
                ))
            }
            if result == 3 {
                findings.append(try AuditFinding(
                    ruleId: "assets.binary.decodable-image",
                    tier: .static,
                    severity: .error,
                    confidence: .measured,
                    message: "Raster image asset failed ImageIO decoding or has zero pixel dimensions.",
                    path: relativePath,
                    nativeFix: "Re-export the image as a valid PNG, JPEG, or WebP file."
                ))
            }
            if result & 4 != 0 {
                findings.append(try AuditFinding(
                    ruleId: "assets.appicon.dimensions",
                    tier: .static,
                    severity: .error,
                    confidence: .measured,
                    message: "AppIcon 1024 asset has dimensions \(width)×\(height) instead of 1024×1024.",
                    path: relativePath,
                    nativeFix: "Re-export the AppIcon master using Faber App Icon Lens (⌘4) at exact 1024×1024 pixels."
                ))
            }
            if result & 8 != 0 {
                let mb = Double(byteSize) / (1024.0 * 1024.0)
                findings.append(try AuditFinding(
                    ruleId: "assets.binary.size-budget",
                    tier: .static,
                    severity: .warning,
                    confidence: .measured,
                    message: String(format: "Raster asset is %.1f MB (exceeds 2.0 MB bundle budget).", mb),
                    path: relativePath,
                    nativeFix: "Compress or resize the asset before shipping in production bundles."
                ))
            }
        }

        return (findings, files.count)
    }

    // MARK: - Helpers

    private func isDesignTokenDefinitionFile(relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        return Self.tokenPaths.contains { lower.contains($0) }
    }

    private static let hexColorRegex = try? NSRegularExpression(pattern: #"#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?\b"#)

    private func firstHexColorLiteral(in line: String) -> String? {
        // Match #RRGGBB or #RRGGBBAA in quotes or CSS properties
        guard let regex = Self.hexColorRegex,
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range, in: line) else {
            return nil
        }
        return String(line[range])
    }

    private func enumerateFiles(
        under root: URL,
        matchingExtensions extensions: Set<String>,
        limit: Int,
        excluding extraDirectories: Set<String> = []
    ) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [URL] = []
        results.reserveCapacity(min(limit, 128))
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true else {
                enumerator.skipDescendants()
                continue
            }
            if values.isDirectory == true {
                if Self.ignoredDirectories.contains(fileURL.lastPathComponent) || extraDirectories.contains(fileURL.lastPathComponent) {
                    enumerator.skipDescendants()
                }
                continue
            }
            if values.isRegularFile == true, extensions.contains(fileURL.pathExtension.lowercased()) {
                results.append(fileURL)
                if results.count >= limit {
                    break
                }
            }
        }
        return results.sorted { $0.path < $1.path }
    }

    private func relativePathString(of fileURL: URL, from rootURL: URL) -> String {
        let rootPath = rootURL.standardizedFileURL.path
        let filePath = fileURL.standardizedFileURL.path
        if filePath.hasPrefix(rootPath + "/") {
            return String(filePath.dropFirst(rootPath.count + 1))
        }
        return fileURL.lastPathComponent
    }
}

extension InProcessStaticAuditor {
    /// Source-level diagnostics only. Keep these distinct from the pinned project rule pack and live HIG audit.
    public func auditLinuxDesktop(
        at root: URL, targetId: String, desktop: LinuxDesktop, sourcePaths: [String], strict: Bool
    ) throws -> UnifiedAuditReceipt {
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let extensions = Self.catalog(desktop.rawValue)
        let excluded = Self.catalog("desktop-ignore")
        var files = Set<URL>()
        for path in sourcePaths {
            let parts = path.split(separator: "/").map(String.init)
            let dir = base.appendingPathComponent(path).standardizedFileURL
            let local = dir.resolvingSymlinksInPath().path == dir.path
            let isDirectory = (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            guard faber_desktop_path_v1(
                path.hasPrefix("/"), parts.contains(".."),
                !Self.ignoredDirectories.union(excluded).isDisjoint(with: parts), local, isDirectory
            ) else {
                throw DesktopSourceError("Expected a repo-local source directory for \(targetId): \(path)")
            }
            files.formUnion(enumerateFiles(under: dir, matchingExtensions: extensions,
                                           limit: Self.maxSourceFiles + 1, excluding: excluded))
            guard files.count <= Self.maxSourceFiles else {
                throw DesktopSourceError("Narrow sourcePaths for \(targetId) to at most \(Self.maxSourceFiles) source files.")
            }
        }
        let symbols = Self.orderedCatalog(desktop.rawValue + "-symbols")
        let toolkit = Self.catalog(desktop.rawValue + "-toolkit")
        var evidence = [String: DesktopSourceEvidence]()
        var findings = [UnifiedAuditFinding]()
        var suppressed = [UnifiedAuditSuppressedItem]()
        var byRule = [String: Int]()
        var scanned = 0
        for url in files.sorted(by: { $0.path < $1.path }) where !url.lastPathComponent.hasSuffix("_test.go") {
            let path = relativePathString(of: url, from: base)
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= Self.maxDesktopFileSize else {
                throw DesktopSourceError("Source file exceeds the 2 MiB desktop scan limit: \(path)")
            }
            let source = try String(contentsOf: url, encoding: .utf8)
            scanned += 1
            for (index, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                let line = raw.prefix(upTo: raw.range(of: "//")?.lowerBound ?? raw.endIndex).trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("/*"), !line.hasPrefix("*") else { continue }
                for symbol in symbols where evidence[symbol] == nil && line.contains(symbol) {
                    evidence[symbol] = DesktopSourceEvidence(symbol: symbol, path: path, line: index + 1)
                }
                let rawGtkWindow = desktop == .gnome && line.contains("gtk.NewApplicationWindow(")
                let allowedRawGtk = rawGtkWindow && raw.contains("faber-allow: raw-gtk-window")
                if allowedRawGtk {
                    suppressed.append(.init(
                        ruleId: "raw-gtk-window",
                        reason: "explicit faber-allow",
                        source: "static",
                        path: path,
                        line: index + 1
                    ))
                    byRule["raw-gtk-window", default: 0] += 1
                }
                let rule: String, message: String, fix: String
                switch faber_desktop_rule_v1(
                    desktop == .gnome, line.contains("gtk.NewApplicationWindow("),
                    raw.contains("faber-allow: raw-gtk-window"), url.pathExtension == "qml",
                    isDesignTokenDefinitionFile(relativePath: path),
                    line.contains(/\bcolor\s*:\s*["']#[0-9a-fA-F]{6}(?:[0-9a-fA-F]{2})?["']/)
                ) {
                case 1:
                    rule = "linux.gnome.adw-window"
                    message = "A raw GTK application window is constructed in the GNOME client."
                    fix = "Use adw.NewApplicationWindow for the Adwaita shell."
                case 2:
                    rule = "linux.kde.semantic-color"
                    message = "A QML color property uses a fixed hex literal."
                    fix = "Use a semantic Kirigami.Theme color."
                default: continue
                }
                guard findings.count < Self.maxFindingsPerCategory else {
                    throw DesktopSourceError("More than \(Self.maxFindingsPerCategory) desktop findings. Narrow sourcePaths.")
                }
                findings.append(.init(ruleId: rule, source: "static", tier: "static", severity: "error",
                                      confidence: "measured", message: message, path: path, line: index + 1, nativeFix: fix))
            }
        }
        let hasToolkitEvidence = evidence.keys.contains { symbol in toolkit.contains { symbol.hasPrefix($0) } }
        let code = faber_desktop_verdict_v1(UInt64(findings.count), hasToolkitEvidence ? 1 : 0)
        let verdict: AuditVerdict
        switch code {
        case 0: verdict = .pass
        case 1: verdict = .fail
        case 2: verdict = .reviewRequired
        default: throw DesktopSourceError("Unknown desktop source audit verdict")
        }
        let exitCode = Int(faber_desktop_exit_v1(code, strict ? 1 : 0))
        let scope = "Built-in \(desktop.title) source checks only. No visual verification or project guideline evaluation."
        return UnifiedAuditReceipt(
            verdict: verdict, exitCode: exitCode, platform: "linux", strict: strict,
            modes: .init(staticEnabled: true, liveEnabled: false, rubricEnabled: false),
            coverageStatus: scanned > 0 ? "STATIC_ONLY_PARTIAL" : "UNMEASURED",
            unmeasuredTiers: scanned > 0 ? ["assets", "runtime"] : ["assets", "runtime", "static"],
            suppressionBudget: .init(
                inlineCount: suppressed.count,
                allowlistCount: 0,
                totalSuppressed: suppressed.count,
                maxAllowed: nil,
                exceeded: false,
                byRule: byRule
            ),
            summary: .init(totalFindings: findings.count, measuredCount: findings.count, inferredCount: 0,
                           advisoryCount: 0, suppressedCount: suppressed.count, filesScanned: scanned, elementsInspected: 0),
            findings: findings, suppressed: suppressed,
            reason: hasToolkitEvidence ? scope : "\(scope) No matching toolkit symbols found.",
            targetId: targetId, desktop: desktop, sourceEvidence: symbols.compactMap { evidence[$0] }
        )
    }
}

private struct DesktopSourceError: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}

extension InProcessStaticAuditor {
    package func auditTarget(at root: URL, platform: FaberPlatform, id: String,
                             desktop: LinuxDesktop?, paths: [String]) throws -> InProcessAuditResult {
        switch faber_desktop_audit_v1(desktop != nil, !paths.isEmpty, false, false) {
        case 0: return try auditProject(at: root, platform: platform)
        case 2:
            guard let desktop else { throw DesktopSourceError("Missing desktop") }
            return try auditClient(at: root, id: id, desktop: desktop, paths: paths)
        default: throw DesktopSourceError("Declare sourcePaths for \(id) in the project manifest.")
        }
    }

    /// Use the same scoped source checks as the CLI. Only scan assets under the
    /// directories validated by auditLinuxDesktop, never the sibling client's tree.
    private func auditClient(at root: URL, id: String, desktop: LinuxDesktop, paths: [String]) throws -> InProcessAuditResult {
        let source = try auditLinuxDesktop(at: root, targetId: id, desktop: desktop, sourcePaths: paths, strict: false)
        let checks = try source.findings.map {
            guard let severity = AuditFinding.Severity(rawValue: $0.severity),
                  let confidence = AuditFinding.Confidence(rawValue: $0.confidence) else {
                throw DesktopSourceError("Invalid desktop finding classification")
            }
            return try AuditFinding(ruleId: $0.ruleId, tier: .static, severity: severity,
                             confidence: confidence, message: $0.message,
                             path: $0.path, line: $0.line, nativeFix: $0.nativeFix)
        }
        var assets: [AuditFinding] = []
        var count = 0
        for path in Set(paths).sorted() {
            let result = try auditAssetBinaries(at: root.appendingPathComponent(path), platform: .linux)
            count += result.filesScanned
            assets += try result.findings.map { finding in
                try AuditFinding(ruleId: finding.ruleId, tier: finding.tier, severity: finding.severity,
                                 confidence: finding.confidence, message: finding.message,
                                 path: finding.path.map { "\(path)/\($0)" }, nativeFix: finding.nativeFix)
            }
        }
        let skip = faber_desktop_audit_v1(true, !paths.isEmpty, source.verdict == .reviewRequired,
                                          assets.contains(where: \.isBlocking)) == 3 ? source.reason : nil
        let receipt = try FaberProtocol.AuditReceipt(platform: .linux, findings: checks + assets, skipReason: skip)
        return InProcessAuditResult(receipt: receipt, sourceFilesScanned: source.summary.filesScanned, assetFilesScanned: count,
                                    staticFindingCount: checks.count, assetFindingCount: assets.count)
    }
}
