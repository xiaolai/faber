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
        ".git", ".wt", "node_modules", ".build", ".swiftpm", ".next", ".nuxt",
        ".svelte-kit", ".gradle", "DerivedData", "Pods", "Carthage", "target",
        "bin", "obj", "dist", "build", "out", ".cache", "coverage",
        "__pycache__", ".venv", "venv", ".idea", ".vscode", ".turbo",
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
    private static let maxReadBytes = 256 * 1024

    static func analyze(directory: String, write: Bool, force: Bool) throws -> RepoInitReport {
        let fm = FileManager.default
        let expanded = (directory as NSString).expandingTildeInPath
        let repoURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL

        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: repoURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.runtime("Directory does not exist: \(repoURL.path)")
        }

        let files = collectFiles(under: repoURL, maxDepth: maxScanDepth)

        var platforms = Set<FaberPlatform>()
        var platformSourcePaths: [FaberPlatform: [String]] = [:]
        var deepLinkSchemes = Set<String>()
        var cssPrefixCounts: [String: Int] = [:]
        var cssTokenFilePrefixes = Set<String>()
        var codeTokenNamespaces = Set<String>()

        var routesFileCandidate: (priority: Int, relativePath: String)?
        var routesManifestAppName: String?
        var routesManifestWebURL: String?
        var routesManifestTargets: [String: String] = [:]
        var routesManifestMacBundleID: String?

        var projectYmlName: String?
        var slnOrXcodeprojName: String?
        var rootPackageJSONName: String?
        var swiftPackageName: String?

        var appleMarkerFiles: [(rel: String, url: URL)] = []
        var appleExplicitPlatformFound = false

        for entry in files {
            let rel = entry.relativePath
            let url = entry.url
            let name = url.lastPathComponent
            let lowerName = name.lowercased()
            let ext = url.pathExtension.lowercased()
            let topDir = topDirectory(of: rel)

            // Route manifests
            if lowerName == "faber.routes.json" {
                let prio = rel == "contracts/faber.routes.json" ? 1 : (rel == "faber.routes.json" ? 2 : 3)
                updateRouteCandidate(&routesFileCandidate, priority: prio, path: rel)
                if let info = parseRoutesJSON(at: url) {
                    if routesManifestAppName == nil { routesManifestAppName = info.app }
                    if let scheme = info.deepLinkScheme, isValidCustomScheme(scheme) {
                        deepLinkSchemes.insert(scheme.lowercased())
                    }
                    if routesManifestWebURL == nil { routesManifestWebURL = info.webBaseURL }
                    if routesManifestMacBundleID == nil { routesManifestMacBundleID = info.macOSBundleID }
                    for (k, v) in info.targets where routesManifestTargets[k] == nil {
                        routesManifestTargets[k] = v
                    }
                }
            } else if lowerName == "routes.json" {
                let prio = rel == "contracts/routes.json" ? 4 : (rel == "routes.json" ? 5 : 6)
                updateRouteCandidate(&routesFileCandidate, priority: prio, path: rel)
                if let info = parseRoutesJSON(at: url) {
                    if routesManifestAppName == nil { routesManifestAppName = info.app }
                    if let scheme = info.deepLinkScheme, isValidCustomScheme(scheme) {
                        deepLinkSchemes.insert(scheme.lowercased())
                    }
                }
            } else if isWebRoutesFile(relativePath: rel) {
                updateRouteCandidate(&routesFileCandidate, priority: 10, path: rel)
            }

            // Apple: Package.swift, *.xcodeproj, project.yml, Info.plist
            if name == "Package.swift" {
                appleMarkerFiles.append((rel, url))
                if let text = readSmallText(at: url) {
                    if swiftPackageName == nil {
                        swiftPackageName = firstRegexGroup(#"name:\s*"([^"]+)""#, in: text)
                    }
                    let hasMac = text.contains(".macOS(")
                    let hasIOS = text.contains(".iOS(")
                    if hasMac {
                        platforms.insert(.macos)
                        addSourcePath(topDir, for: .macos, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                    if hasIOS {
                        platforms.insert(.ios)
                        addSourcePath(topDir, for: .ios, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                }
            } else if ext == "xcodeproj" {
                appleMarkerFiles.append((rel, url))
                if slnOrXcodeprojName == nil {
                    slnOrXcodeprojName = url.deletingPathExtension().lastPathComponent
                }
                let pbx = url.appendingPathComponent("project.pbxproj")
                if let text = readSmallText(at: pbx) {
                    if text.contains("MACOSX_DEPLOYMENT_TARGET") {
                        platforms.insert(.macos)
                        addSourcePath(topDir, for: .macos, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                    if text.contains("IPHONEOS_DEPLOYMENT_TARGET") {
                        platforms.insert(.ios)
                        addSourcePath(topDir, for: .ios, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                }
            } else if lowerName == "project.yml" {
                appleMarkerFiles.append((rel, url))
                if let text = readSmallText(at: url) {
                    if projectYmlName == nil {
                        projectYmlName = firstRegexGroup(#"(?m)^name:\s*["']?([A-Za-z0-9 _.-]+?)["']?\s*$"#, in: text)
                    }
                    if text.range(of: #"\bmacOS\b"#, options: .regularExpression) != nil {
                        platforms.insert(.macos)
                        addSourcePath(topDir, for: .macos, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                    if text.range(of: #"\biOS\b"#, options: .regularExpression) != nil {
                        platforms.insert(.ios)
                        addSourcePath(topDir, for: .ios, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                    for scheme in extractYAMLURLSchemes(from: text) where isValidCustomScheme(scheme) {
                        deepLinkSchemes.insert(scheme.lowercased())
                    }
                }
            } else if name == "Info.plist" {
                appleMarkerFiles.append((rel, url))
                if let text = readSmallText(at: url) {
                    if text.contains("LSMinimumSystemVersion") || text.contains("NSPrincipalClass") {
                        platforms.insert(.macos)
                        addSourcePath(topDir, for: .macos, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                    if text.contains("UIRequiredDeviceCapabilities")
                        || text.contains("UIApplicationSceneManifest")
                        || text.contains("LSRequiresIPhoneOS")
                    {
                        platforms.insert(.ios)
                        addSourcePath(topDir, for: .ios, into: &platformSourcePaths)
                        appleExplicitPlatformFound = true
                    }
                    for scheme in extractPlistURLSchemes(from: text) where isValidCustomScheme(scheme) {
                        deepLinkSchemes.insert(scheme.lowercased())
                    }
                }
            }

            // Windows: *.csproj, *.sln, Package.appxmanifest
            if ext == "csproj" || ext == "sln" || lowerName == "package.appxmanifest" {
                platforms.insert(.windows)
                addSourcePath(topDir, for: .windows, into: &platformSourcePaths)
                if ext == "sln", slnOrXcodeprojName == nil {
                    slnOrXcodeprojName = url.deletingPathExtension().lastPathComponent
                }
                if lowerName == "package.appxmanifest", let text = readSmallText(at: url) {
                    for scheme in allRegexGroup1(#"Protocol[^>]*\bName="([^"]+)""#, in: text) where isValidCustomScheme(scheme) {
                        deepLinkSchemes.insert(scheme.lowercased())
                    }
                }
            }

            // Android: build.gradle, build.gradle.kts, AndroidManifest.xml
            if lowerName == "build.gradle" || lowerName == "build.gradle.kts" || name == "AndroidManifest.xml" {
                platforms.insert(.android)
                addSourcePath(topDir, for: .android, into: &platformSourcePaths)
                if name == "AndroidManifest.xml", let text = readSmallText(at: url) {
                    for scheme in allRegexGroup1(#"android:scheme="([^"]+)""#, in: text) where isValidCustomScheme(scheme) {
                        deepLinkSchemes.insert(scheme.lowercased())
                    }
                }
            }

            // HarmonyOS: oh-package.json5, AppScope/app.json5, module.json5
            if lowerName == "oh-package.json5" || rel.lowercased().hasSuffix("appscope/app.json5") {
                platforms.insert(.harmony)
                addSourcePath(topDir, for: .harmony, into: &platformSourcePaths)
            } else if lowerName == "module.json5", let text = readSmallText(at: url) {
                for scheme in allRegexGroup1(#""scheme"\s*:\s*"([^"]+)""#, in: text) where isValidCustomScheme(scheme) {
                    deepLinkSchemes.insert(scheme.lowercased())
                }
            }

            // Web: vite.config.*, next.config.*, nuxt.config.*, svelte.config.*, astro.config.*, package.json
            if lowerName.hasPrefix("vite.config.")
                || lowerName.hasPrefix("next.config.")
                || lowerName.hasPrefix("nuxt.config.")
                || lowerName.hasPrefix("svelte.config.")
                || lowerName.hasPrefix("astro.config.")
            {
                platforms.insert(.web)
                addSourcePath(topDir, for: .web, into: &platformSourcePaths)
            } else if lowerName == "package.json" {
                if let pkg = parsePackageJSON(at: url) {
                    if rel == "package.json", rootPackageJSONName == nil {
                        rootPackageJSONName = pkg.name
                    }
                    if pkg.hasWebMarkers {
                        platforms.insert(.web)
                        addSourcePath(topDir, for: .web, into: &platformSourcePaths)
                    }
                }
            }

            // Linux: *.desktop, meson.build, Cargo.toml / CMakeLists.txt with desktop markers
            if ext == "desktop" || lowerName == "meson.build" {
                platforms.insert(.linux)
                addSourcePath(topDir, for: .linux, into: &platformSourcePaths)
            } else if name == "Cargo.toml" || name == "CMakeLists.txt" {
                if let text = readSmallText(at: url), hasLinuxDesktopMarkers(text) {
                    platforms.insert(.linux)
                    addSourcePath(topDir, for: .linux, into: &platformSourcePaths)
                }
            }

            // Design token CSS custom properties
            if ext == "css" || ext == "scss" || ext == "less" {
                if let text = readSmallText(at: url) {
                    let isTokenFile = isTokenPath(rel)
                    let matches = allRegexGroup1(#"--([a-z][a-z0-9]{1,24})-[a-z0-9-]+"#, in: text)
                    for rawPrefix in matches {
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
                    for sym in allRegexGroup1(#"\b(?:enum|struct|object|class)\s+(DS|[A-Z][A-Za-z0-9]*Tokens)\b"#, in: text) {
                        codeTokenNamespaces.insert("\(sym).")
                    }
                    for sym in allRegexGroup1(#"\bexport\s+(?:const|enum)\s+(DS|[A-Z][A-Za-z0-9]*Tokens)\b"#, in: text) {
                        codeTokenNamespaces.insert("\(sym).")
                    }
                }
            }
        }

        // Fallback if Apple project markers were found without explicit macOS/iOS distinction
        if !appleMarkerFiles.isEmpty && !appleExplicitPlatformFound {
            for (rel, _) in appleMarkerFiles {
                let lower = rel.lowercased()
                if lower.contains("ios") {
                    platforms.insert(.ios)
                    addSourcePath(topDirectory(of: rel), for: .ios, into: &platformSourcePaths)
                } else {
                    platforms.insert(.macos)
                    addSourcePath(topDirectory(of: rel), for: .macos, into: &platformSourcePaths)
                }
            }
        }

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
        let appName = resolveAppName(
            routesManifestAppName: routesManifestAppName,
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
            tokenPrefixes: tokenPrefixes,
            deepLinkSchemes: sortedSchemes,
            webBaseURL: routesManifestWebURL,
            macOSBundleID: routesManifestMacBundleID,
            targetApps: routesManifestTargets
        )

        // Guarantee generated YAML round-trips cleanly through FaberManifest
        _ = try FaberManifest.parse(yaml: generatedYaml)

        let faberYamlURL = repoURL.appendingPathComponent(FaberManifest.defaultRelativePath)
        var wroteFile = false
        if write {
            if fm.fileExists(atPath: faberYamlURL.path) && !force {
                throw CLIError.runtime(
                    "Refusing to overwrite existing '\(faberYamlURL.path)'. Pass --force to overwrite."
                )
            }
            try generatedYaml.write(to: faberYamlURL, atomically: true, encoding: .utf8)
            wroteFile = true
        }

        return RepoInitReport(
            repoPath: repoURL.path,
            appName: appName,
            detectedPlatforms: detectedPlatformNames,
            tokenPrefixes: tokenPrefixes,
            deepLinkSchemes: sortedSchemes,
            routesFile: routesFileCandidate?.relativePath,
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

    private static func collectFiles(under root: URL, maxDepth: Int) -> [WalkEntry] {
        let fm = FileManager.default
        var results: [WalkEntry] = []

        func walk(dir: URL, relPrefix: String, depth: Int) {
            guard depth <= maxDepth else { return }
            guard let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                return
            }

            let sortedItems = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for item in sortedItems {
                let name = item.lastPathComponent
                let rel = relPrefix.isEmpty ? name : "\(relPrefix)/\(name)"
                let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isSymbolicLink == true { continue }

                let isDir = values?.isDirectory == true
                if isDir {
                    if ignoredDirectories.contains(name) { continue }
                    if item.pathExtension.lowercased() == "xcodeproj" {
                        results.append(WalkEntry(relativePath: rel, url: item))
                        continue
                    }
                    walk(dir: item, relPrefix: rel, depth: depth + 1)
                } else {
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
        return String(components[0])
    }

    private static func addSourcePath(
        _ path: String?,
        for platform: FaberPlatform,
        into map: inout [FaberPlatform: [String]]
    ) {
        guard let path, !path.isEmpty else { return }
        var list = map[platform] ?? []
        if !list.contains(path) {
            list.append(path)
            map[platform] = list.sorted()
        }
    }

    private static func updateRouteCandidate(
        _ current: inout (priority: Int, relativePath: String)?,
        priority: Int,
        path: String
    ) {
        if let existing = current {
            if priority < existing.priority || (priority == existing.priority && path < existing.relativePath) {
                current = (priority, path)
            }
        } else {
            current = (priority, path)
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

    private struct RoutesJSONInfo {
        let app: String?
        let deepLinkScheme: String?
        let webBaseURL: String?
        let macOSBundleID: String?
        let targets: [String: String]
    }

    private static func parseRoutesJSON(at url: URL) -> RoutesJSONInfo? {
        guard let data = readSmallData(at: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        let app = (obj["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = (obj["deepLinkScheme"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let webBaseURL = (obj["webBaseURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let macOSBundleID = (obj["macOSBundleID"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets = obj["targets"] as? [String: String] ?? [:]
        return RoutesJSONInfo(
            app: app?.isEmpty == false ? app : nil,
            deepLinkScheme: scheme?.isEmpty == false ? scheme : nil,
            webBaseURL: webBaseURL?.isEmpty == false ? webBaseURL : nil,
            macOSBundleID: macOSBundleID?.isEmpty == false ? macOSBundleID : nil,
            targets: targets
        )
    }

    private struct PackageJSONInfo {
        let name: String?
        let hasWebMarkers: Bool
    }

    private static func parsePackageJSON(at url: URL) -> PackageJSONInfo? {
        guard let data = readSmallData(at: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        let name = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let scripts = (obj["scripts"] as? [String: String]) ?? [:]
        let deps = ((obj["dependencies"] as? [String: Any]) ?? [:])
            .merging((obj["devDependencies"] as? [String: Any]) ?? [:]) { a, _ in a }

        let webDeps: Set<String> = [
            "vite", "next", "nuxt", "svelte", "@sveltejs/kit", "astro",
            "react", "react-dom", "vue", "@angular/core", "solid-js", "preact",
            "webpack", "parcel",
        ]
        let webScriptTokens = ["vite", "next ", "nuxt", "svelte-kit", "astro", "react-scripts", "webpack", "ng serve"]

        let hasWebDep = deps.keys.contains { webDeps.contains($0) }
        let hasWebScript = scripts.values.contains { script in
            let lower = script.lowercased()
            return webScriptTokens.contains { lower.contains($0) }
        }
        return PackageJSONInfo(
            name: name?.isEmpty == false ? name : nil,
            hasWebMarkers: hasWebDep || hasWebScript
        )
    }

    private static func extractPlistURLSchemes(from text: String) -> [String] {
        guard let block = firstRegexGroup(
            #"<key>\s*CFBundleURLSchemes\s*</key>\s*<array>([\s\S]*?)</array>"#,
            in: text
        ) else {
            return []
        }
        return allRegexGroup1(#"<string>\s*([^<\s]+)\s*</string>"#, in: block)
    }

    private static func extractYAMLURLSchemes(from text: String) -> [String] {
        var schemes: [String] = []
        // Inline array: CFBundleURLSchemes: [foo, bar]
        if let inline = firstRegexGroup(#"CFBundleURLSchemes:\s*\[([^\]]+)\]"#, in: text) {
            for item in inline.split(separator: ",") {
                let cleaned = item.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
                if !cleaned.isEmpty { schemes.append(cleaned) }
            }
        }
        // Block array:
        // CFBundleURLSchemes:
        //   - foo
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
              lower.range(of: #"^[a-z][a-z0-9+.-]*$"#, options: .regularExpression) != nil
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
        if let name = routesManifestAppName, !name.isEmpty { return name }
        if let name = projectYmlName, !name.isEmpty { return name }
        if let name = slnOrXcodeprojName, !name.isEmpty { return name }
        if let rawPkg = rootPackageJSONName, !rawPkg.isEmpty {
            let cleaned = rawPkg.hasPrefix("@") ? String(rawPkg.split(separator: "/").last ?? Substring(rawPkg)) : rawPkg
            if !cleaned.isEmpty { return cleaned }
        }
        if let name = swiftPackageName, !name.isEmpty { return name }
        let folder = repoURL.lastPathComponent
        return folder.isEmpty ? "App" : folder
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

    // MARK: - YAML Generation

    private static func renderFaberYAML(
        projectId: String,
        appName: String,
        platforms: [FaberPlatform],
        sourcePaths: [FaberPlatform: [String]],
        tokenPrefixes: [String],
        deepLinkSchemes: [String],
        webBaseURL: String?,
        macOSBundleID: String?,
        targetApps: [String: String]
    ) -> String {
        var lines: [String] = []
        lines.append("version: 1")
        lines.append("project:")
        lines.append("  id: \(yamlQuoted(projectId))")
        lines.append("  name: \(yamlQuoted(appName))")

        if !tokenPrefixes.isEmpty {
            lines.append("token_prefixes:")
            for prefix in tokenPrefixes {
                lines.append("  - \(yamlQuoted(prefix))")
            }
        }

        let effectivePlatforms = platforms.isEmpty ? [.web] : platforms
        lines.append("targets:")
        for platform in effectivePlatforms {
            lines.append("  \(platform.rawValue):")
            lines.append("    platform: \(platform.rawValue)")

            if let app = resolvedTargetApp(
                platform: platform,
                webBaseURL: webBaseURL,
                macOSBundleID: macOSBundleID,
                targetApps: targetApps
            ) {
                lines.append("    app: \(yamlQuoted(app))")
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

        if let primaryScheme = deepLinkSchemes.first {
            lines.append("routes:")
            lines.append("  home:")
            lines.append("    title: \"Home\"")
            for platform in effectivePlatforms {
                let openURL = platform == .web ? "/" : "\(primaryScheme)://home"
                lines.append("    \(platform.rawValue):")
                lines.append("      open: \(yamlQuoted(openURL))")
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func resolvedTargetApp(
        platform: FaberPlatform,
        webBaseURL: String?,
        macOSBundleID: String?,
        targetApps: [String: String]
    ) -> String? {
        if let mapped = targetApps[platform.rawValue], !mapped.isEmpty {
            return mapped
        }
        switch platform {
        case .web:
            return webBaseURL
        case .macos:
            return macOSBundleID
        default:
            return nil
        }
    }

    private static func defaultPosture(for platform: FaberPlatform) -> FaberPosture {
        switch platform {
        case .macos, .windows, .linux, .web:
            return .desktop
        case .ios, .android, .harmony:
            return .phone
        }
    }

    private static func yamlQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: " ")
        return "\"\(escaped)\""
    }

    // MARK: - Small File & Regex Helpers

    private static func readSmallData(at url: URL) -> Data? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              size.intValue <= maxReadBytes
        else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    private static func readSmallText(at url: URL) -> String? {
        guard let data = readSmallData(at: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func firstRegexGroup(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let r = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[r])
    }

    private static func allRegexGroup1(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match -> String? in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[r])
        }
    }
}
