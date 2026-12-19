import FaberCore
import FaberProtocol
import Foundation

struct RepoInitReport: Codable, Equatable, Sendable {
    let repoPath: String
    let appName: String
    let detectedPlatforms: [String]
    let tokenPrefixes: [String]
    let deepLinkSchemes: [String]
    let routesFile: String?
    let generatedYaml: String
    let wroteFile: Bool
    let faberYamlPath: String
}

enum RepoInitAnalyzer {
    private static let ignoredDirectories: Set<String> = [
        ".git", ".wt", "worktrees", "node_modules", ".build", ".swiftpm",
        ".next", ".nuxt", ".svelte-kit", ".gradle", "DerivedData", "Pods",
        "Carthage", "vendor", "third_party", "target", "bin", "obj", "dist",
        "build", "out", ".cache", "coverage", "__pycache__", ".venv", "venv",
        ".idea", ".vscode", ".turbo",
    ]

    private static let ignoredDirectoryExtensions: Set<String> = [
        "app", "framework", "xcframework", "xcassets", "dSYM", "bundle",
    ]

    private static let ignoredCSSPrefixes: Set<String> = [
        "tw", "webkit", "moz", "ms", "o", "bs", "chakra", "mantine", "mui",
        "ant", "radix", "shadcn", "next", "vite", "sb", "storybook", "fa",
        "swiper", "toastify", "color", "font", "spacing", "space", "size",
        "radius", "shadow", "border", "bg", "fg", "text", "surface", "accent",
        "primary", "secondary", "neutral", "gray", "grey", "slate", "zinc",
        "red", "blue", "green", "yellow", "orange", "purple", "pink", "white",
        "black", "z", "transition", "duration", "ease", "opacity", "width",
        "height", "padding", "margin", "gap", "grid", "flex", "line", "letter",
        "icon", "btn", "button", "input", "card", "modal", "nav", "header",
        "footer", "sidebar", "table", "list", "badge", "tag", "tooltip",
        "focus", "hover", "active", "disabled", "error", "warning", "success",
        "info", "dark", "light", "theme", "brand", "app", "ui", "sys", "ref",
        "comp", "md", "mat", "fluent", "win", "apple", "ios", "macos",
        "android", "harmony", "muted", "danger", "destructive", "chart",
        "layout", "touch", "terminal", "popover", "ring", "foreground",
        "background", "container", "section", "content", "panel", "drawer",
        "dialog", "sheet", "menu", "tab", "tabs", "pill", "chip", "avatar",
        "spinner", "skeleton", "progress", "slider", "switch", "checkbox",
        "radio", "select", "textarea", "label", "form", "field", "link",
        "code", "kbd", "prose", "scroll", "scrollbar", "backdrop", "overlay",
        "elevated", "subtle", "strong", "inverse", "status", "positive",
        "negative", "caution", "critical",
    ]

    private static let ignoredURLSchemes: Set<String> = [
        "http", "https", "file", "about", "data", "mailto", "tel", "sms",
        "geo", "javascript", "ws", "wss", "content", "market", "package",
    ]

    private static let maxScanDepth = 6
    private static let maxVisitedFiles = 20_000
    private static let maxReadBytes = 256 * 1024
    private static let maxRoutesReadBytes = 16 * 1024 * 1024

    // Precompiled regular expressions (zero per-file recompilation)
    private static let swiftPackageNameRegex = try! NSRegularExpression(pattern: #"name:\s*"([^"]+)""#)
    private static let projectYmlNameRegex = try! NSRegularExpression(pattern: #"(?m)^name:\s*["']?([A-Za-z0-9 _.-]+?)["']?\s*$"#)
    private static let wordMacOSRegex = try! NSRegularExpression(pattern: #"\bmacOS\b"#)
    private static let wordIOSRegex = try! NSRegularExpression(pattern: #"\biOS\b"#)
    private static let windowsProtocolRegex = try! NSRegularExpression(pattern: #"Protocol[^>]*\bName="([^"]+)""#)
    private static let androidSchemeRegex = try! NSRegularExpression(pattern: #"android:scheme="([^"]+)""#)
    private static let harmonySchemeRegex = try! NSRegularExpression(pattern: #""scheme"\s*:\s*"([^"]+)""#)
    private static let cssPrefixRegex = try! NSRegularExpression(pattern: #"--([a-z][a-z0-9]{1,24})-[a-z0-9-]+"#)
    private static let codeTokenDeclRegex = try! NSRegularExpression(pattern: #"\b(?:enum|struct|object|class)\s+(DS|[A-Z][A-Za-z0-9]*Tokens)\b"#)
    private static let tsExportTokenRegex = try! NSRegularExpression(pattern: #"\bexport\s+(?:const|enum)\s+(DS|[A-Z][A-Za-z0-9]*Tokens)\b"#)
    private static let plistSchemesBlockRegex = try! NSRegularExpression(pattern: #"<key>\s*CFBundleURLSchemes\s*</key>\s*<array>([\s\S]*?)</array>"#)
    private static let plistStringItemRegex = try! NSRegularExpression(pattern: #"<string>\s*([^<\s]+)\s*</string>"#)
    private static let yamlInlineSchemesRegex = try! NSRegularExpression(pattern: #"CFBundleURLSchemes:\s*\[([^\]]+)\]"#)
    private static let validSchemeRegex = try! NSRegularExpression(pattern: #"^[a-z][a-z0-9+.-]*$"#)
    private static let yamlBareKeyRegex = try! NSRegularExpression(pattern: #"^[A-Za-z_][A-Za-z0-9_-]*$"#)
    private static let webRoutePathRegex = try! NSRegularExpression(pattern: #"(?:\bpath\s*:\s*|\b(?:to|href)\s*=\s*)["'](/[^"'\s*?#:{}]*)["']"#)

    static func analyze(directory: String, write: Bool, force: Bool) throws -> RepoInitReport {
        let fm = FileManager.default
        let expanded = (directory as NSString).expandingTildeInPath
        let repoURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: repoURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.runtime("Directory does not exist: \(repoURL.path)")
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

            // Route manifests & web route files (collect candidates first; parse winning manifest after walk)
            if lowerName == "faber.routes.json" || lowerName == "routes.json" {
                let prio: Int
                if lowerName == "faber.routes.json" {
                    prio = rel == "contracts/faber.routes.json" ? 1 : (rel == "faber.routes.json" ? 2 : 3)
                } else {
                    prio = rel == "contracts/routes.json" ? 4 : (rel == "routes.json" ? 5 : 6)
                }
                routeCandidates.append(RouteFileCandidate(
                    priority: prio,
                    relativePath: rel,
                    url: url,
                    isFaberRoutes: lowerName == "faber.routes.json",
                    isJSONManifest: true
                ))
            } else if isWebRoutesFile(relativePath: rel) {
                routeCandidates.append(RouteFileCandidate(
                    priority: 10,
                    relativePath: rel,
                    url: url,
                    isFaberRoutes: false,
                    isJSONManifest: false
                ))
                webRouteFileURLs.append(url)
            }

            // Apple: Package.swift, *.xcodeproj, project.yml, Info.plist
            if name == "Package.swift" {
                appleMarkerRelPaths.append(rel)
                if let text = readSmallText(at: url) {
                    if swiftPackageName == nil {
                        swiftPackageName = trimmedNonEmpty(firstMatch(swiftPackageNameRegex, in: text))
                    }
                    if text.contains(".macOS(") {
                        recordPlatform(.macos, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                    }
                    if text.contains(".iOS(") {
                        recordPlatform(.ios, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                    }
                }
            } else if ext == "xcodeproj" {
                appleMarkerRelPaths.append(rel)
                if slnOrXcodeprojName == nil {
                    slnOrXcodeprojName = trimmedNonEmpty(url.deletingPathExtension().lastPathComponent)
                }
                let pbx = url.appendingPathComponent("project.pbxproj")
                if let text = readSmallText(at: pbx) {
                    if text.contains("MACOSX_DEPLOYMENT_TARGET") {
                        recordPlatform(.macos, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                    }
                    if text.contains("IPHONEOS_DEPLOYMENT_TARGET") {
                        recordPlatform(.ios, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                    }
                }
            } else if lowerName == "project.yml" {
                appleMarkerRelPaths.append(rel)
                if let text = readSmallText(at: url) {
                    if projectYmlName == nil {
                        projectYmlName = trimmedNonEmpty(firstMatch(projectYmlNameRegex, in: text))
                    }
                    var ymlPlatforms: [FaberPlatform] = []
                    if hasMatch(wordMacOSRegex, in: text) {
                        recordPlatform(.macos, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                        ymlPlatforms.append(.macos)
                    }
                    if hasMatch(wordIOSRegex, in: text) {
                        recordPlatform(.ios, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                        ymlPlatforms.append(.ios)
                    }
                    let schemeTargets = ymlPlatforms.isEmpty ? [.macos, .ios] : ymlPlatforms
                    for scheme in extractYAMLURLSchemes(from: text) {
                        recordScheme(scheme, for: schemeTargets)
                    }
                }
            } else if name == "Info.plist" {
                appleMarkerRelPaths.append(rel)
                if let text = readSmallText(at: url) {
                    var plistPlatforms: [FaberPlatform] = []
                    if text.contains("LSMinimumSystemVersion") || text.contains("NSPrincipalClass") {
                        recordPlatform(.macos, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                        plistPlatforms.append(.macos)
                    }
                    if text.contains("UIRequiredDeviceCapabilities")
                        || text.contains("UIApplicationSceneManifest")
                        || text.contains("LSRequiresIPhoneOS")
                    {
                        recordPlatform(.ios, topDir: topDir)
                        appleExplicitScopes.insert(appleScope)
                        plistPlatforms.append(.ios)
                    }
                    if plistPlatforms.isEmpty {
                        let lowerRel = rel.lowercased()
                        if lowerRel.contains("ios") {
                            plistPlatforms = [.ios]
                        } else if lowerRel.contains("macos") {
                            plistPlatforms = [.macos]
                        } else {
                            plistPlatforms = [.macos, .ios]
                        }
                    }
                    for scheme in extractPlistURLSchemes(from: text) {
                        recordScheme(scheme, for: plistPlatforms)
                    }
                }
            }

            // Windows: *.csproj, *.sln, Package.appxmanifest
            if ext == "csproj" || ext == "sln" || lowerName == "package.appxmanifest" {
                recordPlatform(.windows, topDir: topDir)
                if ext == "sln", slnOrXcodeprojName == nil {
                    slnOrXcodeprojName = trimmedNonEmpty(url.deletingPathExtension().lastPathComponent)
                }
                if lowerName == "package.appxmanifest", let text = readSmallText(at: url) {
                    for scheme in allMatches(windowsProtocolRegex, in: text) {
                        recordScheme(scheme, for: [.windows])
                    }
                }
            }

            // Android: build.gradle, build.gradle.kts, AndroidManifest.xml
            if lowerName == "build.gradle" || lowerName == "build.gradle.kts" || name == "AndroidManifest.xml" {
                recordPlatform(.android, topDir: topDir)
                if name == "AndroidManifest.xml", let text = readSmallText(at: url) {
                    for scheme in allMatches(androidSchemeRegex, in: text) {
                        recordScheme(scheme, for: [.android])
                    }
                }
            }

            // HarmonyOS: oh-package.json5, AppScope/app.json5, module.json5
            if lowerName == "oh-package.json5" || rel.lowercased().hasSuffix("appscope/app.json5") {
                recordPlatform(.harmony, topDir: topDir)
            } else if lowerName == "module.json5" {
                recordPlatform(.harmony, topDir: topDir)
                if let text = readSmallText(at: url) {
                    for scheme in allMatches(harmonySchemeRegex, in: text) {
                        recordScheme(scheme, for: [.harmony])
                    }
                }
            }

            // Web: vite.config.*, next.config.*, nuxt.config.*, svelte.config.*, astro.config.*, package.json
            if lowerName.hasPrefix("vite.config.")
                || lowerName.hasPrefix("next.config.")
                || lowerName.hasPrefix("nuxt.config.")
                || lowerName.hasPrefix("svelte.config.")
                || lowerName.hasPrefix("astro.config.")
            {
                if lowerName.hasPrefix("next.config.") {
                    detectedNextJS = true
                }
                recordPlatform(.web, topDir: topDir)
            } else if lowerName == "package.json" {
                if let pkg = parsePackageJSON(at: url) {
                    if rel == "package.json", rootPackageJSONName == nil {
                        rootPackageJSONName = pkg.name
                    }
                    if pkg.hasNextJS {
                        detectedNextJS = true
                    }
                    if pkg.hasWebMarkers {
                        recordPlatform(.web, topDir: topDir)
                    }
                }
            }

            // Linux: *.desktop, meson.build, Cargo.toml / CMakeLists.txt with desktop markers
            if ext == "desktop" || lowerName == "meson.build" {
                recordPlatform(.linux, topDir: topDir)
            } else if name == "Cargo.toml" || name == "CMakeLists.txt" {
                if let text = readSmallText(at: url), hasLinuxDesktopMarkers(text) {
                    recordPlatform(.linux, topDir: topDir)
                }
            }

            // Design token CSS custom properties
            if ext == "css" || ext == "scss" || ext == "less" {
                if let text = readSmallText(at: url) {
                    let isTokenFile = isTokenPath(rel)
                    for rawPrefix in allMatches(cssPrefixRegex, in: text) {
                        let prefix = rawPrefix.lowercased()
                        guard !ignoredCSSPrefixes.contains(prefix) else { continue }
                        cssPrefixCounts[prefix, default: 0] += 1
                        if isTokenFile {
                            cssTokenFilePrefixes.insert(prefix)
                        }
                    }
                }
            }

            // Code token enums/namespaces (Swift / TS / Kotlin / ArkTS)
            if ["swift", "ts", "tsx", "kt", "ets"].contains(ext), isTokenPath(rel) {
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
            guard !appleExplicitScopes.contains(scope) else { continue }
            let targetPlatform: FaberPlatform = rel.lowercased().contains("ios") ? .ios : .macos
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
        let orderedPlatforms = FaberPlatform.allCases.filter { platforms.contains($0) }
        let detectedPlatformNames = orderedPlatforms.map(\.rawValue)

        let discoveredCSSPrefixes = cssPrefixCounts
            .filter { prefix, count in
                count >= 3 || (count >= 2 && cssTokenFilePrefixes.contains(prefix))
            }
            .sorted { lhs, rhs in
                let lhsInTokens = cssTokenFilePrefixes.contains(lhs.key)
                let rhsInTokens = cssTokenFilePrefixes.contains(rhs.key)
                if lhsInTokens != rhsInTokens { return lhsInTokens }
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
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
            detectedNextJS: detectedNextJS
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
                throw CLIError.runtime(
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
                    if ignoredDirectories.contains(name) { continue }
                    let ext = item.pathExtension.lowercased()
                    if ext == "xcodeproj" {
                        results.append(WalkEntry(relativePath: rel, url: item))
                        continue
                    }
                    if ignoredDirectoryExtensions.contains(ext) { continue }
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

    private static func isWebRoutesFile(relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        let candidates = [
            "src/routes.ts", "src/routes.tsx", "src/routes.js", "src/routes.jsx",
            "src/router.ts", "src/router.tsx", "src/router.js", "src/router.jsx",
            "app/routes.ts", "app/routes.tsx",
        ]
        return candidates.contains { lower == $0 || lower.hasSuffix("/\($0)") }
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
                guard normalized.hasPrefix("/"),
                      !normalized.hasPrefix("//"),
                      !normalized.contains("..")
                else { continue }
                if seen.insert(normalized).inserted {
                    paths.append(normalized)
                }
            }
        }
        return Array(paths.prefix(16))
    }

    private static func isTokenPath(_ relativePath: String) -> Bool {
        let lower = relativePath.lowercased()
        return lower.contains("token")
            || lower.contains("theme")
            || lower.contains("designsystem")
            || lower.contains("design-system")
            || lower.contains("/ds/")
            || lower.hasPrefix("ds/")
    }

    private static func hasLinuxDesktopMarkers(_ text: String) -> Bool {
        let lower = text.lowercased()
        let markers = [
            "gtk4", "gtk-rs", "libadwaita", "adw", "iced", "egui", "eframe",
            "slint", "tauri", "relm4", "fltk", "qt5", "qt6", "wxwidgets",
            "sdl2", "wayland", "x11", "gdk", "pkg_check_modules(gtk",
        ]
        return markers.contains { lower.contains($0) }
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
        LinuxDesktop.allCases.compactMap { desktop in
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
            if let makefile = text("Makefile"), makefile.split(separator: "\n").contains(where: { $0.hasPrefix("build:") }),
               let match = makefile.firstMatch(of: /go build -o build\/([A-Za-z0-9][A-Za-z0-9._-]*) \.\/cmd\/\1(?:\s|$)/),
               paths.contains("core"), match.1 == "mochie-\(desktop.rawValue)",
               let main = text("cmd/\(match.1)/main_linux.go") ?? text("cmd/\(match.1)/main.go") {
                let demo = main.contains(#""demo-state""#) && main.contains(#""color-scheme""#)
                    && main.contains(demoStates.joined(separator: "|"))
                return LinuxClient(desktop: desktop, sourcePaths: paths,
                                   executable: "\(path)/build/\(match.1)", supportsDemo: demo)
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
                throw CLIError.runtime("Invalid JSON in '\(url.path)': \(error.localizedDescription)")
            }
            return nil
        }
        guard let obj = parsedObj as? [String: Any] else {
            if strictLegacy {
                throw CLIError.runtime("Expected top-level JSON object in '\(url.path)'.")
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
                    throw CLIError.runtime("Failed to parse legacy route manifest '\(url.path)': \(error.localizedDescription)")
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
                throw CLIError.runtime("Route manifest '\(url.path)' exceeds \(maxRoutesReadBytes) bytes limit.")
            }
            return nil
        }
        return try Data(contentsOf: url)
    }

    private static func normalizeWebBaseURL(_ url: String?) -> String? {
        guard let url = trimmedNonEmpty(url) else { return nil }
        if url.contains("://") { return url }
        let lower = url.lowercased()
        if lower.hasPrefix("localhost") || lower.hasPrefix("127.0.0.1") || lower.hasPrefix("[::1]") {
            return "http://" + url
        }
        return url.contains(".") || url.contains(":") ? "https://" + url : url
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

        let webDeps: Set<String> = [
            "vite", "next", "nuxt", "svelte", "@sveltejs/kit", "astro",
            "react", "react-dom", "vue", "@angular/core", "solid-js", "preact",
            "webpack", "parcel",
        ]
        let webScriptTokens = ["vite", "next ", "nuxt", "svelte-kit", "astro", "react-scripts", "webpack", "ng serve"]

        let hasNextJS = deps.keys.contains("next") || scripts.values.contains { $0.lowercased().contains("next ") }
        let hasWebDep = deps.keys.contains { webDeps.contains($0) }
        let hasWebScript = scripts.values.contains { script in
            let lower = script.lowercased()
            return webScriptTokens.contains { lower.contains($0) }
        }
        return PackageJSONInfo(
            name: name,
            hasWebMarkers: hasWebDep || hasWebScript,
            hasNextJS: hasNextJS
        )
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
        guard !lower.isEmpty,
              !ignoredURLSchemes.contains(lower),
              !lower.contains("$"),
              !lower.contains("{"),
              !lower.contains("}"),
              hasMatch(validSchemeRegex, in: lower)
        else {
            return false
        }
        return true
    }

    private static func resolveAppName(
        routesManifestAppName: String?,
        projectYmlName: String?,
        slnOrXcodeprojName: String?,
        rootPackageJSONName: String?,
        swiftPackageName: String?,
        repoURL: URL
    ) -> String {
        if let name = trimmedNonEmpty(routesManifestAppName) { return name }
        if let name = trimmedNonEmpty(projectYmlName) { return name }
        if let name = trimmedNonEmpty(slnOrXcodeprojName) { return name }
        if let rawPkg = trimmedNonEmpty(rootPackageJSONName) {
            let cleaned = rawPkg.hasPrefix("@") ? String(rawPkg.split(separator: "/").last ?? Substring(rawPkg)) : rawPkg
            if let final = trimmedNonEmpty(cleaned) { return final }
        }
        if let name = trimmedNonEmpty(swiftPackageName) { return name }
        return trimmedNonEmpty(repoURL.lastPathComponent) ?? "App"
    }

    private static func sanitizeProjectID(_ appName: String) -> String {
        let lowered = appName.lowercased()
        var result = ""
        var lastWasDash = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                result.append(ch)
                lastWasDash = false
            } else if !lastWasDash && !result.isEmpty {
                result.append("-")
                lastWasDash = true
            }
        }
        while result.hasSuffix("-") { result.removeLast() }
        return result.isEmpty ? "app" : result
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
        detectedNextJS: Bool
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
                detectedNextJS: detectedNextJS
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
        switch platform {
        case .macos:
            return "{minOS: \"26.0\", targetOS: \"26.0\"}"
        case .ios:
            return "{minOS: \"26.0\", targetOS: \"26.0\"}"
        case .windows:
            return "{minOS: \"10.0.19041\", targetOS: \"10.0.26100\", winAppSDK: \"1.8\"}"
        case .android:
            return "{minSdk: 34, targetSdk: 36, compileSdk: 36, material: \"1.4\"}"
        case .harmony:
            return "{compatible: \"6.0.0(20)\", target: \"6.0.0(20)\", compile: \"6.0.0(20)\"}"
        case .linux:
            let gtk = #"gtk: "4.16", libadwaita: "1.7""#
            let qt = #"qt: "6.6", kirigami: "6.0""#
            let pairs = linuxClients.isEmpty ? [gtk] : linuxClients.map { $0.desktop == .gnome ? gtk : qt }
            return "{\(pairs.joined(separator: ", "))}"
        case .web:
            return "{baseline: \"2026\", wcag: \"2.2\"}"
        }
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
        detectedNextJS: Bool
    ) -> String? {
        if let legacyApp = trimmedNonEmpty(legacyManifest?.targets[platform.rawValue]?.app) {
            return legacyApp
        }
        switch platform {
        case .web:
            return routesInfo?.webBaseURL ?? (detectedNextJS ? "http://127.0.0.1:3000" : "http://127.0.0.1:5173")
        case .macos: return routesInfo?.macOSBundleID
        case .ios: return routesInfo?.iosBundleID
        case .android: return routesInfo?.androidPackage
        case .windows: return routesInfo?.windowsProcess
        case .harmony: return routesInfo?.harmonyBundleID
        case .linux: return nil
        }
    }

    private static func resolvedScheme(
        for platform: FaberPlatform,
        schemesByPlatform: [FaberPlatform: [String]],
        routesManifestScheme: String?,
        fallbackScheme: String?,
        projectId: String
    ) -> String {
        if let manifestScheme = routesManifestScheme, isValidCustomScheme(manifestScheme) {
            return manifestScheme.lowercased()
        }
        if let platformScheme = schemesByPlatform[platform]?.first {
            return platformScheme
        }
        if let fallbackScheme {
            return fallbackScheme
        }
        return projectId
    }

    private static func routeIDFromWebPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmed.isEmpty { return "home" }
        return sanitizeProjectID(trimmed)
    }

    private static func defaultPosture(for platform: FaberPlatform) -> FaberPosture {
        switch platform {
        case .macos, .windows, .linux, .web:
            return .desktop
        case .ios, .android, .harmony:
            return .phone
        }
    }

    private static func yamlKey(_ key: String) -> String {
        if hasMatch(yamlBareKeyRegex, in: key) {
            return key
        }
        return yamlQuoted(key)
    }

    static func yamlQuoted(_ value: String) -> String {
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
