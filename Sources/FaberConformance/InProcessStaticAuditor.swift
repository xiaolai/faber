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

/// Pure-Swift, App-Sandbox-safe Static Design-System & Asset-Binary auditor.
/// Evaluates source code and binary image/icon assets directly in-process without spawning Python or CLI helpers.
public struct InProcessStaticAuditor: Sendable {
    private static let ignoredDirectories: Set<String> = [
        ".git", ".build", ".swiftpm", ".wt", "DerivedData", "node_modules",
        "dist", "build", "target", ".next", ".nuxt", "Pods", "Carthage",
        "__pycache__", ".venv", "venv", ".gradle",
    ]

    private static let assetImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "tiff", "tif", "gif",
    ]

    private static let maxSourceFiles = 800
    private static let maxAssetFiles = 400
    private static let maxFindingsPerCategory = 80
    private static let oversizedAssetByteThreshold = 2 * 1024 * 1024 // 2 MB

    public init() {}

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
        let extensions = sourceExtensions(for: platform)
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
                if trimmed.isEmpty || trimmed.hasPrefix("//") || trimmed.hasPrefix("/*") || trimmed.hasPrefix("*") {
                    continue
                }

                // Rule 1: Hardcoded hex color literals outside design token files
                if !isTokenFile, let hexMatch = firstHexColorLiteral(in: trimmed, platform: platform) {
                    if let finding = try? AuditFinding(
                        ruleId: "\(platform.specPlatformID.rawValue).tokens.no-hardcoded-color",
                        tier: .static,
                        severity: .warning,
                        confidence: .measured,
                        message: "Hardcoded color literal '\(hexMatch)' outside design token definitions.",
                        path: relativePath,
                        line: lineNumber,
                        snippet: String(trimmed.prefix(120)),
                        nativeFix: "Use a semantic design token or platform dynamic system color instead of a raw hex literal."
                    ) {
                        findings.append(finding)
                    }
                    continue
                }

                // Rule 2: Apple-specific static HIG checks
                if platform == .macos || platform == .ios {
                    if trimmed.contains(".font(.system(size:") && !trimmed.contains("relativeTo:") {
                        if let finding = try? AuditFinding(
                            ruleId: "\(platform.specPlatformID.rawValue).typography.dynamic-type",
                            tier: .static,
                            severity: .warning,
                            confidence: .measured,
                            message: "Fixed point font size without Dynamic Type scaling.",
                            path: relativePath,
                            line: lineNumber,
                            snippet: String(trimmed.prefix(120)),
                            nativeFix: "Prefer semantic text styles (.body, .callout, .headline) or specify a relativeTo text style."
                        ) {
                            findings.append(finding)
                        }
                    } else if trimmed.contains("WKWebView") || trimmed.contains("import WebKit") {
                        if let finding = try? AuditFinding(
                            ruleId: "\(platform.specPlatformID.rawValue).architecture.native-surface",
                            tier: .static,
                            severity: .warning,
                            confidence: .measured,
                            message: "Embedded WebKit/WKWebView surface detected in native Apple UI target.",
                            path: relativePath,
                            line: lineNumber,
                            snippet: String(trimmed.prefix(120)),
                            nativeFix: "Prefer native SwiftUI/AppKit/UIKit controls for primary application chrome."
                        ) {
                            findings.append(finding)
                        }
                    }
                }

                // Rule 3: Web static accessibility / token checks
                if platform == .web {
                    if trimmed.contains("<img ") && !trimmed.contains("alt=") {
                        if let finding = try? AuditFinding(
                            ruleId: "web.accessibility.img-alt",
                            tier: .static,
                            severity: .error,
                            confidence: .measured,
                            message: "Image element missing required 'alt' attribute.",
                            path: relativePath,
                            line: lineNumber,
                            snippet: String(trimmed.prefix(120)),
                            nativeFix: "Provide descriptive alt text or alt=\"\" for decorative images."
                        ) {
                            findings.append(finding)
                        }
                    } else if trimmed.contains("outline: none") || trimmed.contains("outline:none") {
                        if let finding = try? AuditFinding(
                            ruleId: "web.accessibility.focus-visible",
                            tier: .static,
                            severity: .warning,
                            confidence: .measured,
                            message: "Focus outline removed without a visible replacement.",
                            path: relativePath,
                            line: lineNumber,
                            snippet: String(trimmed.prefix(120)),
                            nativeFix: "Use :focus-visible with a high-contrast focus ring instead of removing focus outlines."
                        ) {
                            findings.append(finding)
                        }
                    }
                }
            }
        }

        return (findings, files.count)
    }

    // MARK: - Asset-Binary Audit

    public func auditAssetBinaries(
        at repoURL: URL,
        platform: FaberPlatform
    ) throws -> (findings: [AuditFinding], filesScanned: Int) {
        let assetExts = Self.assetImageExtensions.union(["svg", "icns"])
        let files = enumerateFiles(under: repoURL, matchingExtensions: assetExts, limit: Self.maxAssetFiles)
        var findings: [AuditFinding] = []

        for fileURL in files {
            guard findings.count < Self.maxFindingsPerCategory else { break }
            let relativePath = relativePathString(of: fileURL, from: repoURL)
            let ext = fileURL.pathExtension.lowercased()

            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let byteSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0

            if byteSize == 0 {
                if let finding = try? AuditFinding(
                    ruleId: "assets.binary.non-empty",
                    tier: .static,
                    severity: .error,
                    confidence: .measured,
                    message: "Asset file is empty (0 bytes).",
                    path: relativePath,
                    nativeFix: "Regenerate or remove the empty asset binary."
                ) {
                    findings.append(finding)
                }
                continue
            }

            if ext == "svg" {
                if let svgText = try? String(contentsOf: fileURL, encoding: .utf8),
                   !svgText.lowercased().contains("<svg") {
                    if let finding = try? AuditFinding(
                        ruleId: "assets.svg.valid-root",
                        tier: .static,
                        severity: .error,
                        confidence: .measured,
                        message: "SVG asset is missing a valid <svg> root element.",
                        path: relativePath,
                        nativeFix: "Export a valid UTF-8 SVG document with an explicit viewBox."
                    ) {
                        findings.append(finding)
                    }
                }
                continue
            }

            if Self.assetImageExtensions.contains(ext) {
                #if canImport(ImageIO)
                guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                      CGImageSourceGetCount(source) > 0,
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = properties[kCGImagePropertyPixelWidth] as? Int,
                      let height = properties[kCGImagePropertyPixelHeight] as? Int,
                      width > 0, height > 0 else {
                    if let finding = try? AuditFinding(
                        ruleId: "assets.binary.decodable-image",
                        tier: .static,
                        severity: .error,
                        confidence: .measured,
                        message: "Raster image asset failed ImageIO decoding or has zero pixel dimensions.",
                        path: relativePath,
                        nativeFix: "Re-export the image as a valid PNG, JPEG, or WebP file."
                    ) {
                        findings.append(finding)
                    }
                    continue
                }

                // Check AppIcon 1024x1024 compliance for AppIcon.appiconset entries
                if relativePath.contains("AppIcon.appiconset") && relativePath.lowercased().contains("1024") {
                    if width != 1024 || height != 1024 {
                        if let finding = try? AuditFinding(
                            ruleId: "assets.appicon.dimensions",
                            tier: .static,
                            severity: .error,
                            confidence: .measured,
                            message: "AppIcon 1024 asset has dimensions \(width)×\(height) instead of 1024×1024.",
                            path: relativePath,
                            nativeFix: "Re-export the AppIcon master using Faber App Icon Lens (⌘4) at exact 1024×1024 pixels."
                        ) {
                            findings.append(finding)
                        }
                    }
                }
                #endif

                if byteSize > Self.oversizedAssetByteThreshold {
                    let mb = Double(byteSize) / (1024.0 * 1024.0)
                    if let finding = try? AuditFinding(
                        ruleId: "assets.binary.size-budget",
                        tier: .static,
                        severity: .warning,
                        confidence: .measured,
                        message: String(format: "Raster asset is %.1f MB (exceeds 2.0 MB bundle budget).", mb),
                        path: relativePath,
                        nativeFix: "Compress or resize the asset before shipping in production bundles."
                    ) {
                        findings.append(finding)
                    }
                }
            }
        }

        return (findings, files.count)
    }

    // MARK: - Helpers

    private func sourceExtensions(for platform: FaberPlatform) -> Set<String> {
        switch platform {
        case .macos, .ios:
            return ["swift"]
        case .android:
            return ["kt", "kts", "xml"]
        case .harmony:
            return ["ets", "ts"]
        case .windows:
            return ["xaml", "cs", "cpp"]
        case .linux:
            return ["rs", "py", "c", "vala", "ui"]
        case .web:
            return ["tsx", "jsx", "ts", "css", "scss", "html", "vue", "svelte"]
        }
    }

    private func isDesignTokenDefinitionFile(relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        return lower.contains("token")
            || lower.contains("theme")
            || lower.contains("palette")
            || lower.contains("metrics")
            || lower.contains("colors")
            || lower.contains("designsystem")
    }

    private func firstHexColorLiteral(in line: String, platform: FaberPlatform) -> String? {
        // Match #RRGGBB or #RRGGBBAA in quotes or CSS properties
        let pattern = #"#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let range = Range(match.range, in: line) else {
            return nil
        }
        // Avoid false positives on Swift #if / URL anchors without hex
        if platform == .macos || platform == .ios {
            guard line.contains("\"") || line.contains("Color") else { return nil }
        }
        return String(line[range])
    }

    private func enumerateFiles(
        under root: URL,
        matchingExtensions extensions: Set<String>,
        limit: Int
    ) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [URL] = []
        results.reserveCapacity(min(limit, 128))
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey]),
               values.isDirectory == true {
                if Self.ignoredDirectories.contains(fileURL.lastPathComponent) {
                    enumerator.skipDescendants()
                }
                continue
            }
            if extensions.contains(fileURL.pathExtension.lowercased()) {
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
