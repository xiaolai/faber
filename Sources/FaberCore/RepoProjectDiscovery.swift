import FaberProtocol
import Foundation

// MARK: - Rich Target Discovery & Repair Diff Models

public struct DiscoveredTargetInfo: Codable, Equatable, Sendable {
    public let targetID: String
    public let platform: String
    public let app: String?
    public let detectedPort: Int?
    public let staticDir: String?
    public let serve: FaberManifest.Serve?
    public let sourcePaths: [String]
    public let desktop: String?
    public let toolkit: String?
    public let evidenceFiles: [String]
}

public struct ProjectFinding: Codable, Equatable, Sendable {
    public let code: String
    public let severity: String
    public let platform: String?
    public let targetID: String?
    public let message: String
    public let suggestedFix: String?
    public let autoFixable: Bool
}

public struct RepoProjectReport: Codable, Equatable, Sendable {
    public let repoPath: String
    public let faberYamlPath: String
    public let exists: Bool
    public let loadStatus: String
    public let quarantinedPlatforms: [String]
    public let findings: [ProjectFinding]
    public let discoveredTargets: [DiscoveredTargetInfo]
    public let hasChanges: Bool
    public let diffPreview: String
    public let proposedYaml: String
    public let wroteFile: Bool
    public let backupPath: String?
}

struct RepoTargetDiscoverySnapshot: Sendable {
    var appIDs: [FaberPlatform: String] = [:]
    var evidenceByPlatform: [FaberPlatform: [String]] = [:]
    var linuxPackageName: String?
    var linuxToolkitHints: Set<String> = []
    var webDetectedPort: Int?
    var webPackageDir: String?
    var webHasDevScript: Bool = false
    var webStaticDir: String?
    var webIsNextJS: Bool = false
    var discoveredTargets: [DiscoveredTargetInfo] = []
}

enum RepoProjectDiscovery {
    private static let maxReadBytes = 256 * 1024

    private static let pbxBundleIDRegex = try! NSRegularExpression(pattern: #"PRODUCT_BUNDLE_IDENTIFIER\s*=\s*"?([A-Za-z0-9._-]+)"?\s*;"#)
    private static let plistBundleIDRegex = try! NSRegularExpression(pattern: #"<key>\s*CFBundleIdentifier\s*</key>\s*<string>\s*([A-Za-z0-9._-]+)\s*</string>"#)
    private static let gradleAppIDRegex = try! NSRegularExpression(pattern: #"\bapplicationId\s*(?:=\s*)?["']([A-Za-z0-9._-]+)["']"#)
    private static let gradleNamespaceRegex = try! NSRegularExpression(pattern: #"\bnamespace\s*(?:=\s*)?["']([A-Za-z0-9._-]+)["']"#)
    private static let androidManifestPkgRegex = try! NSRegularExpression(pattern: #"\bpackage\s*=\s*["']([A-Za-z0-9._-]+)["']"#)
    private static let harmonyBundleRegex = try! NSRegularExpression(pattern: #""bundleName"\s*:\s*"([A-Za-z0-9._-]+)""#)
    private static let csprojAssemblyRegex = try! NSRegularExpression(pattern: #"<AssemblyName>\s*([^<\s$]+)\s*</AssemblyName>"#)
    private static let appxExecutableRegex = try! NSRegularExpression(pattern: #"\bExecutable="([^"$]+\.exe)""#)
    private static let appxIdentityRegex = try! NSRegularExpression(pattern: #"<Identity[^>]*\bName="([A-Za-z0-9._-]+)""#)
    private static let cargoPackageNameRegex = try! NSRegularExpression(pattern: #"(?ms)^\[package\].*?^\s*name\s*=\s*"([A-Za-z0-9._-]+)""#)
    private static let portFlagRegex = try! NSRegularExpression(pattern: #"(?:--port(?:=|\s+)|-p\s+)(\d{2,5})\b"#)
    private static let vitePortRegex = try! NSRegularExpression(pattern: #"(?m)\bport\s*:\s*(\d{2,5})\b"#)

    struct FileEntry {
        let relativePath: String
        let url: URL
    }

    static func discover(
        files: [FileEntry],
        platforms: Set<FaberPlatform>,
        sourcePaths: [FaberPlatform: [String]],
        repoURL: URL? = nil
    ) -> RepoTargetDiscoverySnapshot {
        var snap = RepoTargetDiscoverySnapshot()
        var androidNamespaceFallback: String?
        var androidManifestFallback: String?
        var webPackageDirs = Set<String>()
        var webStaticCandidates: [String] = []
        var macBundleCandidates: [String] = []
        var iosBundleCandidates: [String] = []
        var winAppxIdentityFallback: String?

        func recordEvidence(_ platform: FaberPlatform, _ rel: String) {
            var list = snap.evidenceByPlatform[platform] ?? []
            if !list.contains(rel) {
                list.append(rel)
                snap.evidenceByPlatform[platform] = list.sorted()
            }
        }

        for entry in files {
            let rel = entry.relativePath
            let lowerRel = rel.lowercased()
            let name = entry.url.lastPathComponent
            let lowerName = name.lowercased()
            let ext = entry.url.pathExtension.lowercased()
            let dir = (rel as NSString).deletingLastPathComponent
            let topDir = rel.split(separator: "/").count > 1 ? String(rel.split(separator: "/")[0]) : nil

            if lowerName == "project.yml", let text = readSmallText(at: entry.url) {
                let parsed = parseProjectYmlBundleIDs(from: text)
                if let mac = parsed.macos { macBundleCandidates.append(mac); recordEvidence(.macos, rel) }
                if let ios = parsed.ios { iosBundleCandidates.append(ios); recordEvidence(.ios, rel) }
            } else if ext == "xcodeproj" {
                let pbxURL = entry.url.appendingPathComponent("project.pbxproj")
                if let text = readSmallText(at: pbxURL) {
                    let ids = allMatches(pbxBundleIDRegex, in: text).filter { !isTestIdentifier($0) }
                    let isIOS = lowerRel.contains("ios") || text.contains("IPHONEOS_DEPLOYMENT_TARGET")
                    let isMac = lowerRel.contains("mac") || text.contains("MACOSX_DEPLOYMENT_TARGET")
                    for id in ids {
                        if isIOS && !isMac {
                            iosBundleCandidates.append(id); recordEvidence(.ios, rel)
                        } else if isMac && !isIOS {
                            macBundleCandidates.append(id); recordEvidence(.macos, rel)
                        } else {
                            macBundleCandidates.append(id); iosBundleCandidates.append(id)
                            recordEvidence(.macos, rel); recordEvidence(.ios, rel)
                        }
                    }
                }
            } else if name == "Info.plist", !lowerRel.contains("tests/"), let text = readSmallText(at: entry.url) {
                if let id = firstMatch(plistBundleIDRegex, in: text), !isTestIdentifier(id) {
                    if lowerRel.contains("ios") {
                        iosBundleCandidates.append(id); recordEvidence(.ios, rel)
                    } else if lowerRel.contains("mac") {
                        macBundleCandidates.append(id); recordEvidence(.macos, rel)
                    } else {
                        macBundleCandidates.append(id); recordEvidence(.macos, rel)
                    }
                }
            } else if (lowerName == "build.gradle.kts" || lowerName == "build.gradle"),
                      !lowerRel.contains("androidtest"),
                      let text = readSmallText(at: entry.url) {
                if let appID = firstMatch(gradleAppIDRegex, in: text) {
                    snap.appIDs[.android] = appID
                    recordEvidence(.android, rel)
                } else if androidNamespaceFallback == nil, let ns = firstMatch(gradleNamespaceRegex, in: text) {
                    androidNamespaceFallback = ns
                    recordEvidence(.android, rel)
                }
            } else if name == "AndroidManifest.xml", !lowerRel.contains("test/"), let text = readSmallText(at: entry.url) {
                if androidManifestFallback == nil, let pkg = firstMatch(androidManifestPkgRegex, in: text) {
                    androidManifestFallback = pkg
                    recordEvidence(.android, rel)
                }
            } else if lowerName == "app.json5", let text = readSmallText(at: entry.url) {
                if let bundle = firstMatch(harmonyBundleRegex, in: text) {
                    snap.appIDs[.harmony] = bundle
                    recordEvidence(.harmony, rel)
                }
            } else if ext == "csproj", !lowerName.contains("test"), let text = readSmallText(at: entry.url) {
                let rawExe: String
                if let asm = firstMatch(csprojAssemblyRegex, in: text) {
                    rawExe = asm.lowercased().hasSuffix(".exe") ? asm : "\(asm).exe"
                } else {
                    let stem = entry.url.deletingPathExtension().lastPathComponent
                    rawExe = "\(stem).exe"
                }
                if snap.appIDs[.windows] == nil {
                    snap.appIDs[.windows] = rawExe
                    recordEvidence(.windows, rel)
                }
            } else if lowerName == "package.appxmanifest", let text = readSmallText(at: entry.url) {
                if let exe = firstMatch(appxExecutableRegex, in: text) {
                    snap.appIDs[.windows] = exe
                    recordEvidence(.windows, rel)
                } else if winAppxIdentityFallback == nil, let id = firstMatch(appxIdentityRegex, in: text) {
                    winAppxIdentityFallback = id
                    recordEvidence(.windows, rel)
                }
            } else if name == "Cargo.toml", lowerRel.contains("linux"), let text = readSmallText(at: entry.url) {
                if snap.linuxPackageName == nil, let pkg = firstMatch(cargoPackageNameRegex, in: text) {
                    snap.linuxPackageName = pkg
                    snap.appIDs[.linux] = pkg
                    recordEvidence(.linux, rel)
                }
                let lower = text.lowercased()
                if lower.contains("gtk4") || lower.contains("gtk-rs") { snap.linuxToolkitHints.insert("gtk") }
                if lower.contains("libadwaita") || lower.contains("adw") { snap.linuxToolkitHints.insert("libadwaita") }
                if lower.contains("qt") { snap.linuxToolkitHints.insert("qt") }
                if lower.contains("kirigami") { snap.linuxToolkitHints.insert("kirigami") }
            } else if name == "CMakeLists.txt", lowerRel.contains("linux"), let text = readSmallText(at: entry.url) {
                let lower = text.lowercased()
                if lower.contains("gtk4") || lower.contains("gtk-4") { snap.linuxToolkitHints.insert("gtk") }
                if lower.contains("libadwaita") || lower.contains("adwaita-1") { snap.linuxToolkitHints.insert("libadwaita") }
                if lower.contains("qt6") || lower.contains("qt5") { snap.linuxToolkitHints.insert("qt") }
                if lower.contains("kirigami") { snap.linuxToolkitHints.insert("kirigami") }
                recordEvidence(.linux, rel)
            } else if lowerName == "package.json", let data = readSmallData(at: entry.url),
                      let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                let scripts = (obj["scripts"] as? [String: String]) ?? [:]
                let deps = ((obj["dependencies"] as? [String: Any]) ?? [:])
                    .merging((obj["devDependencies"] as? [String: Any]) ?? [:]) { a, _ in a }
                let isWebPkg = deps.keys.contains(where: { ["vite", "next", "react", "vue", "svelte", "astro"].contains($0) })
                    || scripts.values.contains(where: { $0.lowercased().contains("vite") || $0.lowercased().contains("next") || $0.lowercased().contains("dev") })
                if isWebPkg {
                    let pkgDir = dir.isEmpty ? "." : dir
                    webPackageDirs.insert(pkgDir)
                    if snap.webPackageDir == nil || pkgDir == "web" {
                        snap.webPackageDir = pkgDir == "." ? nil : pkgDir
                        if deps.keys.contains("next") || (scripts["dev"]?.lowercased().contains("next") == true) {
                            snap.webIsNextJS = true
                        }
                        if scripts["dev"] != nil {
                            snap.webHasDevScript = true
                        }
                        if let port = extractPort(from: scripts["dev"]) ?? extractPort(from: scripts["preview"]) {
                            snap.webDetectedPort = port
                        }
                        recordEvidence(.web, rel)
                    }
                }
            } else if lowerName.hasPrefix("vite.config."), let text = readSmallText(at: entry.url) {
                if snap.webDetectedPort == nil, let port = extractVitePort(from: text) {
                    snap.webDetectedPort = port
                    recordEvidence(.web, rel)
                }
            } else if lowerName == "index.html" {
                let allowedTop = topDir == nil || ["web", "site", "docs", "public"].contains(topDir!.lowercased())
                if allowedTop {
                    webStaticCandidates.append(rel)
                }
            }
        }

        if snap.appIDs[.macos] == nil, let mac = macBundleCandidates.first { snap.appIDs[.macos] = mac }
        if snap.appIDs[.ios] == nil, let ios = iosBundleCandidates.first { snap.appIDs[.ios] = ios }
        if snap.appIDs[.android] == nil {
            snap.appIDs[.android] = androidNamespaceFallback ?? androidManifestFallback
        }
        if snap.appIDs[.windows] == nil {
            snap.appIDs[.windows] = winAppxIdentityFallback
        }

        // Also probe known static output dirs (`<webRoot>/dist/index.html`) directly because
        // `collectFiles` skips `dist/` to avoid scanning minified bundles for source tokens.
        if let repoURL {
            let fm = FileManager.default
            for candidateRoot in ["web", "site", "docs", "public", "."] {
                let relDist = candidateRoot == "." ? "dist/index.html" : "\(candidateRoot)/dist/index.html"
                let distIndexURL = repoURL.appendingPathComponent(relDist)
                if let vals = try? distIndexURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                   vals.isSymbolicLink != true,
                   vals.isRegularFile == true,
                   fm.fileExists(atPath: distIndexURL.path),
                   !webStaticCandidates.contains(relDist) {
                    webStaticCandidates.append(relDist)
                }
            }
        }

        // Static site detection (e.g., `web/dist/index.html` or `web/index.html` with NO `package.json`).
        let sortedStatic = webStaticCandidates.sorted { lhs, rhs in
            let lDist = lhs.contains("/dist/") || lhs.hasPrefix("dist/")
            let rDist = rhs.contains("/dist/") || rhs.hasPrefix("dist/")
            if lDist != rDist { return lDist }
            return lhs < rhs
        }
        for candidate in sortedStatic {
            let parentDir = (candidate as NSString).deletingLastPathComponent
            let candidateTop = candidate.split(separator: "/").count > 1 ? String(candidate.split(separator: "/")[0]) : "."
            if webPackageDirs.contains(candidateTop) || webPackageDirs.contains(parentDir) {
                continue
            }
            if snap.webPackageDir == nil && !webPackageDirs.contains(".") {
                snap.webStaticDir = parentDir.isEmpty ? "." : parentDir
                recordEvidence(.web, candidate)
                break
            }
        }

        var allPlatforms = platforms
        if snap.webStaticDir != nil || snap.webPackageDir != nil {
            allPlatforms.insert(.web)
        }
        for platform in snap.appIDs.keys {
            allPlatforms.insert(platform)
        }

        let ordered = FaberPlatform.allCases.filter { allPlatforms.contains($0) }
        snap.discoveredTargets = ordered.map { platform in
            var app = snap.appIDs[platform]
            var detectedPort: Int?
            var staticDir: String?
            var serve: FaberManifest.Serve?
            var paths = sourcePaths[platform] ?? []

            if platform == .web {
                if let sDir = snap.webStaticDir {
                    staticDir = sDir
                    detectedPort = nil
                    app = "http://127.0.0.1:4173"
                    serve = FaberManifest.Serve(
                        argv: [FaberManifest.Serve.staticSentinel, sDir],
                        cwd: nil,
                        readyUrl: "http://127.0.0.1:4173/",
                        startupTimeoutMs: 5000,
                        stopOnClose: true
                    )
                    if paths.isEmpty {
                        let top = sDir.split(separator: "/").first.map(String.init)
                        if let top, top != "." { paths = [top] }
                    }
                } else {
                    let port = snap.webDetectedPort ?? (snap.webIsNextJS ? 3000 : 5173)
                    detectedPort = snap.webDetectedPort
                    app = "http://127.0.0.1:\(port)"
                    if snap.webHasDevScript {
                        serve = FaberManifest.Serve(
                            argv: ["npm", "run", "dev"],
                            cwd: snap.webPackageDir,
                            readyUrl: "http://127.0.0.1:\(port)/",
                            startupTimeoutMs: 15000,
                            stopOnClose: true
                        )
                    }
                }
            }

            return DiscoveredTargetInfo(
                targetID: platform.rawValue,
                platform: platform.rawValue,
                app: app,
                detectedPort: detectedPort,
                staticDir: staticDir,
                serve: serve,
                sourcePaths: paths,
                desktop: nil,
                toolkit: nil,
                evidenceFiles: snap.evidenceByPlatform[platform] ?? []
            )
        }
        return snap
    }

    // MARK: - Non-Destructive Repair Diff Engine

    static func computeRepair(
        originalYaml: String,
        loadResult: ManifestLoadResult,
        discovery: RepoTargetDiscoverySnapshot
    ) -> (proposedYaml: String, findings: [ProjectFinding]) {
        var text = originalYaml
        var findings: [ProjectFinding] = []
        let manifest = loadResult.manifest

        // 1. Quarantined platform era repairs (e.g., mochie linux missing libadwaita).
        for (platform, diag) in loadResult.quarantinedPlatforms.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
            findings.append(ProjectFinding(
                code: diag.code,
                severity: "error",
                platform: platform.rawValue,
                targetID: nil,
                message: diag.message,
                suggestedFix: diag.remediation,
                autoFixable: diag.suggestedPatchPath != nil && diag.suggestedPatchValue != nil
            ))
            if let patchPath = diag.suggestedPatchPath,
               let patchValue = diag.suggestedPatchValue {
                let segments = patchPath.split(separator: ".").map(String.init)
                if segments.count == 3, segments[0] == "platforms", segments[1] == platform.rawValue {
                    text = patchPlatformEraField(in: text, platformKey: platform.rawValue, field: segments[2], value: patchValue)
                }
            }
        }

        // 2. Compare declared targets against discovered bundle IDs, ports, and serve hooks.
        let rawTargetKeys = existingTargetKeys(in: originalYaml)
        for info in discovery.discoveredTargets {
            guard let platform = FaberPlatform(rawValue: info.platform) else { continue }
            let matchingTargets = manifest.targets.filter { $0.value.platform == platform }

            if matchingTargets.isEmpty {
                // Do not duplicate targets that already exist in raw YAML under a quarantined platform.
                if loadResult.quarantinedPlatforms[platform] != nil || rawTargetKeys.contains(info.targetID) {
                    continue
                }
                let desc = info.app.map { " (\($0))" } ?? ""
                findings.append(ProjectFinding(
                    code: "UNDECLARED_REPO_TARGETS",
                    severity: "warning",
                    platform: info.platform,
                    targetID: info.targetID,
                    message: "Discovered '\(info.platform)' target on disk\(desc), but it is not declared under targets: in faber.yaml.",
                    suggestedFix: "Add targets.\(info.targetID) to faber.yaml.",
                    autoFixable: true
                ))
                text = appendMissingTarget(in: text, info: info)
                continue
            }

            for (targetID, target) in matchingTargets.sorted(by: { $0.key < $1.key }) {
                if platform == .web {
                    // Check port mismatch (e.g., faber.yaml :5173 vs web/package.json vite --port 4173).
                    if let detectedPort = info.detectedPort,
                       let currentApp = target.app,
                       let currentURL = URLComponents(string: currentApp),
                       let currentPort = currentURL.port,
                       currentPort != detectedPort {
                        let correctedURL = replacePort(in: currentApp, from: currentPort, to: detectedPort)
                        findings.append(ProjectFinding(
                            code: "PORT_MISMATCH",
                            severity: "warning",
                            platform: "web",
                            targetID: targetID,
                            message: "targets.\(targetID).app uses port :\(currentPort), but project web config uses :\(detectedPort).",
                            suggestedFix: "Update targets.\(targetID).app to \(correctedURL).",
                            autoFixable: true
                        ))
                        text = patchTargetField(in: text, targetID: targetID, field: "app", value: correctedURL)
                    }
                    // Check missing serve: hook for static web/dist or package.json dev server.
                    if target.serve == nil, let serve = info.serve {
                        let reason = info.staticDir.map { "static site '\($0)' (no package.json)" } ?? "package.json dev script"
                        let effectiveServe: FaberManifest.Serve
                        if info.staticDir != nil, let existingURL = target.app, existingURL.hasPrefix("http://") {
                            let ready = existingURL.hasSuffix("/") ? existingURL : existingURL + "/"
                            effectiveServe = FaberManifest.Serve(
                                argv: serve.argv,
                                cwd: serve.cwd,
                                readyUrl: ready,
                                startupTimeoutMs: serve.startupTimeoutMs,
                                stopOnClose: serve.stopOnClose
                            )
                        } else {
                            effectiveServe = serve
                        }
                        findings.append(ProjectFinding(
                            code: "NO_DEV_SERVER_HOOK",
                            severity: "info",
                            platform: "web",
                            targetID: targetID,
                            message: "targets.\(targetID) has no serve: hook; detected \(reason).",
                            suggestedFix: "Add optional targets.\(targetID).serve loopback hook.",
                            autoFixable: true
                        ))
                        text = patchTargetServe(in: text, targetID: targetID, serve: effectiveServe)
                    }
                } else if (target.app == nil || target.app?.isEmpty == true), let discoveredApp = info.app {
                    findings.append(ProjectFinding(
                        code: "MISSING_APP_ID",
                        severity: "warning",
                        platform: info.platform,
                        targetID: targetID,
                        message: "targets.\(targetID) is missing 'app:'; discovered '\(discoveredApp)' from \(info.evidenceFiles.first ?? "project files").",
                        suggestedFix: "Set targets.\(targetID).app to \"\(discoveredApp)\".",
                        autoFixable: true
                    ))
                    text = patchTargetField(in: text, targetID: targetID, field: "app", value: discoveredApp)
                }
            }
        }

        // Validate final YAML; if patching produced an invalid manifest, fall back to original.
        if text != originalYaml {
            if (try? FaberManifest.parse(yaml: text)) == nil {
                // Allow partial validity only if original itself wasn't strictly valid and the new one reduced quarantines.
                let origQ = loadResult.quarantinedPlatforms.count
                if let res = try? FaberManifest.parseResilient(yaml: text), res.quarantinedPlatforms.count < origQ {
                    return (text, findings)
                }
                return (originalYaml, findings)
            }
        }
        return (text, findings)
    }

    // MARK: - Minimal Line-Based Unified Diff

    static func unifiedDiff(oldText: String, newText: String, path: String = "faber.yaml") -> String {
        if oldText == newText { return "" }
        let oldLines = oldText.isEmpty ? [] : oldText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let newLines = newText.isEmpty ? [] : newText.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let headerOld = oldText.isEmpty ? "/dev/null" : "a/\(path)"
        let headerNew = "b/\(path)"
        var out: [String] = ["--- \(headerOld)", "+++ \(headerNew)"]

        // LCS diff bounded for small manifest files (faber.yaml is typically < 500 lines).
        let m = oldLines.count
        let n = newLines.count
        if m == 0 {
            out.append("@@ -0,0 +1,\(n) @@")
            for line in newLines { out.append("+\(line)") }
            return out.joined(separator: "\n") + "\n"
        }
        if m * n > 250_000 {
            out.append("@@ -1,\(m) +1,\(n) @@")
            for line in oldLines { out.append("-\(line)") }
            for line in newLines { out.append("+\(line)") }
            return out.joined(separator: "\n") + "\n"
        }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                if oldLines[i] == newLines[j] {
                    dp[i][j] = dp[i + 1][j + 1] + 1
                } else {
                    dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                }
            }
        }
        out.append("@@ -1,\(m) +1,\(n) @@")
        var i = 0
        var j = 0
        while i < m && j < n {
            if oldLines[i] == newLines[j] {
                out.append(" \(oldLines[i])")
                i += 1; j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                out.append("-\(oldLines[i])")
                i += 1
            } else {
                out.append("+\(newLines[j])")
                j += 1
            }
        }
        while i < m { out.append("-\(oldLines[i])"); i += 1 }
        while j < n { out.append("+\(newLines[j])"); j += 1 }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: - Targeted Text Patchers (Comment-Preserving)

    private static func existingTargetKeys(in yaml: String) -> Set<String> {
        var keys = Set<String>()
        var inTargets = false
        for line in yaml.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            if indent == 0 {
                inTargets = (trimmed == "targets:")
                continue
            }
            if inTargets && indent == 2, let colon = trimmed.firstIndex(of: ":") {
                let key = String(trimmed[..<colon]).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
                if !key.isEmpty { keys.insert(key) }
            }
        }
        return keys
    }

    private static func patchPlatformEraField(in yaml: String, platformKey: String, field: String, value: String) -> String {
        var lines = yaml.components(separatedBy: "\n")
        var inPlatforms = false
        for idx in lines.indices {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix(while: { $0 == " " }).count
            if indent == 0 {
                inPlatforms = (trimmed == "platforms:")
                continue
            }
            guard inPlatforms else { continue }
            if indent == 2 && trimmed.hasPrefix("\(platformKey):") {
                // Inline flow mapping: `  linux: { gtk: "4.16" }`
                if let openBrace = line.firstIndex(of: "{"), let closeBrace = line.lastIndex(of: "}"), openBrace < closeBrace {
                    let inner = line[line.index(after: openBrace)..<closeBrace].trimmingCharacters(in: .whitespaces)
                    if inner.contains("\(field):") { return yaml }
                    let insertion = inner.isEmpty ? "\(field): \"\(value)\"" : "\(inner), \(field): \"\(value)\""
                    lines[idx] = String(line[...openBrace]) + " " + insertion + " }"
                    return lines.joined(separator: "\n")
                }
                // Block mapping: insert child key after `  linux:`
                let insertIdx = idx + 1
                var scan = insertIdx
                while scan < lines.count {
                    let sub = lines[scan]
                    let subTrim = sub.trimmingCharacters(in: .whitespaces)
                    let subIndent = sub.prefix(while: { $0 == " " }).count
                    if subTrim.isEmpty || subTrim.hasPrefix("#") { scan += 1; continue }
                    if subIndent <= 2 { break }
                    if subTrim.hasPrefix("\(field):") { return yaml }
                    scan += 1
                }
                lines.insert("    \(field): \"\(value)\"", at: insertIdx)
                return lines.joined(separator: "\n")
            }
        }
        return yaml
    }

    private static func patchTargetField(in yaml: String, targetID: String, field: String, value: String) -> String {
        var lines = yaml.components(separatedBy: "\n")
        var inTargets = false
        for idx in lines.indices {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix(while: { $0 == " " }).count
            if indent == 0 {
                inTargets = (trimmed == "targets:")
                continue
            }
            guard inTargets else { continue }
            if indent == 2 && trimmed.hasPrefix("\(targetID):") {
                // Inline flow mapping
                if let openBrace = line.firstIndex(of: "{"), let closeBrace = line.lastIndex(of: "}"), openBrace < closeBrace {
                    let inner = String(line[line.index(after: openBrace)..<closeBrace])
                    let pattern = try! NSRegularExpression(pattern: #"\b"# + NSRegularExpression.escapedPattern(for: field) + #"\s*:\s*("[^"]*"|'[^']*'|[^,}]+)"#)
                    let nsRange = NSRange(inner.startIndex..<inner.endIndex, in: inner)
                    if pattern.firstMatch(in: inner, range: nsRange) != nil {
                        let safeTemplate = NSRegularExpression.escapedTemplate(for: "\(field): \"\(value)\"")
                        let replaced = pattern.stringByReplacingMatches(in: inner, range: nsRange, withTemplate: safeTemplate)
                        lines[idx] = String(line[...openBrace]) + replaced + String(line[closeBrace...])
                    } else {
                        let clean = inner.trimmingCharacters(in: .whitespaces)
                        let updated = clean.isEmpty ? " \(field): \"\(value)\" " : " \(clean), \(field): \"\(value)\" "
                        lines[idx] = String(line[...openBrace]) + updated + "}"
                    }
                    return lines.joined(separator: "\n")
                }
                // Block mapping
                var scan = idx + 1
                while scan < lines.count {
                    let sub = lines[scan]
                    let subTrim = sub.trimmingCharacters(in: .whitespaces)
                    let subIndent = sub.prefix(while: { $0 == " " }).count
                    if subTrim.isEmpty || subTrim.hasPrefix("#") { scan += 1; continue }
                    if subIndent <= 2 { break }
                    if subIndent == 4 && subTrim.hasPrefix("\(field):") {
                        lines[scan] = "    \(field): \(RepoInitAnalyzer.yamlQuoted(value))"
                        return lines.joined(separator: "\n")
                    }
                    scan += 1
                }
                lines.insert("    \(field): \(RepoInitAnalyzer.yamlQuoted(value))", at: idx + 1)
                return lines.joined(separator: "\n")
            }
        }
        return yaml
    }

    private static func patchTargetServe(in yaml: String, targetID: String, serve: FaberManifest.Serve) -> String {
        var lines = yaml.components(separatedBy: "\n")
        var inTargets = false
        for idx in lines.indices {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix(while: { $0 == " " }).count
            if indent == 0 {
                inTargets = (trimmed == "targets:")
                continue
            }
            guard inTargets else { continue }
            if indent == 2 && trimmed.hasPrefix("\(targetID):") {
                var serveLines: [String] = []
                serveLines.append("    serve:")
                let argvList = serve.argv.map { RepoInitAnalyzer.yamlQuoted($0) }.joined(separator: ", ")
                serveLines.append("      argv: [\(argvList)]")
                if let cwd = serve.cwd {
                    serveLines.append("      cwd: \(RepoInitAnalyzer.yamlQuoted(cwd))")
                }
                if let readyUrl = serve.readyUrl {
                    serveLines.append("      readyUrl: \(RepoInitAnalyzer.yamlQuoted(readyUrl))")
                }
                if let timeout = serve.startupTimeoutMs {
                    serveLines.append("      startupTimeoutMs: \(timeout)")
                }
                if let stop = serve.stopOnClose {
                    serveLines.append("      stopOnClose: \(stop ? "true" : "false")")
                }

                // If inline flow target (`  web: { platform: web, app: "..." }`), expand cleanly to block mapping.
                if let openBrace = line.firstIndex(of: "{"), let closeBrace = line.lastIndex(of: "}"), openBrace < closeBrace {
                    let inner = line[line.index(after: openBrace)..<closeBrace].trimmingCharacters(in: .whitespaces)
                    if inner.contains("serve:") { return yaml }
                    let expandedPairs = splitTopLevelCommas(inner)
                    lines.remove(at: idx)
                    var replacement = ["  \(targetID):"]
                    for pair in expandedPairs where !pair.isEmpty {
                        replacement.append("    \(pair)")
                    }
                    replacement.append(contentsOf: serveLines)
                    lines.insert(contentsOf: replacement, at: idx)
                    return lines.joined(separator: "\n")
                }

                var scan = idx + 1
                var insertAt = idx + 1
                while scan < lines.count {
                    let sub = lines[scan]
                    let subTrim = sub.trimmingCharacters(in: .whitespaces)
                    let subIndent = sub.prefix(while: { $0 == " " }).count
                    if subTrim.isEmpty || subTrim.hasPrefix("#") { scan += 1; continue }
                    if subIndent <= 2 { break }
                    if subIndent == 4 && subTrim.hasPrefix("serve:") { return yaml }
                    insertAt = scan + 1
                    scan += 1
                }
                lines.insert(contentsOf: serveLines, at: insertAt)
                return lines.joined(separator: "\n")
            }
        }
        return yaml
    }

    private static func appendMissingTarget(in yaml: String, info: DiscoveredTargetInfo) -> String {
        var lines = yaml.components(separatedBy: "\n")
        guard let targetsIdx = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "targets:" && !$0.hasPrefix(" ") }) else {
            return yaml
        }
        var insertAt = targetsIdx + 1
        while insertAt < lines.count {
            let line = lines[insertAt]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                insertAt += 1
                continue
            }
            if !line.hasPrefix(" ") { break }
            insertAt += 1
        }
        // Back up past trailing blank lines inside targets section.
        while insertAt > targetsIdx + 1 && lines[insertAt - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            insertAt -= 1
        }
        var block: [String] = [
            "  \(info.targetID):",
            "    platform: \(info.platform)",
        ]
        if let app = info.app {
            block.append("    app: \(RepoInitAnalyzer.yamlQuoted(app))")
        }
        if !info.sourcePaths.isEmpty {
            block.append("    sourcePaths: [\(info.sourcePaths.map(RepoInitAnalyzer.yamlQuoted).joined(separator: ", "))]")
        }
        let posture = (info.platform == "ios" || info.platform == "android" || info.platform == "harmony") ? "phone" : "desktop"
        block.append("    posture: \(posture)")
        if info.platform == "web" {
            block.append("    viewport: [1440, 900]")
        }
        if let serve = info.serve {
            let argvList = serve.argv.map(RepoInitAnalyzer.yamlQuoted).joined(separator: ", ")
            block.append("    serve:")
            block.append("      argv: [\(argvList)]")
            if let cwd = serve.cwd { block.append("      cwd: \(RepoInitAnalyzer.yamlQuoted(cwd))") }
            if let readyUrl = serve.readyUrl { block.append("      readyUrl: \(RepoInitAnalyzer.yamlQuoted(readyUrl))") }
            if let timeout = serve.startupTimeoutMs { block.append("      startupTimeoutMs: \(timeout)") }
            if let stop = serve.stopOnClose { block.append("      stopOnClose: \(stop ? "true" : "false")") }
        }
        lines.insert(contentsOf: block, at: insertAt)
        return lines.joined(separator: "\n")
    }

    // MARK: - Extractors

    private static func parseProjectYmlBundleIDs(from text: String) -> (macos: String?, ios: String?) {
        var macID: String?
        var iosID: String?
        var globalPrefix: String?
        var currentTargetIsMac = false
        var currentTargetIsIOS = false
        var currentTargetName: String?
        var inTargets = false
        var targetIndent: Int?

        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let indent = line.prefix(while: { $0 == " " }).count
            if indent == 0 {
                inTargets = (trimmed == "targets:")
                targetIndent = nil
                currentTargetName = nil
                currentTargetIsMac = false
                currentTargetIsIOS = false
                if trimmed.hasPrefix("bundleIdPrefix:") {
                    globalPrefix = cleanYAMLScalar(String(trimmed.dropFirst("bundleIdPrefix:".count)))
                }
                continue
            }
            if inTargets {
                if targetIndent == nil || indent == targetIndent {
                    if trimmed.hasSuffix(":") && !trimmed.contains(" ") {
                        targetIndent = indent
                        currentTargetName = String(trimmed.dropLast())
                        currentTargetIsMac = false
                        currentTargetIsIOS = false
                        continue
                    }
                }
                if trimmed.hasPrefix("platform:") {
                    let plat = cleanYAMLScalar(String(trimmed.dropFirst("platform:".count)))?.lowercased()
                    if plat == "macos" { currentTargetIsMac = true }
                    if plat == "ios" { currentTargetIsIOS = true }
                }
                if trimmed.hasPrefix("PRODUCT_BUNDLE_IDENTIFIER:") {
                    if let name = currentTargetName, !isTestIdentifier(name),
                       let id = cleanYAMLScalar(String(trimmed.dropFirst("PRODUCT_BUNDLE_IDENTIFIER:".count))),
                       !id.contains("$") {
                        if currentTargetIsMac && macID == nil { macID = id }
                        if currentTargetIsIOS && iosID == nil { iosID = id }
                        if !currentTargetIsMac && !currentTargetIsIOS {
                            if macID == nil { macID = id }
                            if iosID == nil { iosID = id }
                        }
                    }
                }
            } else if trimmed.hasPrefix("PRODUCT_BUNDLE_IDENTIFIER:") {
                if let id = cleanYAMLScalar(String(trimmed.dropFirst("PRODUCT_BUNDLE_IDENTIFIER:".count))),
                   !id.contains("$"), !isTestIdentifier(id) {
                    if macID == nil { macID = id }
                    if iosID == nil { iosID = id }
                }
            }
        }
        _ = globalPrefix
        return (macID, iosID)
    }

    private static func extractPort(from script: String?) -> Int? {
        guard let script, let raw = firstMatch(portFlagRegex, in: script), let port = Int(raw), (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private static func extractVitePort(from text: String) -> Int? {
        guard let raw = firstMatch(vitePortRegex, in: text), let port = Int(raw), (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private static func replacePort(in urlString: String, from oldPort: Int, to newPort: Int) -> String {
        urlString.replacingOccurrences(of: ":\(oldPort)", with: ":\(newPort)")
    }

    private static func splitTopLevelCommas(_ input: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes: Character?
        var depth = 0
        for ch in input {
            if let q = inQuotes {
                current.append(ch)
                if ch == q { inQuotes = nil }
                continue
            }
            if ch == "\"" || ch == "'" { inQuotes = ch; current.append(ch); continue }
            if ch == "[" || ch == "{" { depth += 1; current.append(ch); continue }
            if ch == "]" || ch == "}" { depth = max(0, depth - 1); current.append(ch); continue }
            if ch == "," && depth == 0 {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { result.append(tail) }
        return result
    }

    private static func cleanYAMLScalar(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isTestIdentifier(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.hasSuffix("tests") || lower.hasSuffix("uitests") || lower.contains(".tests.")
    }

    private static func readSmallData(at url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize,
              size <= maxReadBytes else { return nil }
        return try? Data(contentsOf: url)
    }

    private static func readSmallText(at url: URL) -> String? {
        guard let data = readSmallData(at: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func allMatches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }
}
