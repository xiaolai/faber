import FaberRust
import FaberProtocol
import Foundation

public enum RepoInitError: Error, LocalizedError, Equatable, Sendable {
    case runtime(String)

    public var errorDescription: String? {
        switch self {
        case .runtime(let message): message
        }
    }
}

public struct RepoInitReport: Codable, Equatable, Sendable {
    public let repoPath: String
    public let appName: String
    public let detectedPlatforms: [String]
    public let tokenPrefixes: [String]
    public let deepLinkSchemes: [String]
    public let routesFile: String?
    public let generatedYaml: String
    public let wroteFile: Bool
    public let faberYamlPath: String
}

public enum RepoInitAnalyzer {
    private enum Probe: UInt8 {
        case directory, fileExtension, cssPrefix, scheme, dependency, script, url, phone

        func callAsFunction(_ value: String) -> UInt8 {
            guard !value.utf8.contains(0) else { return 0 }
            return faber_repo_inspect_v1(rawValue, value)
        }
    }

    private static func choose(_ a: String?, _ b: String?, _ c: String?, _ d: String? = nil,
                               _ e: String? = nil, _ f: String? = nil, fallback: String) -> String {
        let index = faber_repo_choose_v1(a != nil, b != nil, c != nil, d != nil, e != nil, f != nil)
        return [a, b, c, d, e, f, fallback][Int(index)] ?? fallback
    }

    private static let maxScanDepth = 6
    private static let maxVisitedFiles = 20_000
    private static let maxReadBytes = 256 * 1024
    private static let maxRoutesReadBytes = 16 * 1024 * 1024

    // Precompiled regular expressions (zero per-file recompilation)
    private static let swiftPackageNameRegex = try! NSRegularExpression(pattern: #"name:\s*"([^"]+)""#)
    private static let projectYmlNameRegex = try! NSRegularExpression(pattern: #"(?m)^name:\s*["']?([A-Za-z0-9 _.-]+?)["']?\s*$"#)
    private static let windowsProtocolRegex = try! NSRegularExpression(pattern: #"Protocol[^>]*\bName="([^"]+)""#)
    private static let androidSchemeRegex = try! NSRegularExpression(pattern: #"android:scheme="([^"]+)""#)
    private static let harmonySchemeRegex = try! NSRegularExpression(pattern: #""scheme"\s*:\s*"([^"]+)""#)
    private static let cssPrefixRegex = try! NSRegularExpression(pattern: #"--([a-z][a-z0-9]{1,24})-[a-z0-9-]+"#)
    private static let codeTokenDeclRegex = try! NSRegularExpression(pattern: #"\b(?:enum|struct|object|class)\s+(DS|[A-Z][A-Za-z0-9]*Tokens)\b"#)
    private static let tsExportTokenRegex = try! NSRegularExpression(pattern: #"\bexport\s+(?:const|enum)\s+(DS|[A-Z][A-Za-z0-9]*Tokens)\b"#)
    private static let plistSchemesBlockRegex = try! NSRegularExpression(pattern: #"<key>\s*CFBundleURLSchemes\s*</key>\s*<array>([\s\S]*?)</array>"#)
    private static let plistStringItemRegex = try! NSRegularExpression(pattern: #"<string>\s*([^<\s]+)\s*</string>"#)
    private static let yamlInlineSchemesRegex = try! NSRegularExpression(pattern: #"CFBundleURLSchemes:\s*\[([^\]]+)\]"#)
    private static let yamlBareKeyRegex = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_-]*$"#)
    private static let webRoutePathRegex = try! NSRegularExpression(pattern: #"(?:\bpath\s*:\s*|\b(?:to|href)\s*=\s*)["'](/[^"'\s*?#:{}]*)["']"#)

    public static func analyze(directory: String, write: Bool, force: Bool) throws -> RepoInitReport {
        let fm = FileManager.default
        let expanded = FaberEnvironment.expandTilde(directory)
        let repoURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: repoURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw RepoInitError.runtime("Directory does not exist: \(repoURL.path)")
        }

        let files = collectFiles(under: repoURL, maxDepth: maxScanDepth, maxFiles: maxVisitedFiles)

        var platforms = Set<FaberPlatform>()
        var platformSourcePaths: [FaberPlatform: [String]] = [:]
        var deepLinkSchemes = Set<String>()
        var schemesByPlatform: [FaberPlatform: [String]] = [:]
        var cssPrefixCounts: [String: Int] = [:]
        var cssTokenFilePrefixes = Set<String>()
        var codeTokenNamespaces = Set<String>()

        func recordPlatform(_ platform: FaberPlatform, topDir: String?) {
            platforms.insert(platform)
            addSourcePath(topDir, for: platform, into: &platformSourcePaths)
        }

        func recordScheme(_ raw: String, for targetPlatforms: [FaberPlatform] = []) {
            guard isValidCustomScheme(raw) else { return }
            let scheme = raw.lowercased()
            deepLinkSchemes.insert(scheme)
            for p in targetPlatforms {
                var list = schemesByPlatform[p] ?? []
                if !list.contains(scheme) {
                    list.append(scheme)
                    schemesByPlatform[p] = list.sorted()
                }
            }
        }

        struct RouteFileCandidate {
            let priority: Int
            let relativePath: String
            let url: URL
            let isFaberRoutes: Bool
            let isJSONManifest: Bool
        }
        var routeCandidates: [RouteFileCandidate] = []
        var webRouteFileURLs: [URL] = []
        var detectedNextJS = false

        var projectYmlName: String?
        var slnOrXcodeprojName: String?
        var rootPackageJSONName: String?
        var swiftPackageName: String?

        var appleMarkerRelPaths: [String] = []
        var appleExplicitScopes = Set<String>()

        for entry in files {
            let rel = entry.relativePath
            let url = entry.url
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            let ext = url.pathExtension.lowercased()
            let topDir = topDirectory(of: rel)
            let appleScope = topDir ?? ""

            let probe = ProjectProbe(rel)
            if probe.priority > 0 {
                routeCandidates.append(RouteFileCandidate(
                    priority: probe.priority, relativePath: rel, url: url,
                    isFaberRoutes: lowerName == "faber.routes.json", isJSONManifest: probe.priority < 10))
                if probe.priority == 10 { webRouteFileURLs.append(url) }
            }
            let source = ext == "xcodeproj" ? url.appendingPathComponent("project.pbxproj") : url
            let text = probe.needsText ? readSmallText(at: source) : nil
            let result = text.map { ProjectProbe(rel, contents: $0) } ?? probe
            let detected = result.platforms
            for platform in detected { recordPlatform(platform, topDir: topDir) }
            if result.apple {
                appleMarkerRelPaths.append(rel)
                if !detected.isEmpty { appleExplicitScopes.insert(appleScope) }
            }
            if (ext == "sln" || ext == "xcodeproj"), slnOrXcodeprojName == nil {
                slnOrXcodeprojName = trimmedNonEmpty(url.deletingPathExtension().lastPathComponent)
            }
            if name == "Package.swift", swiftPackageName == nil, let text {
                swiftPackageName = trimmedNonEmpty(firstMatch(swiftPackageNameRegex, in: text))
            } else if lowerName == "project.yml", let text {
                if projectYmlName == nil { projectYmlName = trimmedNonEmpty(firstMatch(projectYmlNameRegex, in: text)) }
                for scheme in extractYAMLURLSchemes(from: text) {
                    recordScheme(scheme, for: detected.isEmpty ? [.macos, .ios] : detected)
                }
            } else if name == "Info.plist", let text {
                let fallback: [FaberPlatform] = rel.lowercased().contains("ios") ? [.ios]
                    : rel.lowercased().contains("macos") ? [.macos] : [.macos, .ios]
                for scheme in extractPlistURLSchemes(from: text) {
                    recordScheme(scheme, for: detected.isEmpty ? fallback : detected)
                }
            }
            if lowerName == "package.appxmanifest" || name == "AndroidManifest.xml" || lowerName == "module.json5",
               let body = readSmallText(at: url) {
                let pattern = lowerName == "module.json5" ? harmonySchemeRegex
                    : name == "AndroidManifest.xml" ? androidSchemeRegex : windowsProtocolRegex
                for scheme in allMatches(pattern, in: body) { recordScheme(scheme, for: detected) }
            }
            if result.next { detectedNextJS = true }
            if lowerName == "package.json", let pkg = parsePackageJSON(at: url) {
                if rel == "package.json", rootPackageJSONName == nil { rootPackageJSONName = pkg.name }
                if pkg.hasNextJS { detectedNextJS = true }
                if pkg.hasWebMarkers { recordPlatform(.web, topDir: topDir) }
            }

            // Design token CSS custom properties
            if ext == "css" || ext == "scss" || ext == "less" {
                if let text = readSmallText(at: url) {
                    let isTokenFile = probe.tokens
                    for rawPrefix in allMatches(cssPrefixRegex, in: text) {
                        let prefix = rawPrefix.lowercased()
                        guard Probe.cssPrefix(prefix) == 0 else { continue }
                        cssPrefixCounts[prefix, default: 0] += 1
                        if isTokenFile {
                            cssTokenFilePrefixes.insert(prefix)
                        }
                    }
                }
            }

            // Code token enums/namespaces (Swift / TS / Kotlin / ArkTS)
            if ["swift", "ts", "tsx", "kt", "ets"].contains(ext), probe.tokens {
                if let text = readSmallText(at: url) {
                    for sym in allMatches(codeTokenDeclRegex, in: text) {
                        codeTokenNamespaces.insert("\(sym).")
                    }
                    for sym in allMatches(tsExportTokenRegex, in: text) {
                        codeTokenNamespaces.insert("\(sym).")
                    }
                }
            }
        }

        // Per-directory Apple fallback so an explicit macOS Package.swift doesn't suppress an independent ios/Info.plist
        for rel in appleMarkerRelPaths {
            let scope = topDirectory(of: rel) ?? ""
            let decision = faber_repo_apple_v1(appleExplicitScopes.contains(scope), rel.lowercased().contains("ios"))
            guard decision != 0 else { continue }
            let targetPlatform: FaberPlatform = decision == 2 ? .ios : .macos
            recordPlatform(targetPlatform, topDir: topDirectory(of: rel))
        }

        // Select highest-priority route manifest BEFORE strict parsing
        let sortedRouteCandidates = routeCandidates.sorted { lhs, rhs in
            if lhs.priority != rhs.priority { return lhs.priority < rhs.priority }
            return lhs.relativePath < rhs.relativePath
        }
        let winningRouteCandidate = sortedRouteCandidates.first
        var bestRoutesInfo: RoutesJSONInfo?
        if let winner = sortedRouteCandidates.first(where: \.isJSONManifest) {
            bestRoutesInfo = try parseRoutesJSON(at: winner.url, strictLegacy: winner.isFaberRoutes)
            if let scheme = bestRoutesInfo?.deepLinkScheme {
                recordScheme(scheme)
            }
        }
        let legacyManifest = bestRoutesInfo?.legacyManifest

        // Extract discovered web routes when no legacy faber.routes.json routes exist
        var discoveredWebRoutes: [String] = []
        if legacyManifest?.routes.isEmpty != false && !webRouteFileURLs.isEmpty {
            discoveredWebRoutes = extractWebRoutePaths(from: webRouteFileURLs)
        }

        // Ensure any platform declared in the legacy route manifest is included in BOTH detectedPlatforms and targets
        if let legacyManifest {
            for target in legacyManifest.targets.values {
                platforms.insert(target.platform)
            }
        }

        let linuxClients = detectLinuxClients(in: files)
        if !linuxClients.isEmpty { platforms.insert(.linux) }

        let discoveryEntries = files.map { RepoProjectDiscovery.FileEntry(relativePath: $0.relativePath, url: $0.url) }
        let discovery = RepoProjectDiscovery.discover(
            files: discoveryEntries,
            platforms: platforms,
            sourcePaths: platformSourcePaths,
            repoURL: repoURL
        )
        if discovery.webStaticDir != nil || discovery.webPackageDir != nil {
            platforms.insert(.web)
        }
        if discovery.linuxPackageName != nil {
            platforms.insert(.linux)
        }

        let orderedPlatforms = FaberPlatform.allCases.filter { platforms.contains($0) }
        let detectedPlatformNames = orderedPlatforms.map(\.rawValue)

        let discoveredCSSPrefixes = cssPrefixCounts
            .filter { prefix, count in
                faber_repo_prefix_v1(count, cssTokenFilePrefixes.contains(prefix))
            }
            .sorted { lhs, rhs in
                let lhsInTokens = cssTokenFilePrefixes.contains(lhs.key)
                let rhsInTokens = cssTokenFilePrefixes.contains(rhs.key)
                return faber_cli_token_order_v1(lhsInTokens, rhsInTokens, lhs.value > rhs.value,
                                                lhs.value == rhs.value, lhs.key < rhs.key)
            }
            .prefix(8)
            .map { "--\($0.key)-" }

        var tokenPrefixes = Array(discoveredCSSPrefixes)
        for ns in codeTokenNamespaces.sorted() where !tokenPrefixes.contains(ns) {
            tokenPrefixes.append(ns)
        }

        let sortedSchemes = deepLinkSchemes.sorted()
        let authoritativeScheme: String? = {
            if let s = bestRoutesInfo?.deepLinkScheme, isValidCustomScheme(s) {
                return s.lowercased()
            }
            return sortedSchemes.first
        }()

        let appName = resolveAppName(
            routesManifestAppName: bestRoutesInfo?.app,
            projectYmlName: projectYmlName,
            slnOrXcodeprojName: slnOrXcodeprojName,
            rootPackageJSONName: rootPackageJSONName,
            swiftPackageName: swiftPackageName,
            repoURL: repoURL
        )
        let projectId = sanitizeProjectID(appName)

        let generatedYaml = renderFaberYAML(
            projectId: projectId,
            appName: appName,
            platforms: orderedPlatforms,
            sourcePaths: platformSourcePaths,
            linuxClients: linuxClients,
            tokenPrefixes: tokenPrefixes,
            primaryScheme: authoritativeScheme,
            schemesByPlatform: schemesByPlatform,
            discoveredWebRoutes: discoveredWebRoutes,
            routesInfo: bestRoutesInfo,
            legacyManifest: legacyManifest,
            detectedNextJS: detectedNextJS,
            discovery: discovery
        )

        // Guarantee generated YAML round-trips cleanly through BOTH FaberManifest and requirePlatformEras()
        let parsedManifest = try FaberManifest.parse(yaml: generatedYaml)
        _ = try parsedManifest.requirePlatformEras()

        let faberYamlURL = repoURL.appendingPathComponent(FaberManifest.defaultRelativePath)
        var wroteFile = false
        if write {
            do {
                _ = try SafeFileIO.writeFile(
                    Data(generatedYaml.utf8),
                    relativePath: FaberManifest.defaultRelativePath,
                    under: repoURL.resolvingSymlinksInPath(),
                    overwrite: force
                )
                wroteFile = true
            } catch SafeFileIOError.fileAlreadyExists {
                throw RepoInitError.runtime(
                    "Refusing to overwrite existing '\(faberYamlURL.path)'. Pass --force to overwrite."
                )
            }
        }

        return RepoInitReport(
            repoPath: repoURL.path,
            appName: appName,
            detectedPlatforms: detectedPlatformNames,
            tokenPrefixes: tokenPrefixes,
            deepLinkSchemes: sortedSchemes,
            routesFile: winningRouteCandidate?.relativePath,
            generatedYaml: generatedYaml,
            wroteFile: wroteFile,
            faberYamlPath: faberYamlURL.path
        )
    }

    public static func inspectProject(
        directory: String,
        write: Bool,
        repair: Bool,
        dryRun: Bool,
        backupRoot: URL? = nil
    ) throws -> RepoProjectReport {
        let fm = FileManager.default
        let expanded = FaberEnvironment.expandTilde(directory)
        let repoURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: repoURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw RepoInitError.runtime("Directory does not exist: \(repoURL.path)")
        }

        let files = collectFiles(under: repoURL, maxDepth: maxScanDepth, maxFiles: maxVisitedFiles)
        var platforms = Set<FaberPlatform>()
        var platformSourcePaths: [FaberPlatform: [String]] = [:]
        for entry in files {
            let rel = entry.relativePath
            let ext = entry.url.pathExtension.lowercased()
            let topDir = topDirectory(of: rel)
            let probe = ProjectProbe(rel)
            let source = ext == "xcodeproj" ? entry.url.appendingPathComponent("project.pbxproj") : entry.url
            let text = probe.needsText ? readSmallText(at: source) : nil
            let result = text.map { ProjectProbe(rel, contents: $0) } ?? probe
            for platform in result.platforms {
                platforms.insert(platform)
                addSourcePath(topDir, for: platform, into: &platformSourcePaths)
            }
            if entry.url.lastPathComponent.lowercased() == "package.json", let pkg = parsePackageJSON(at: entry.url), pkg.hasWebMarkers {
                platforms.insert(.web)
                addSourcePath(topDir, for: .web, into: &platformSourcePaths)
            }
        }
        let linuxClients = detectLinuxClients(in: files)
        if !linuxClients.isEmpty { platforms.insert(.linux) }

        let discoveryEntries = files.map { RepoProjectDiscovery.FileEntry(relativePath: $0.relativePath, url: $0.url) }
        let discovery = RepoProjectDiscovery.discover(
            files: discoveryEntries,
            platforms: platforms,
            sourcePaths: platformSourcePaths,
            repoURL: repoURL
        )

        let faberYamlURL = repoURL.appendingPathComponent(FaberManifest.defaultRelativePath)
        let shouldMutate = (write || repair) && !dryRun

        guard fm.fileExists(atPath: faberYamlURL.path) else {
            let initReport = try analyze(directory: repoURL.path, write: shouldMutate && write, force: false)
            let diff = RepoProjectDiscovery.unifiedDiff(oldText: "", newText: initReport.generatedYaml)
            let finding = ProjectFinding(
                code: "CONFIG_MISSING_MANIFEST",
                severity: "info",
                platform: nil,
                targetID: nil,
                message: "No faber.yaml found; generated a proposed multi-platform manifest covering \(initReport.detectedPlatforms.count) platform(s).",
                suggestedFix: "Run 'faber onboard project --dir \(repoURL.path) --write' to create faber.yaml.",
                autoFixable: true
            )
            return RepoProjectReport(
                repoPath: repoURL.path,
                faberYamlPath: faberYamlURL.path,
                exists: false,
                loadStatus: "missing",
                quarantinedPlatforms: [],
                findings: [finding],
                discoveredTargets: discovery.discoveredTargets,
                hasChanges: true,
                diffPreview: diff,
                proposedYaml: initReport.generatedYaml,
                wroteFile: initReport.wroteFile,
                backupPath: nil
            )
        }

        let originalYaml = try String(contentsOf: faberYamlURL, encoding: .utf8)
        let loadResult: ManifestLoadResult
        do {
            loadResult = try FaberManifest.parseResilient(yaml: originalYaml)
        } catch {
            return RepoProjectReport(
                repoPath: repoURL.path,
                faberYamlPath: faberYamlURL.path,
                exists: true,
                loadStatus: "failed",
                quarantinedPlatforms: [],
                findings: [ProjectFinding(
                    code: "CONFIG_MANIFEST_INVALID",
                    severity: "error",
                    platform: nil,
                    targetID: nil,
                    message: "faber.yaml could not be parsed: \(error.localizedDescription)",
                    suggestedFix: "Fix syntax errors in faber.yaml or regenerate with 'faber init --force'.",
                    autoFixable: false
                )],
                discoveredTargets: discovery.discoveredTargets,
                hasChanges: false,
                diffPreview: "",
                proposedYaml: originalYaml,
                wroteFile: false,
                backupPath: nil
            )
        }

        let quarantined = loadResult.quarantinedPlatforms.keys.map(\.rawValue).sorted()
        let repaired = RepoProjectDiscovery.computeRepair(
            originalYaml: originalYaml,
            loadResult: loadResult,
            discovery: discovery
        )
        let hasChanges = repaired.proposedYaml != originalYaml
        let diff = RepoProjectDiscovery.unifiedDiff(oldText: originalYaml, newText: repaired.proposedYaml)

        var wroteFile = false
        var backupPath: String?
        if shouldMutate && hasChanges {
            if let backupRoot {
                try fm.createDirectory(
                    at: backupRoot,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                let backupURL = backupRoot.appendingPathComponent("faber.yaml.\(Int(Date().timeIntervalSince1970)).bak")
                try SafeFileIO.writeRegularFileAtomically(Data(originalYaml.utf8), to: backupURL, mode: 0o600)
                backupPath = backupURL.path
            }
            try SafeFileIO.writeRegularFileAtomically(Data(repaired.proposedYaml.utf8), to: faberYamlURL, mode: 0o644)
            wroteFile = true
        }

        return RepoProjectReport(
            repoPath: repoURL.path,
            faberYamlPath: faberYamlURL.path,
            exists: true,
            loadStatus: loadResult.isPartial ? "partial" : "ok",
            quarantinedPlatforms: quarantined,
            findings: repaired.findings,
            discoveredTargets: discovery.discoveredTargets,
            hasChanges: hasChanges,
            diffPreview: diff,
            proposedYaml: repaired.proposedYaml,
            wroteFile: wroteFile,
            backupPath: backupPath
        )
    }

    // MARK: - File Walking

    private struct WalkEntry {
        let relativePath: String
        let url: URL
    }

    private static func collectFiles(under root: URL, maxDepth: Int, maxFiles: Int) -> [WalkEntry] {
        let fm = FileManager.default
        var results: [WalkEntry] = []

        func walk(dir: URL, relPrefix: String, depth: Int) {
            guard depth <= maxDepth, results.count < maxFiles else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            let sortedItems = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for item in sortedItems {
                guard results.count < maxFiles else { return }
                let name = item.lastPathComponent
                let rel = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }

                if values?.isDirectory == true {
                    if Probe.directory(name) != 0 { continue }
                    let ext = item.pathExtension.lowercased()
                    if ext == "xcodeproj" {
                        results.append(WalkEntry(relativePath: rel, url: item))
                        continue
                    }
                    if Probe.fileExtension(ext) != 0 { continue }
                    walk(dir: item, relPrefix: rel, depth: depth + 1)
                } else if values?.isRegularFile == true {
                    results.append(WalkEntry(relativePath: rel, url: item))
                }
            }
        }

        walk(dir: root, relPrefix: "", depth: 0)
        return results
    }

    // MARK: - Heuristics & Parsers

    private static func topDirectory(of relativePath: String) -> String? {
        let components = relativePath.split(separator: "/")
        guard components.count > 1 else { return nil }
        return trimmedNonEmpty(String(components[0]))
    }

    private static func addSourcePath(
        _ path: String?,
        for platform: FaberPlatform,
        into map: inout [FaberPlatform: [String]]
    ) {
        guard let path = trimmedNonEmpty(path) else { return }
        var list = map[platform] ?? []
        if !list.contains(path) {
            list.append(path)
            map[platform] = list.sorted()
        }
    }

    private static func extractWebRoutePaths(from urls: [URL]) -> [String] {
        var paths: [String] = []
        var seen = Set<String>()
        for url in urls {
            guard let text = readSmallText(at: url) else { continue }
            for raw in allMatches(webRoutePathRegex, in: text) {
                var normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                while normalized.count > 1 && normalized.hasSuffix("/") {
                    normalized.removeLast()
                }
                guard faber_cli_route_v1(normalized.hasPrefix("/"), raw.hasPrefix("//"),
                                         normalized.contains(".."), paths.count) else { continue }
                if seen.insert(normalized).inserted {
                    paths.append(normalized)
                }
            }
        }
        return paths
    }

    private struct LinuxClient {
        let desktop: LinuxDesktop
        let sourcePaths: [String]
        let executable: String?
        let supportsDemo: Bool
        var targetID: String { "linux-\(desktop.rawValue)" }
        var directory: String { "linux/\(desktop.rawValue)" }
    }

    private static let demoStates = ["populated", "empty", "error", "offline", "prefs", "narrow"]

    /// Detect explicit desktop layouts. Never execute a Makefile or copy a desktop entry's Exec line.
    private static func detectLinuxClients(in files: [WalkEntry]) -> [LinuxClient] {
        LinuxDesktop.allCases.compactMap { desktop -> LinuxClient? in
            let path = "linux/\(desktop.rawValue)"
            let entries = files.filter { $0.relativePath.hasPrefix(path + "/") }
            func text(_ file: String) -> String? {
                guard let entry = entries.first(where: { $0.relativePath == "\(path)/\(file)" }) else { return nil }
                return readSmallText(at: entry.url)
            }
            let module = text("go.mod")
            guard module != nil || entries.contains(where: {
                $0.relativePath.hasSuffix(".desktop") || $0.url.lastPathComponent == "meson.build"
                    || $0.url.lastPathComponent == "CMakeLists.txt" || $0.url.lastPathComponent == "Cargo.toml"
            }) else { return nil }

            var paths = [path]
            if module?.contains("=> ../../core") == true, files.contains(where: { $0.relativePath == "core/go.mod" }) {
                paths.append("core")
            }
            // Only offer an on-target build for a known output and a matching main package.
            let makefile = text("Makefile") ?? ""
            let output = "mochie-\(desktop.rawValue)"
            let match = makefile.firstMatch(of: /go build -o build\/([A-Za-z0-9][A-Za-z0-9._-]*) \.\/cmd\/\1(?:\s|$)/)
            let builds = makefile.split(separator: "\n").contains { $0.hasPrefix("build:") } && match.map { String($0.1) == output } == true
            let main = text("cmd/\(output)/main_linux.go") ?? text("cmd/\(output)/main.go")
            let demo = main.map { $0.contains(#""demo-state""#) && $0.contains(#""color-scheme""#)
                && $0.contains(demoStates.joined(separator: "|")) } ?? false
            let recipe = ProjectProbe.recipe(shared: paths.contains("core"), build: builds, entry: main != nil, demo: demo)
            if recipe > 0 {
                return LinuxClient(desktop: desktop, sourcePaths: paths,
                                   executable: "\(path)/build/\(output)", supportsDemo: recipe == 2)
            }
            return LinuxClient(desktop: desktop, sourcePaths: paths, executable: nil, supportsDemo: false)
        }
    }

    private struct RoutesJSONInfo {
        let app: String?
        let deepLinkScheme: String?
        let webBaseURL: String?
        let macOSBundleID: String?
        let iosBundleID: String?
        let androidPackage: String?
        let windowsProcess: String?
        let harmonyBundleID: String?
        let legacyManifest: FaberManifest?
    }

    private static func parseRoutesJSON(at url: URL, strictLegacy: Bool) throws -> RoutesJSONInfo? {
        guard let data = try readRoutesData(at: url, strict: strictLegacy) else {
            return nil
        }
        let parsedObj: Any
        do {
            parsedObj = try JSONSerialization.jsonObject(with: data)
        } catch {
            if strictLegacy {
                throw RepoInitError.runtime("Invalid JSON in '\(url.path)': \(error.localizedDescription)")
            }
            return nil
        }
        guard let obj = parsedObj as? [String: Any] else {
            if strictLegacy {
                throw RepoInitError.runtime("Expected top-level JSON object in '\(url.path)'.")
            }
            return nil
        }
        let rawTargets = obj["targets"] as? [String: String] ?? [:]

        let legacyManifest: FaberManifest?
        let hasRoutesArray = (obj["routes"] as? [Any])?.isEmpty == false
        if strictLegacy && (obj["version"] != nil || hasRoutesArray) {
            if hasRoutesArray {
                do {
                    legacyManifest = try FaberManifest(legacyJSON: data)
                } catch {
                    throw RepoInitError.runtime("Failed to parse legacy route manifest '\(url.path)': \(error.localizedDescription)")
                }
            } else {
                legacyManifest = try? FaberManifest(legacyJSON: data)
            }
        } else {
            legacyManifest = try? FaberManifest(legacyJSON: data)
        }

        let rawWebURL = trimmedNonEmpty(obj["webBaseURL"] as? String) ?? trimmedNonEmpty(rawTargets["webBaseURL"])
        let normalizedWebURL = normalizeWebBaseURL(rawWebURL)

        return RoutesJSONInfo(
            app: trimmedNonEmpty(obj["app"] as? String),
            deepLinkScheme: trimmedNonEmpty(obj["deepLinkScheme"] as? String),
            webBaseURL: normalizedWebURL,
            macOSBundleID: trimmedNonEmpty(obj["macOSBundleID"] as? String) ?? trimmedNonEmpty(rawTargets["macOSBundleID"]),
            iosBundleID: trimmedNonEmpty(rawTargets["iosBundleID"]),
            androidPackage: trimmedNonEmpty(rawTargets["androidPackage"]),
            windowsProcess: trimmedNonEmpty(rawTargets["windowsProcess"]),
            harmonyBundleID: trimmedNonEmpty(rawTargets["harmonyBundleID"]),
            legacyManifest: legacyManifest
        )
    }

    private static func readRoutesData(at url: URL, strict: Bool) throws -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize
        else {
            return nil
        }
        if size > maxRoutesReadBytes {
            if strict {
                throw RepoInitError.runtime("Route manifest '\(url.path)' exceeds \(maxRoutesReadBytes) bytes limit.")
            }
            return nil
        }
        return try Data(contentsOf: url)
    }

    private static func normalizeWebBaseURL(_ url: String?) -> String? {
        guard let url = trimmedNonEmpty(url) else { return nil }
        return ["", "http://", "https://"][Int(Probe.url(url.lowercased()))] + url
    }

    private struct PackageJSONInfo {
        let name: String?
        let hasWebMarkers: Bool
        let hasNextJS: Bool
    }

    private static func parsePackageJSON(at url: URL) -> PackageJSONInfo? {
        guard let data = readSmallData(at: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        let name = trimmedNonEmpty(obj["name"] as? String)
        let scripts = (obj["scripts"] as? [String: String]) ?? [:]
        let deps = ((obj["dependencies"] as? [String: Any]) ?? [:])
            .merging((obj["devDependencies"] as? [String: Any]) ?? [:]) { a, _ in a }

        let markers = deps.keys.map { Probe.dependency($0) } + scripts.values.map { Probe.script($0.lowercased()) }
        return PackageJSONInfo(name: name, hasWebMarkers: markers.contains { $0 > 0 }, hasNextJS: markers.contains(2))
    }

    private static func extractPlistURLSchemes(from text: String) -> [String] {
        var schemes: [String] = []
        for block in allMatches(plistSchemesBlockRegex, in: text) {
            schemes.append(contentsOf: allMatches(plistStringItemRegex, in: block))
        }
        return schemes
    }

    private static func extractYAMLURLSchemes(from text: String) -> [String] {
        var schemes: [String] = []
        for inline in allMatches(yamlInlineSchemesRegex, in: text) {
            for item in inline.split(separator: ",") {
                let cleaned = item.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                if !cleaned.isEmpty { schemes.append(cleaned) }
            }
        }
        let lines = text.components(separatedBy: .newlines)
        var inSchemes = false
        var baseIndent = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix(while: { $0 == " " }).count
            if trimmed.hasPrefix("CFBundleURLSchemes:") && !trimmed.contains("[") {
                inSchemes = true
                baseIndent = indent
                continue
            }
            if inSchemes {
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if indent > baseIndent, trimmed.hasPrefix("- ") {
                    let val = trimmed.dropFirst(2)
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                    if !val.isEmpty { schemes.append(val) }
                } else {
                    inSchemes = false
                }
            }
        }
        return schemes
    }

    private static func isValidCustomScheme(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return Probe.scheme(lower) != 0
    }

    private static func resolveAppName(
        routesManifestAppName: String?,
        projectYmlName: String?,
        slnOrXcodeprojName: String?,
        rootPackageJSONName: String?,
        swiftPackageName: String?,
        repoURL: URL
    ) -> String {
        let package = trimmedNonEmpty(rootPackageJSONName).flatMap { raw in
            trimmedNonEmpty(raw.hasPrefix("@") ? String(raw.split(separator: "/").last ?? Substring(raw)) : raw)
        }
        return choose(trimmedNonEmpty(routesManifestAppName), trimmedNonEmpty(projectYmlName),
                      trimmedNonEmpty(slnOrXcodeprojName), package, trimmedNonEmpty(swiftPackageName),
                      trimmedNonEmpty(repoURL.lastPathComponent), fallback: "App")
    }

    private static func sanitizeProjectID(_ appName: String) -> String {
        let input = appName.replacingOccurrences(of: "\0", with: "-").lowercased()
        let capacity = max(input.utf8.count, 3)
        var bytes = [UInt8](repeating: 0, count: capacity)
        let size = faber_repo_slug_v1(input, &bytes, capacity)
        return String(decoding: bytes.prefix(size), as: UTF8.self)
    }

    private static func trimmedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - YAML Generation

    private static func renderFaberYAML(
        projectId: String,
        appName: String,
        platforms: [FaberPlatform],
        sourcePaths: [FaberPlatform: [String]],
        linuxClients: [LinuxClient],
        tokenPrefixes: [String],
        primaryScheme: String?,
        schemesByPlatform: [FaberPlatform: [String]],
        discoveredWebRoutes: [String],
        routesInfo: RoutesJSONInfo?,
        legacyManifest: FaberManifest?,
        detectedNextJS: Bool,
        discovery: RepoTargetDiscoverySnapshot
    ) -> String {
        var lines: [String] = []
        lines.append("version: 1")
        lines.append("project:")
        lines.append("  id: \(yamlQuoted(projectId))")
        lines.append("  name: \(yamlQuoted(appName))")

        let effectivePlatforms = platforms.isEmpty ? [.web] : platforms

        // Keep a generic Linux target only when a legacy route explicitly refers to it.
        let genericPlatforms = effectivePlatforms.filter {
            $0 != .linux || linuxClients.isEmpty || legacyManifest?.targets["linux"] != nil
        }
        let demoClients = linuxClients.filter(\.supportsDemo)

        // Platform eras (required for faber audit & faber spec lock)
        lines.append("platforms:")
        for platform in effectivePlatforms {
            lines.append("  \(platform.rawValue): \(defaultPlatformEraYAML(for: platform, linuxClients: linuxClients))")
        }

        if !tokenPrefixes.isEmpty {
            lines.append("token_prefixes:")
            for prefix in tokenPrefixes {
                lines.append("  - \(yamlQuoted(prefix))")
            }
        }

        lines.append("targets:")
        var webHasAppURL = false
        for platform in genericPlatforms {
            let key = platform.rawValue
            lines.append("  \(key):")
            lines.append("    platform: \(key)")

            if let app = resolvedTargetApp(
                platform: platform,
                routesInfo: routesInfo,
                legacyManifest: legacyManifest,
                detectedNextJS: detectedNextJS,
                discovery: discovery
            ) {
                lines.append("    app: \(yamlQuoted(app))")
                if platform == .web { webHasAppURL = true }
            }

            if let paths = sourcePaths[platform], !paths.isEmpty {
                let rendered = paths.map(yamlQuoted).joined(separator: ", ")
                lines.append("    sourcePaths: [\(rendered)]")
            }

            lines.append("    posture: \(defaultPosture(for: platform).rawValue)")
            if platform == .web {
                lines.append("    viewport: [1440, 900]")
                if let staticDir = discovery.webStaticDir {
                    lines.append("    serve:")
                    lines.append("      argv: [\(yamlQuoted(FaberManifest.Serve.staticSentinel)), \(yamlQuoted(staticDir))]")
                    lines.append("      readyUrl: \"http://127.0.0.1:4173/\"")
                    lines.append("      startupTimeoutMs: 5000")
                    lines.append("      stopOnClose: true")
                }
            }
        }

        for client in linuxClients {
            lines.append("  \(client.targetID):")
            lines.append("    platform: linux")
            lines.append("    desktop: \(client.desktop.rawValue)")
            lines.append("    toolkit: \(client.desktop.toolkit)")
            lines.append("    posture: desktop")
            lines.append("    sourcePaths: [\(client.sourcePaths.map(yamlQuoted).joined(separator: ", "))]")
            if let executable = client.executable {
                lines.append("    app: \(yamlQuoted(executable))")
                lines.append("    build:")
                lines.append("      on: target")
                lines.append("      argv: [make, -C, \(client.directory), build]")
                lines.append("      timeoutMs: 300000")
            }
        }

        // Coalesce matching routes without replacing existing titles, fixtures or bindings.
        var boundStates = Set<String>()
        func appendRoute(_ id: String, title: String) {
            lines.append("  \(yamlKey(id)):")
            lines.append("    title: \(yamlQuoted(title))")
            let state = ["chat": "populated", "settings": "prefs"][id] ?? id
            guard demoStates.contains(state) else { return }
            if id == state { boundStates.insert(state) }
            for client in demoClients {
                lines.append("    \(client.targetID): {open: \(yamlQuoted("demo:" + state))}")
            }
        }

        // Preserve fixtures, routes, and flows from legacy faber.routes.json when present
        var matrixDefaultRoute: (routeID: String, targetID: String)?

        if let legacyManifest, !legacyManifest.routes.isEmpty {
            if !legacyManifest.fixtures.isEmpty {
                lines.append("fixtures:")
                for fixtureID in legacyManifest.fixtures.keys.sorted() {
                    guard let bindings = legacyManifest.fixtures[fixtureID], !bindings.isEmpty else { continue }
                    lines.append("  \(yamlKey(fixtureID)):")
                    for targetID in bindings.keys.sorted() {
                        guard let fixture = bindings[targetID] else { continue }
                        if let ready = trimmedNonEmpty(fixture.ready) {
                            lines.append("    \(yamlKey(targetID)): {ready: \(yamlQuoted(ready))}")
                        } else {
                            lines.append("    \(yamlKey(targetID)): {}")
                        }
                    }
                }
            }

            lines.append("routes:")
            let sortedRouteIDs = legacyManifest.routes.keys.sorted()
            var firstWebRoute: String?
            var firstFallbackRoute: (routeID: String, targetID: String)?
            for routeID in sortedRouteIDs {
                guard let route = legacyManifest.routes[routeID] else { continue }
                appendRoute(routeID, title: route.title)
                let sortedTargetIDs = route.targets.keys.sorted()
                if firstWebRoute == nil, webHasAppURL, sortedTargetIDs.contains("web") {
                    firstWebRoute = routeID
                }
                if firstFallbackRoute == nil, let firstTarget = sortedTargetIDs.first {
                    firstFallbackRoute = (routeID, firstTarget)
                }
                for targetID in sortedTargetIDs {
                    guard let binding = route.targets[targetID] else { continue }
                    lines.append("    \(yamlKey(targetID)):")
                    lines.append("      open: \(yamlQuoted(binding.open))")
                    if let ready = trimmedNonEmpty(binding.ready) {
                        lines.append("      ready: \(yamlQuoted(ready))")
                    }
                    if let routeFixtures = binding.fixtures, !routeFixtures.isEmpty {
                        lines.append("      fixtures:")
                        for fixName in routeFixtures.keys.sorted() {
                            guard let opts = routeFixtures[fixName] else { continue }
                            let optLines = renderRouteFixtureOptions(opts)
                            if optLines.isEmpty {
                                lines.append("        \(yamlKey(fixName)): {}")
                            } else {
                                lines.append("        \(yamlKey(fixName)):")
                                for optLine in optLines {
                                    lines.append("          \(optLine)")
                                }
                            }
                        }
                    }
                }
            }
            if let firstWebRoute {
                matrixDefaultRoute = (firstWebRoute, "web")
            } else {
                matrixDefaultRoute = firstFallbackRoute
            }
        } else if !genericPlatforms.isEmpty, !discoveredWebRoutes.isEmpty {
            lines.append("routes:")
            var usedIDs = Set<String>()
            var firstRouteID: String?
            for path in discoveredWebRoutes {
                let baseID = routeIDFromWebPath(path)
                var routeID = baseID
                var suffix = 2
                while !usedIDs.insert(routeID).inserted {
                    routeID = "\(baseID)-\(suffix)"
                    suffix += 1
                }
                if firstRouteID == nil { firstRouteID = routeID }
                let title = routeID == "home" ? "Home" : routeID.split(separator: "-").map { $0.capitalized }.joined(separator: " ")
                appendRoute(routeID, title: title)
                for platform in genericPlatforms {
                    let openURL: String
                    if platform == .web {
                        openURL = path
                    } else {
                        let scheme = resolvedScheme(
                            for: platform,
                            schemesByPlatform: schemesByPlatform,
                            routesManifestScheme: routesInfo?.deepLinkScheme,
                            fallbackScheme: primaryScheme,
                            projectId: projectId
                        )
                        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
                        openURL = "\(scheme)://\(trimmed.isEmpty ? "home" : trimmed)"
                    }
                    lines.append("    \(platform.rawValue):")
                    lines.append("      open: \(yamlQuoted(openURL))")
                }
            }
            if let firstRouteID {
                let chosenTarget = genericPlatforms.contains(.web) ? "web" : genericPlatforms[0].rawValue
                matrixDefaultRoute = (firstRouteID, chosenTarget)
            }
        } else if !genericPlatforms.isEmpty, primaryScheme != nil || !schemesByPlatform.isEmpty || genericPlatforms.contains(.web) {
            lines.append("routes:")
            lines.append("  home:")
            lines.append("    title: \"Home\"")
            for platform in genericPlatforms {
                let openURL: String
                if platform == .web {
                    openURL = "/"
                } else {
                    let scheme = resolvedScheme(
                        for: platform,
                        schemesByPlatform: schemesByPlatform,
                        routesManifestScheme: routesInfo?.deepLinkScheme,
                        fallbackScheme: primaryScheme,
                        projectId: projectId
                    )
                    openURL = "\(scheme)://home"
                }
                lines.append("    \(platform.rawValue):")
                lines.append("      open: \(yamlQuoted(openURL))")
            }
            let chosenTarget = genericPlatforms.contains(.web) ? "web" : genericPlatforms[0].rawValue
            matrixDefaultRoute = ("home", chosenTarget)
        }

        if let first = demoClients.first {
            if matrixDefaultRoute == nil {
                lines.append("routes:")
                matrixDefaultRoute = ("populated", first.targetID)
            }
            for state in demoStates where !boundStates.contains(state) {
                appendRoute(state, title: state == "prefs" ? "Preferences" : state.capitalized)
            }
        }

        if let legacyManifest, !legacyManifest.flows.isEmpty {
            lines.append("flows:")
            for flowID in legacyManifest.flows.keys.sorted() {
                guard let steps = legacyManifest.flows[flowID], !steps.isEmpty else { continue }
                lines.append("  \(yamlKey(flowID)):")
                for step in steps {
                    lines.append("    - from: \(yamlQuoted(step.from))")
                    lines.append("      action:")
                    for actionLine in renderFlowAction(step.action) {
                        lines.append("        \(actionLine)")
                    }
                    lines.append("      to: \(yamlQuoted(step.to))")
                    if let expect = step.expect {
                        let expectLines = renderFlowExpectation(expect)
                        if !expectLines.isEmpty {
                            lines.append("      expect:")
                            for expectLine in expectLines {
                                lines.append("        \(expectLine)")
                            }
                        }
                    }
                }
            }
        }

        // Default matrix scenario so `faber matrix --manifest` works out of the box
        if let defaultCell = matrixDefaultRoute {
            lines.append("matrix:")
            if !demoClients.contains(where: { $0.targetID == defaultCell.targetID }) {
                lines.append("  default:")
                lines.append("    target: \(yamlQuoted(defaultCell.targetID))")
                lines.append("    route: \(yamlQuoted(defaultCell.routeID))")
                lines.append("    theme: light")
            }
            for client in demoClients {
                for state in demoStates {
                    lines.append("  \(client.targetID)-\(state):")
                    lines.append("    target: \(client.targetID)")
                    lines.append("    route: \(state)")
                    lines.append("    theme: light")
                }
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func defaultPlatformEraYAML(for platform: FaberPlatform, linuxClients: [LinuxClient]) -> String {
        String(cString: faber_repo_era_v1(
            platform.rawValue, linuxClients.contains { $0.desktop == .gnome }, linuxClients.contains { $0.desktop == .kde }
        ))
    }

    private static func renderRouteFixtureOptions(_ opts: FaberManifest.RouteFixtureOptions) -> [String] {
        var out: [String] = []
        if let desc = trimmedNonEmpty(opts.description) {
            out.append("description: \(yamlQuoted(desc))")
        }
        if let qp = opts.queryParams, !qp.isEmpty {
            let pairs = qp.keys.sorted().map { k in
                "\(yamlQuoted(k)): \(yamlQuoted(qp[k] ?? ""))"
            }.joined(separator: ", ")
            out.append("queryParams: {\(pairs)}")
        }
        if let seed = trimmedNonEmpty(opts.seedData) {
            out.append("seedData: \(yamlQuoted(seed))")
        }
        if let theme = opts.theme {
            out.append("theme: \(theme.rawValue)")
        }
        return out
    }

    private static func renderFlowAction(_ action: FaberManifest.FlowAction) -> [String] {
        var out: [String] = ["op: \(action.op.rawValue)"]
        if let target = trimmedNonEmpty(action.target) { out.append("target: \(yamlQuoted(target))") }
        if let x = action.x { out.append("x: \(x)") }
        if let y = action.y { out.append("y: \(y)") }
        if let endX = action.endX { out.append("endX: \(endX)") }
        if let endY = action.endY { out.append("endY: \(endY)") }
        if let text = action.text { out.append("text: \(yamlQuoted(text))") }
        if let key = trimmedNonEmpty(action.key) { out.append("key: \(yamlQuoted(key))") }
        if let posture = action.posture { out.append("posture: \(posture.rawValue)") }
        if let durationMs = action.durationMs { out.append("durationMs: \(durationMs)") }
        if let delta = action.delta, !delta.isEmpty {
            let nums = delta.map { String($0) }.joined(separator: ", ")
            out.append("delta: [\(nums)]")
        }
        return out
    }

    private static func renderFlowExpectation(_ expect: FaberManifest.FlowExpectation) -> [String] {
        var out: [String] = []
        if let route = trimmedNonEmpty(expect.route) {
            out.append("route: \(yamlQuoted(route))")
        }
        if let assertions = expect.assertions, !assertions.isEmpty {
            let rendered = assertions.map(yamlQuoted).joined(separator: ", ")
            out.append("assertions: [\(rendered)]")
        }
        return out
    }

    private static func resolvedTargetApp(
        platform: FaberPlatform,
        routesInfo: RoutesJSONInfo?,
        legacyManifest: FaberManifest?,
        detectedNextJS: Bool,
        discovery: RepoTargetDiscoverySnapshot
    ) -> String? {
        if let legacyApp = trimmedNonEmpty(legacyManifest?.targets[platform.rawValue]?.app) {
            return legacyApp
        }
        switch platform {
        case .web:
            if let fromRoutes = routesInfo?.webBaseURL { return fromRoutes }
            if discovery.webStaticDir != nil { return "http://127.0.0.1:4173" }
            if let port = discovery.webDetectedPort { return "http://127.0.0.1:\(port)" }
            return detectedNextJS ? "http://127.0.0.1:3000" : "http://127.0.0.1:5173"
        case .macos: return routesInfo?.macOSBundleID ?? discovery.appIDs[.macos]
        case .ios: return routesInfo?.iosBundleID ?? discovery.appIDs[.ios]
        case .android: return routesInfo?.androidPackage ?? discovery.appIDs[.android]
        case .windows: return routesInfo?.windowsProcess ?? discovery.appIDs[.windows]
        case .harmony: return routesInfo?.harmonyBundleID ?? discovery.appIDs[.harmony]
        case .linux: return discovery.appIDs[.linux]
        }
    }

    private static func resolvedScheme(
        for platform: FaberPlatform,
        schemesByPlatform: [FaberPlatform: [String]],
        routesManifestScheme: String?,
        fallbackScheme: String?,
        projectId: String
    ) -> String {
        let manifest = routesManifestScheme.flatMap { isValidCustomScheme($0) ? $0.lowercased() : nil }
        return choose(manifest, schemesByPlatform[platform]?.first, fallbackScheme, fallback: projectId)
    }

    private static func routeIDFromWebPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return "home" }
        return sanitizeProjectID(trimmed)
    }

    private static func defaultPosture(for platform: FaberPlatform) -> FaberPosture {
        Probe.phone(platform.rawValue) == 1 ? .phone : .desktop
    }

    private static func yamlKey(_ key: String) -> String {
        if hasMatch(yamlBareKeyRegex, in: key) {
            return key
        }
        return yamlQuoted(key)
    }

    public static func yamlQuoted(_ value: String) -> String {
        var out = "\""
        out.reserveCapacity(value.count + 2)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x08: out += "\\b"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0C: out += "\\f"
            case 0x0D: out += "\\r"
            case 0x00...0x1F, 0x7F, 0x85, 0x2028, 0x2029:
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    // MARK: - Small File & Regex Helpers

    private static func readSmallData(at url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize,
              size <= maxReadBytes
        else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    private static func readSmallText(at url: URL) -> String? {
        guard let data = readSmallData(at: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func hasMatch(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[r])
    }

    private static func allMatches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match -> String? in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }
}
