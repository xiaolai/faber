import Darwin
import FaberProtocol
import Foundation

public enum GoldenShellArchetype: String, Codable, CaseIterable, Sendable {
    case splitWorkspace = "split-workspace"
    case mediaPlayer = "media-player"
    case webApp = "web-app"

    public var defaultPlatforms: [FaberPlatform] {
        switch self {
        case .webApp:
            return [.web]
        case .splitWorkspace, .mediaPlayer:
            return [.macos]
        }
    }

    public var displayTitle: String {
        switch self {
        case .splitWorkspace: return "Split Workspace"
        case .mediaPlayer: return "Media Player"
        case .webApp: return "Web Application"
        }
    }
}

public struct GoldenShellFile: Equatable, Sendable {
    public let relativePath: String
    public let contents: String
    public let executable: Bool

    public init(relativePath: String, contents: String, executable: Bool = false) {
        self.relativePath = relativePath
        self.contents = contents
        self.executable = executable
    }
}

public struct GoldenShellPlan: Codable, Equatable, Sendable {
    public let repoPath: String
    public let appName: String
    public let moduleName: String
    public let bundleID: String
    public let archetype: String
    public let platforms: [String]
    public let files: [String]
    public let wroteFiles: Bool
    public let faberYamlPath: String

    public init(
        repoPath: String,
        appName: String,
        moduleName: String,
        bundleID: String,
        archetype: String,
        platforms: [String],
        files: [String],
        wroteFiles: Bool,
        faberYamlPath: String
    ) {
        self.repoPath = repoPath
        self.appName = appName
        self.moduleName = moduleName
        self.bundleID = bundleID
        self.archetype = archetype
        self.platforms = platforms
        self.files = files
        self.wroteFiles = wroteFiles
        self.faberYamlPath = faberYamlPath
    }
}

public enum GoldenShellScaffolder {
    public static let supportedPlatforms: Set<FaberPlatform> = [.macos, .web]
    public static let lockfileRelativePath = "faber.lock.json"

    private static func pathExistsOrIsSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    public static func resolvePlatforms(
        archetype: GoldenShellArchetype,
        requested: [FaberPlatform]
    ) throws -> [FaberPlatform] {
        let raw = requested.isEmpty ? archetype.defaultPlatforms : requested
        var result: [FaberPlatform] = []
        var seen = Set<FaberPlatform>()
        for platform in raw {
            guard supportedPlatforms.contains(platform) else {
                let valid = supportedPlatforms.map(\.rawValue).sorted().joined(separator: ", ")
                throw RepoInitError.runtime(
                    "Golden shell scaffolding does not support platform '\(platform.rawValue)' yet. Supported platforms: \(valid)."
                )
            }
            if seen.insert(platform).inserted {
                result.append(platform)
            }
        }
        return result
    }

    public static func resolveArchetype(
        explicit: GoldenShellArchetype?,
        platforms: [FaberPlatform]
    ) -> GoldenShellArchetype {
        if let explicit {
            return explicit
        }
        if !platforms.isEmpty && platforms.allSatisfy({ $0 == .web }) {
            return .webApp
        }
        return .splitWorkspace
    }

    public static func sanitizeModuleName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts: [String] = []
        var current = ""
        for scalar in trimmed.unicodeScalars {
            let isASCIIAlnum = (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x41 && scalar.value <= 0x5A)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            if isASCIIAlnum {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                parts.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }
        let joined = parts.map { part -> String in
            guard let first = part.first else { return "" }
            return first.uppercased() + part.dropFirst()
        }.joined()
        if joined.isEmpty {
            return "GoldenApp"
        }
        if let first = joined.unicodeScalars.first, first.value >= 0x30 && first.value <= 0x39 {
            return "App\(joined)"
        }
        return joined
    }

    public static func sanitizeProjectID(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var lastWasDash = false
        for scalar in lower.unicodeScalars {
            let isASCIIAlnum = (scalar.value >= 0x30 && scalar.value <= 0x39)
                || (scalar.value >= 0x61 && scalar.value <= 0x7A)
            if isASCIIAlnum {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !out.isEmpty && !lastWasDash {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") {
            out.removeLast()
        }
        return out.isEmpty ? "golden-app" : out
    }

    public static func scaffold(
        directory: String,
        archetype: GoldenShellArchetype?,
        platforms requestedPlatforms: [FaberPlatform],
        name: String?,
        appId: String?,
        write: Bool,
        force: Bool
    ) throws -> GoldenShellPlan {
        let fm = FileManager.default
        let expanded = FaberEnvironment.expandTilde(directory)
        let repoURL = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL

        var isDir: ObjCBool = false
        if fm.fileExists(atPath: repoURL.path, isDirectory: &isDir), !isDir.boolValue {
            throw RepoInitError.runtime("Target path exists and is not a directory: \(repoURL.path)")
        }

        let initialArchetype = resolveArchetype(explicit: archetype, platforms: requestedPlatforms)
        let platforms = try resolvePlatforms(archetype: initialArchetype, requested: requestedPlatforms)
        let resolvedArchetype = resolveArchetype(explicit: archetype, platforms: platforms)

        let providedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let folderName = repoURL.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = !providedName.isEmpty ? providedName : (!folderName.isEmpty && folderName != "/" ? folderName : "GoldenApp")
        let moduleName = sanitizeModuleName(appName)
        let projectID = sanitizeProjectID(appName)
        let bundleID: String
        if let appId = appId?.trimmingCharacters(in: .whitespacesAndNewlines), !appId.isEmpty {
            let validChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
            guard appId.unicodeScalars.allSatisfy({ validChars.contains($0) }),
                  !appId.hasPrefix("."), !appId.hasSuffix("."), !appId.contains("..") else {
                throw RepoInitError.runtime("Invalid --app-id '\(appId)'. Use reverse-DNS alphanumeric segments.")
            }
            bundleID = appId
        } else {
            bundleID = "org.local.\(projectID)"
        }

        let files = buildFiles(
            appName: appName,
            moduleName: moduleName,
            projectID: projectID,
            bundleID: bundleID,
            archetype: resolvedArchetype,
            platforms: platforms
        )

        guard let yamlFile = files.first(where: { $0.relativePath == FaberManifest.defaultRelativePath }) else {
            throw RepoInitError.runtime("Internal error: generated scaffold is missing faber.yaml.")
        }
        let parsedManifest = try FaberManifest.parse(yaml: yamlFile.contents)
        _ = try parsedManifest.requirePlatformEras()

        var sortedPaths = files.map(\.relativePath).sorted()
        if !sortedPaths.contains(lockfileRelativePath) {
            sortedPaths.append(lockfileRelativePath)
            sortedPaths.sort()
        }
        let faberYamlPath = repoURL.appendingPathComponent(FaberManifest.defaultRelativePath).path

        if write {
            if !fm.fileExists(atPath: repoURL.path) {
                try fm.createDirectory(at: repoURL, withIntermediateDirectories: true)
            }
            let resolvedRoot = repoURL.resolvingSymlinksInPath()
            if !force {
                let existing = sortedPaths.filter { rel in
                    pathExistsOrIsSymlink(resolvedRoot.appendingPathComponent(rel).path)
                }
                if !existing.isEmpty {
                    throw RepoInitError.runtime(
                        "Refusing to overwrite existing file(s): \(existing.joined(separator: ", ")). Pass --force to overwrite."
                    )
                }
            }
            for file in files {
                let writtenURL = try SafeFileIO.writeFile(
                    Data(file.contents.utf8),
                    relativePath: file.relativePath,
                    under: resolvedRoot,
                    overwrite: force
                )
                if file.executable {
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: writtenURL.path)
                }
            }
        }

        return GoldenShellPlan(
            repoPath: repoURL.path,
            appName: appName,
            moduleName: moduleName,
            bundleID: bundleID,
            archetype: resolvedArchetype.rawValue,
            platforms: platforms.map(\.rawValue),
            files: sortedPaths,
            wroteFiles: write,
            faberYamlPath: faberYamlPath
        )
    }

    public static func buildFiles(
        appName: String,
        moduleName: String,
        projectID: String,
        bundleID: String,
        archetype: GoldenShellArchetype,
        platforms: [FaberPlatform]
    ) -> [GoldenShellFile] {
        var files: [GoldenShellFile] = []
        let hasMacOS = platforms.contains(.macos)
        let hasWeb = platforms.contains(.web)

        if hasMacOS {
            files.append(contentsOf: macOSFiles(
                appName: appName,
                moduleName: moduleName,
                bundleID: bundleID,
                archetype: archetype
            ))
        }
        if hasWeb {
            files.append(contentsOf: webFiles(
                appName: appName,
                projectID: projectID,
                archetype: archetype
            ))
        }

        files.append(GoldenShellFile(
            relativePath: "DESIGN.md",
            contents: designMarkdown(
                appName: appName,
                archetype: archetype,
                platforms: platforms
            )
        ))
        files.append(GoldenShellFile(
            relativePath: FaberManifest.defaultRelativePath,
            contents: faberYAML(
                appName: appName,
                moduleName: moduleName,
                projectID: projectID,
                bundleID: bundleID,
                archetype: archetype,
                platforms: platforms
            )
        ))
        files.append(GoldenShellFile(
            relativePath: ".legion/verification.yaml",
            contents: legionVerificationYAML(projectID: projectID)
        ))
        return files
    }

    // MARK: - Cross-Cutting Templates

    private static func designMarkdown(
        appName: String,
        archetype: GoldenShellArchetype,
        platforms: [FaberPlatform]
    ) -> String {
        let tokenPrefixes = (platforms.contains(.macos) ? ["`DS.`"] : [])
            + (platforms.contains(.web) ? ["`--ds-`"] : [])
        let platformList = platforms.map(\.rawValue).joined(separator: ", ")
        let archetypeInvariant: String
        switch archetype {
        case .splitWorkspace:
            archetypeInvariant = """
            - Full-height `NavigationSplitView` sidebar with native `List(selection:)`.
            - Detail workspace with selectable items and optional `.inspector(isPresented:)` panel.
            - Toolbar actions support Icon Only, Icon and Text, Text Only, and Customize Toolbar natively.
            """
        case .mediaPlayer:
            archetypeInvariant = """
            - Full-height library sidebar with native `List(selection:)`.
            - Unobstructed media stage with zero overlapping transport or chrome controls.
            - Dedicated bottom playback control bar separated cleanly from the media stage, plus toggleable transcript/inspector drawer.
            """
        case .webApp:
            archetypeInvariant = """
            - Semantic landmarks (`<header>`, `<nav>`, `<main>`, `<aside>`, `<footer>`) with keyboard focus rings.
            - Every visual property reads from `var(--ds-*)` tokens with light/dark theme parity.
            - Responsive grid collapses cleanly without horizontal overflow.
            """
        }

        return """
        # \(appName) — Design Contract

        - **Archetype:** `\(archetype.rawValue)` (\(archetype.displayTitle))
        - **Platforms:** \(platformList)
        - **Token Prefixes:** \(tokenPrefixes.joined(separator: ", "))
        - **Suppression Budget:** `audit.max_suppressions: 5` (target: `0`)

        ## Archetype Interaction Invariants

        \(archetypeInvariant)

        ## Do-Not-Generate Denylist

        1. No custom traffic lights or `.windowStyle(.hiddenTitleBar)` / AppKit window chrome hacks.
        2. No `.buttonStyle(.plain)` + `.listRowBackground` fake sidebar selection (use native `List(selection:)`).
        3. No hardcoded `.labelStyle(.titleAndIcon)` inside `.toolbar` (preserve native macOS display modes).
        4. No raw `Color(hex:)`, `#RRGGBB`, or magic numeric layout literals outside token definition files (`DesignTokens.swift`, `web/tokens.css`).
        5. No overlapping media-stage controls; keep transport bars in a dedicated bottom dock outside the stage.
        6. No untranslated English keys in `zh-Hans` (`Localizable.xcstrings` and web locale tables must ship complete `en` + `zh-Hans` entries).
        7. Never omit macOS `minHeight`/`idealHeight` on `.sheet` views (including child `View` structs wrapping `ScrollView`).
        8. Never wrap `Form(.grouped)` in an outer `ScrollView` on macOS.
        9. Never render a conditional `< 2`-item `Picker(.segmented)`.
        10. Never leave macOS icon-only `Button` without `.help()` and `.accessibilityLabel()`.
        11. Never render vertically floating sidebars in empty split sheets, jumping `Done`/`Close` buttons, or duplicate side-by-side empty states.
        12. Every sheet/popover/workspace route must have both `empty` and `populated` fixtures in `faber.yaml`.

        ## Verification Contract

        - Run `faber check --native --json` on every UI change.
        - Capture light/dark/empty/populated states with `faber matrix --manifest faber.yaml --json` before sign-off.
        - Keep `faber-allow:` suppressions at zero whenever possible.
        """
    }

    private static func faberYAML(
        appName: String,
        moduleName: String,
        projectID: String,
        bundleID: String,
        archetype: GoldenShellArchetype,
        platforms: [FaberPlatform]
    ) -> String {
        let q = RepoInitAnalyzer.yamlQuoted
        let hasMacOS = platforms.contains(.macos)
        let hasWeb = platforms.contains(.web)

        var prefixes: [String] = []
        if hasMacOS { prefixes.append("DS.") }
        if hasWeb { prefixes.append("--ds-") }

        let primaryRoute = archetype == .mediaPlayer ? "player" : "home"
        let secondaryRoute = archetype == .mediaPlayer ? "library" : "settings"

        var lines: [String] = [
            "version: 1",
            "project:",
            "  id: \(q(projectID))",
            "  name: \(q(appName))",
            "platforms:",
        ]
        if hasMacOS {
            lines.append("  macos:")
            lines.append("    minOS: \"26.0\"")
            lines.append("    targetOS: \"26.0\"")
        }
        if hasWeb {
            lines.append("  web:")
            lines.append("    baseline: \"2026\"")
            lines.append("    wcag: \"2.2\"")
        }

        lines.append("token_prefixes: [\(prefixes.map(q).joined(separator: ", "))]")
        lines.append("audit:")
        lines.append("  max_suppressions: 5")

        lines.append("targets:")
        if hasMacOS {
            lines.append("  macos:")
            lines.append("    platform: macos")
            lines.append("    app: \(q(bundleID))")
            lines.append("    sourcePaths: [\(q("Sources/\(moduleName)"))]")
            lines.append("    build:")
            lines.append("      on: build")
            lines.append("      argv: [\"bash\", \"scripts/build-app.sh\"]")
            lines.append("      timeoutMs: 120000")
            lines.append("    launchArgs: [\"--faber-route\", \(q(primaryRoute))]")
        }
        if hasWeb {
            lines.append("  web:")
            lines.append("    platform: web")
            lines.append("    app: \"http://127.0.0.1:4173\"")
            lines.append("    sourcePaths: [\"web\"]")
            lines.append("    serve:")
            lines.append("      argv: [\"__faber_static__\", \"web\"]")
            lines.append("      readyUrl: \"http://127.0.0.1:4173/\"")
            lines.append("      startupTimeoutMs: 5000")
            lines.append("      stopOnClose: true")
        }

        lines.append("fixtures:")
        lines.append("  empty:")
        if hasMacOS {
            lines.append("    macos:")
            lines.append("      ready: \(q("faber.\(primaryRoute).empty"))")
        }
        if hasWeb {
            lines.append("    web:")
            lines.append("      ready: \"[data-testid=\\\"faber.\(primaryRoute).empty\\\"]\"")
        }
        lines.append("  populated:")
        if hasMacOS {
            lines.append("    macos:")
            lines.append("      ready: \(q("faber.\(primaryRoute).content"))")
        }
        if hasWeb {
            lines.append("    web:")
            lines.append("      ready: \"[data-testid=\\\"faber.\(primaryRoute).content\\\"]\"")
        }
        if hasMacOS {
            lines.append("  error:")
            lines.append("    macos:")
            lines.append("      ready: \(q("faber.\(primaryRoute).error"))")
        }

        lines.append("routes:")
        for (routeID, title) in [(primaryRoute, primaryRoute.capitalized), (secondaryRoute, secondaryRoute.capitalized)] {
            lines.append("  \(routeID):")
            lines.append("    title: \(q(title))")
            if hasMacOS {
                lines.append("    macos:")
                lines.append("      open: \(q("--faber-route \(routeID)"))")
                lines.append("      ready: \(q("faber.\(routeID).root"))")
                lines.append("      fixtures:")
                lines.append("        empty: { description: \"Empty state\" }")
                lines.append("        populated: { description: \"Populated state\" }")
                lines.append("        error: { description: \"Error state\" }")
            }
            if hasWeb {
                lines.append("    web:")
                lines.append("      open: \(q("/?faber_route=\(routeID)"))")
                lines.append("      ready: \"[data-testid=\\\"faber.\(routeID).root\\\"]\"")
                lines.append("      fixtures:")
                lines.append("        empty: { description: \"Empty state\", queryParams: { faber_fixture: \"empty\" } }")
                lines.append("        populated: { description: \"Populated state\", queryParams: { faber_fixture: \"populated\" } }")
            }
        }

        lines.append("matrix:")
        if hasMacOS {
            lines.append("  macos-\(primaryRoute)-light:")
            lines.append("    target: macos")
            lines.append("    route: \(primaryRoute)")
            lines.append("    fixture: populated")
            lines.append("    theme: light")
            lines.append("  macos-\(primaryRoute)-dark:")
            lines.append("    target: macos")
            lines.append("    route: \(primaryRoute)")
            lines.append("    fixture: populated")
            lines.append("    theme: dark")
            lines.append("  macos-\(primaryRoute)-empty:")
            lines.append("    target: macos")
            lines.append("    route: \(primaryRoute)")
            lines.append("    fixture: empty")
            lines.append("    theme: light")
        }
        if hasWeb {
            lines.append("  web-\(primaryRoute)-light:")
            lines.append("    target: web")
            lines.append("    route: \(primaryRoute)")
            lines.append("    fixture: populated")
            lines.append("    theme: light")
            lines.append("  web-\(primaryRoute)-dark:")
            lines.append("    target: web")
            lines.append("    route: \(primaryRoute)")
            lines.append("    fixture: populated")
            lines.append("    theme: dark")
            lines.append("  web-\(primaryRoute)-empty:")
            lines.append("    target: web")
            lines.append("    route: \(primaryRoute)")
            lines.append("    fixture: empty")
            lines.append("    theme: light")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func legionVerificationYAML(projectID: String) -> String {
        """
        version: 1
        project: \(RepoInitAnalyzer.yamlQuoted(projectID))
        always_required:
          - faber-check
        verifiers:
          faber-check:
            description: "Unified Faber static, asset, and native UI verification check"
            command: ["faber", "check", "--native", "--json"]
            runner: local
            timeout_sec: 120
        """
    }

    // MARK: - macOS 26/27 Liquid Glass SwiftPM Golden Shell

    private static func macOSFiles(
        appName: String,
        moduleName: String,
        bundleID: String,
        archetype: GoldenShellArchetype
    ) -> [GoldenShellFile] {
        let isMedia = archetype == .mediaPlayer
        return [
            GoldenShellFile(
                relativePath: "Package.swift",
                contents: macOSPackageSwift(moduleName: moduleName)
            ),
            GoldenShellFile(
                relativePath: "scripts/build-app.sh",
                contents: macOSBuildScript(appName: appName, moduleName: moduleName, bundleID: bundleID),
                executable: true
            ),
            GoldenShellFile(
                relativePath: "Sources/\(moduleName)/DesignTokens.swift",
                contents: macOSDesignTokensSwift()
            ),
            GoldenShellFile(
                relativePath: "Sources/\(moduleName)/Localizable.xcstrings",
                contents: macOSLocalizableCatalog(appName: appName, isMedia: isMedia)
            ),
            GoldenShellFile(
                relativePath: "Sources/\(moduleName)/FaberTestHarness.swift",
                contents: macOSFaberTestHarnessSwift(isMedia: isMedia)
            ),
            GoldenShellFile(
                relativePath: "Sources/\(moduleName)/\(moduleName)App.swift",
                contents: macOSAppSwift(moduleName: moduleName, appName: appName)
            ),
            GoldenShellFile(
                relativePath: "Sources/\(moduleName)/ContentView.swift",
                contents: isMedia
                    ? macOSMediaPlayerContentViewSwift(bundleID: bundleID)
                    : macOSSplitWorkspaceContentViewSwift(bundleID: bundleID)
            ),
            GoldenShellFile(
                relativePath: "Tests/\(moduleName)UITests/FaberAuditUITests.swift",
                contents: macOSAuditUITestsSwift(moduleName: moduleName)
            ),
        ]
    }

    private static func macOSPackageSwift(moduleName: String) -> String {
        """
        // swift-tools-version: 6.2
        import PackageDescription

        let package = Package(
            name: "\(moduleName)",
            defaultLocalization: "en",
            platforms: [
                .macOS(.v26),
            ],
            products: [
                .executable(name: "\(moduleName)", targets: ["\(moduleName)"]),
            ],
            targets: [
                .executableTarget(
                    name: "\(moduleName)",
                    path: "Sources/\(moduleName)",
                    resources: [
                        .process("Localizable.xcstrings"),
                    ]
                ),
            ]
        )
        """
    }

    private static func macOSBuildScript(appName: String, moduleName: String, bundleID: String) -> String {
        let escapedDisplayName = xmlEscaped(appName)
        let escapedBundleID = xmlEscaped(bundleID)
        return """
        #!/usr/bin/env bash
        set -euo pipefail

        CONFIG="${CONFIG:-debug}"
        SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
        REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
        APP_DIR="${REPO_ROOT}/.build/app/\(moduleName).app"
        CONTENTS_DIR="${APP_DIR}/Contents"
        MACOS_DIR="${CONTENTS_DIR}/MacOS"
        RESOURCES_DIR="${CONTENTS_DIR}/Resources"

        cd "${REPO_ROOT}"
        swift build -c "${CONFIG}"
        BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path)"

        rm -rf "${APP_DIR}"
        mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
        cp "${BIN_DIR}/\(moduleName)" "${MACOS_DIR}/\(moduleName)"
        chmod +x "${MACOS_DIR}/\(moduleName)"

        shopt -s nullglob
        for bundle in "${BIN_DIR}"/*.bundle; do
            if [ -d "${bundle}" ]; then
                cp -R "${bundle}" "${RESOURCES_DIR}/"
            fi
        done
        shopt -u nullglob

        cat > "${CONTENTS_DIR}/Info.plist" <<'EOF'
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleDevelopmentRegion</key>
            <string>en</string>
            <key>CFBundleExecutable</key>
            <string>\(moduleName)</string>
            <key>CFBundleIdentifier</key>
            <string>\(escapedBundleID)</string>
            <key>CFBundleName</key>
            <string>\(escapedDisplayName)</string>
            <key>CFBundlePackageType</key>
            <string>APPL</string>
            <key>CFBundleShortVersionString</key>
            <string>1.0.0</string>
            <key>CFBundleVersion</key>
            <string>1</string>
            <key>LSMinimumSystemVersion</key>
            <string>26.0</string>
        </dict>
        </plist>
        EOF

        echo "Built ${APP_DIR}"
        """
    }

    private static func macOSDesignTokensSwift() -> String {
        """
        import SwiftUI

        enum DS {
            static let spaceNone: CGFloat = 0
            static let spaceXS: CGFloat = 4
            static let spaceSM: CGFloat = 8
            static let spaceMD: CGFloat = 12
            static let spaceLG: CGFloat = 16
            static let spaceXL: CGFloat = 24

            static let radiusSM: CGFloat = 6
            static let radiusMD: CGFloat = 10
            static let radiusLG: CGFloat = 14

            static let windowWidth: CGFloat = 1080
            static let windowHeight: CGFloat = 700
            static let sidebarMin: CGFloat = 200
            static let sidebarIdeal: CGFloat = 240
            static let inspectorMin: CGFloat = 220
            static let inspectorIdeal: CGFloat = 260
            static let inspectorMax: CGFloat = 320
            static let settingsWidth: CGFloat = 460
            static let settingsHeight: CGFloat = 280
            static let stageMinHeight: CGFloat = 280
            static let artworkBox: CGFloat = 96

            static let surface = Color(nsColor: .windowBackgroundColor)
            static let elevated = Color(nsColor: .controlBackgroundColor)
            static let accent = Color.accentColor
            static let primaryText = Color.primary
            static let secondaryText = Color.secondary
            static let error = Color.red
        }
        """
    }

    private static func macOSLocalizableCatalog(appName: String, isMedia: Bool) -> String {
        var entries: [(String, String, String)] = [
            ("app.title", appName, appName),
            ("action.inspector", "Inspector", "检查器"),
            ("action.newItem", "New Item", "新建项目"),
            ("action.retry", "Retry", "重试"),
            ("action.search", "Search", "搜索"),
            ("empty.title", "No Items Yet", "暂无内容"),
            ("empty.description", "Create an item to populate this workspace.", "创建一个项目以填充当前工作区。"),
            ("error.title", "Unable to Load Items", "无法加载内容"),
            ("error.description", "Check your local data source and try again.", "请检查本地数据源后重试。"),
            ("inspector.summary", "Selection Details", "选中项详情"),
            ("inspector.empty", "Select an item to inspect its metadata.", "选择一个项目以查看详情。"),
            ("settings.title", "General", "通用"),
            ("settings.appearanceHint", "Appearance follows macOS system settings.", "外观跟随 macOS 系统设置。"),
        ]
        if isMedia {
            entries.append(contentsOf: [
                ("nav.player", "Now Playing", "正在播放"),
                ("nav.library", "Library", "资料库"),
                ("player.play", "Play", "播放"),
                ("player.pause", "Pause", "暂停"),
                ("player.previous", "Previous", "上一首"),
                ("player.next", "Next", "下一首"),
                ("player.transcript", "Transcript", "字幕文稿"),
                ("player.stageReady", "Clean Media Stage", "纯净播放舞台"),
                ("item.trackOne", "Morning Study", "晨间学习"),
                ("item.trackTwo", "Evening Sketches", "晚间速写"),
            ])
        } else {
            entries.append(contentsOf: [
                ("nav.home", "Workspace", "工作区"),
                ("nav.settings", "Preferences", "偏好设置"),
                ("item.docOne", "Architecture Brief", "架构简报"),
                ("item.docTwo", "Release Checklist", "发布清单"),
                ("item.newEntry", "New Entry", "新条目"),
                ("item.summaryOne", "Primary module layout and token definitions.", "核心模块结构与设计令牌定义。"),
                ("item.summaryTwo", "Pre-flight verification notes and gate checks.", "发布前验证记录与门禁检查。"),
                ("item.summaryNew", "User-created workspace entry.", "用户创建的工作区条目。"),
            ])
        }

        let sorted = entries.sorted { $0.0 < $1.0 }
        let jsonRows = sorted.map { key, en, zh in
            let escKey = jsonString(key)
            let escEn = jsonString(en)
            let escZh = jsonString(zh)
            return """
                \(escKey) : {
                  "localizations" : {
                    "en" : {
                      "stringUnit" : {
                        "state" : "translated",
                        "value" : \(escEn)
                      }
                    },
                    "zh-Hans" : {
                      "stringUnit" : {
                        "state" : "translated",
                        "value" : \(escZh)
                      }
                    }
                  }
                }
            """
        }.joined(separator: ",\n")

        return """
        {
          "sourceLanguage" : "en",
          "strings" : {
        \(jsonRows)
          },
          "version" : "1.0"
        }
        """
    }

    private static func macOSFaberTestHarnessSwift(isMedia: Bool) -> String {
        let primaryRoute = isMedia ? "player" : "home"
        let secondaryRoute = isMedia ? "library" : "settings"
        return """
        #if DEBUG
        import SwiftUI

        enum FaberFixtureMode: String, Sendable {
            case empty
            case populated
            case error
        }

        enum FaberToolbarMode: String, Sendable {
            case iconOnly = "icon-only"
            case iconAndText = "icon-and-text"
        }

        struct FaberHarnessConfig: Sendable {
            var route: String = "\(primaryRoute)"
            var fixture: FaberFixtureMode = .populated
            var colorScheme: ColorScheme?
            var locale: Locale?
            var toolbarMode: FaberToolbarMode?

            static func fromArguments(_ args: [String] = CommandLine.arguments) -> FaberHarnessConfig {
                var config = FaberHarnessConfig()
                var index = 1
                while index < args.count {
                    let arg = args[index]
                    let next = index + 1 < args.count ? args[index + 1] : nil
                    switch arg {
                    case "--faber-route":
                        if let next, [\"\(primaryRoute)\", \"\(secondaryRoute)\"].contains(next) {
                            config.route = next
                            index += 1
                        }
                    case "--faber-fixture":
                        if let next, let parsed = FaberFixtureMode(rawValue: next) {
                            config.fixture = parsed
                            index += 1
                        }
                    case "--faber-appearance":
                        if let next {
                            switch next {
                            case "light": config.colorScheme = .light
                            case "dark": config.colorScheme = .dark
                            default: break
                            }
                            index += 1
                        }
                    case "--faber-locale":
                        if let next {
                            config.locale = Locale(identifier: next)
                            index += 1
                        }
                    case "--faber-toolbar":
                        if let next, let parsed = FaberToolbarMode(rawValue: next) {
                            config.toolbarMode = parsed
                            index += 1
                        }
                    default:
                        break
                    }
                    index += 1
                }
                return config
            }
        }
        #endif
        """
    }

    private static func macOSAppSwift(moduleName: String, appName: String) -> String {
        let escapedTitle = swiftStringLiteral(appName)
        return """
        import SwiftUI

        @main
        struct \(moduleName)App: App {
            #if DEBUG
            private let harness = FaberHarnessConfig.fromArguments()
            #endif

            var body: some Scene {
                WindowGroup("\(escapedTitle)") {
                    #if DEBUG
                    ContentView(
                        initialRoute: harness.route,
                        fixture: harness.fixture,
                        toolbarMode: harness.toolbarMode
                    )
                    .preferredColorScheme(harness.colorScheme)
                    .environment(\\.locale, harness.locale ?? .current)
                    .frame(minWidth: DS.windowWidth, minHeight: DS.windowHeight)
                    #else
                    ContentView()
                        .frame(minWidth: DS.windowWidth, minHeight: DS.windowHeight)
                    #endif
                }
                .defaultSize(width: DS.windowWidth, height: DS.windowHeight)

                Settings {
                    SettingsView()
                }
            }
        }

        private struct SettingsView: View {
            var body: some View {
                Form {
                    LabeledContent {
                        Text("settings.appearanceHint", bundle: .module)
                            .foregroundStyle(DS.secondaryText)
                    } label: {
                        Text("settings.title", bundle: .module)
                    }
                }
                .formStyle(.grouped)
                .padding(DS.spaceLG)
                .frame(width: DS.settingsWidth, height: DS.settingsHeight)
                .accessibilityIdentifier("faber.settings.root")
            }
        }
        """
    }

    private static func macOSSplitWorkspaceContentViewSwift(bundleID: String) -> String {
        """
        import SwiftUI

        enum WorkspaceRoute: String, CaseIterable, Identifiable {
            case home
            case settings

            var id: String { rawValue }
            var titleKey: String {
                switch self {
                case .home: "nav.home"
                case .settings: "nav.settings"
                }
            }
            var symbolName: String {
                switch self {
                case .home: "square.grid.2x2"
                case .settings: "gearshape"
                }
            }
        }

        struct WorkspaceItem: Identifiable {
            let id: String
            let titleKey: String
            let summaryKey: String
            var ordinal: Int? = nil
        }

        private func locText(_ key: String) -> Text {
            Text(LocalizedStringKey(key), bundle: .module)
        }

        private func locString(_ key: String) -> String {
            String(localized: String.LocalizationValue(key), bundle: .module)
        }

        struct ContentView: View {
            @State private var selectedRoute: WorkspaceRoute
            @State private var selectedItemID: String?
            @State private var showInspector = true
            @State private var searchText = ""
            @State private var extraItems: [WorkspaceItem] = []

            #if DEBUG
            @State private var activeFixture: FaberFixtureMode
            private let toolbarMode: FaberToolbarMode?

            init(
                initialRoute: String = "home",
                fixture: FaberFixtureMode = .populated,
                toolbarMode: FaberToolbarMode? = nil
            ) {
                let route = WorkspaceRoute(rawValue: initialRoute) ?? .home
                _selectedRoute = State(initialValue: route)
                _selectedItemID = State(initialValue: fixture == .populated ? "doc-one" : nil)
                _activeFixture = State(initialValue: fixture)
                self.toolbarMode = toolbarMode
            }
            #else
            init() {
                _selectedRoute = State(initialValue: .home)
                _selectedItemID = State(initialValue: "doc-one")
            }
            #endif

            private var allItems: [WorkspaceItem] {
                #if DEBUG
                if activeFixture != .populated {
                    return extraItems
                }
                #endif
                let base: [WorkspaceItem] = [
                    WorkspaceItem(id: "doc-one", titleKey: "item.docOne", summaryKey: "item.summaryOne"),
                    WorkspaceItem(id: "doc-two", titleKey: "item.docTwo", summaryKey: "item.summaryTwo"),
                ]
                return base + extraItems
            }

            private var filteredItems: [WorkspaceItem] {
                let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !query.isEmpty else { return allItems }
                return allItems.filter { item in
                    locString(item.titleKey).localizedCaseInsensitiveContains(query)
                        || locString(item.summaryKey).localizedCaseInsensitiveContains(query)
                }
            }

            private var selectedItem: WorkspaceItem? {
                allItems.first { $0.id == selectedItemID }
            }

            @ViewBuilder
            private func toolbarLabel(_ key: String, systemImage: String) -> some View {
                let label = Label {
                    locText(key)
                } icon: {
                    Image(systemName: systemImage)
                }
                #if DEBUG
                if toolbarMode == .iconOnly {
                    label.labelStyle(.iconOnly)
                } else {
                    label
                }
                #else
                label
                #endif
            }

            var body: some View {
                NavigationSplitView {
                    List(WorkspaceRoute.allCases, selection: $selectedRoute) { route in
                        Label {
                            locText(route.titleKey)
                        } icon: {
                            Image(systemName: route.symbolName)
                        }
                        .tag(route)
                        .accessibilityIdentifier("faber.nav.\\(route.rawValue)")
                    }
                    .listStyle(.sidebar)
                    .navigationSplitViewColumnWidth(min: DS.sidebarMin, ideal: DS.sidebarIdeal)
                } detail: {
                    detailContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(DS.surface)
                        .accessibilityIdentifier("faber.\\(selectedRoute.rawValue).root")
                }
                .searchable(text: $searchText, prompt: locText("action.search"))
                .inspector(isPresented: $showInspector) {
                    inspectorContent
                        .inspectorColumnWidth(
                            min: DS.inspectorMin,
                            ideal: DS.inspectorIdeal,
                            max: DS.inspectorMax
                        )
                }
                .toolbar(id: "\(bundleID).main.toolbar") {
                    ToolbarItem(id: "new-item", placement: .primaryAction) {
                        Button {
                            let nextIndex = extraItems.count + 1
                            let entry = WorkspaceItem(
                                id: "entry-\\(nextIndex)",
                                titleKey: "item.newEntry",
                                summaryKey: "item.summaryNew",
                                ordinal: nextIndex
                            )
                            extraItems.append(entry)
                            #if DEBUG
                            if activeFixture != .populated {
                                activeFixture = .populated
                            }
                            #endif
                            selectedRoute = .home
                            selectedItemID = entry.id
                        } label: {
                            toolbarLabel("action.newItem", systemImage: "plus")
                        }
                        .accessibilityIdentifier("faber.home.new-item")
                    }
                    ToolbarSpacer(.fixed)
                    ToolbarItem(id: "toggle-inspector", placement: .primaryAction) {
                        Button {
                            showInspector.toggle()
                        } label: {
                            toolbarLabel("action.inspector", systemImage: "sidebar.right")
                        }
                        .accessibilityIdentifier("faber.home.toggle-inspector")
                    }
                }
            }

            @ViewBuilder
            private var detailContent: some View {
                switch selectedRoute {
                case .home:
                    homeDetailContent
                case .settings:
                    Form {
                        LabeledContent {
                            locText("settings.appearanceHint")
                                .foregroundStyle(DS.secondaryText)
                        } label: {
                            locText("settings.title")
                        }
                    }
                    .formStyle(.grouped)
                    .padding(DS.spaceLG)
                    .accessibilityIdentifier("faber.settings.content")
                }
            }

            @ViewBuilder
            private var homeDetailContent: some View {
                #if DEBUG
                if activeFixture == .error {
                    ContentUnavailableView {
                        Label {
                            locText("error.title")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                    } description: {
                        locText("error.description")
                    } actions: {
                        Button {
                            activeFixture = .populated
                            selectedItemID = allItems.first?.id
                        } label: {
                            locText("action.retry")
                        }
                        .accessibilityIdentifier("faber.home.retry")
                    }
                    .accessibilityIdentifier("faber.home.error")
                } else if filteredItems.isEmpty {
                    emptyState
                } else {
                    populatedList
                }
                #else
                if filteredItems.isEmpty {
                    emptyState
                } else {
                    populatedList
                }
                #endif
            }

            private var emptyState: some View {
                ContentUnavailableView {
                    Label {
                        locText("empty.title")
                    } icon: {
                        Image(systemName: "tray")
                    }
                } description: {
                    locText("empty.description")
                }
                .accessibilityIdentifier("faber.home.empty")
            }

            private func itemTitle(_ item: WorkspaceItem) -> Text {
                if let ordinal = item.ordinal {
                    return Text("\\(locString(item.titleKey)) #\\(ordinal)")
                }
                return locText(item.titleKey)
            }

            private var populatedList: some View {
                List(filteredItems, selection: $selectedItemID) { item in
                    VStack(alignment: .leading, spacing: DS.spaceXS) {
                        itemTitle(item)
                            .font(.headline)
                            .foregroundStyle(DS.primaryText)
                        locText(item.summaryKey)
                            .font(.subheadline)
                            .foregroundStyle(DS.secondaryText)
                    }
                    .padding(.vertical, DS.spaceXS)
                    .tag(item.id)
                    .accessibilityIdentifier("faber.home.item.\\(item.id)")
                }
                .accessibilityIdentifier("faber.home.content")
            }

            private var inspectorContent: some View {
                VStack(alignment: .leading, spacing: DS.spaceMD) {
                    locText("inspector.summary")
                        .font(.headline)
                    if let selectedItem {
                        itemTitle(selectedItem)
                            .font(.title3)
                        locText(selectedItem.summaryKey)
                            .foregroundStyle(DS.secondaryText)
                    } else {
                        locText("inspector.empty")
                            .foregroundStyle(DS.secondaryText)
                    }
                    Spacer()
                }
                .padding(DS.spaceLG)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("faber.home.inspector")
            }
        }
        """
    }

    private static func macOSMediaPlayerContentViewSwift(bundleID: String) -> String {
        """
        import SwiftUI

        enum MediaRoute: String, CaseIterable, Identifiable {
            case player
            case library

            var id: String { rawValue }
            var titleKey: String {
                switch self {
                case .player: "nav.player"
                case .library: "nav.library"
                }
            }
            var symbolName: String {
                switch self {
                case .player: "play.circle"
                case .library: "music.note.list"
                }
            }
        }

        struct MediaTrack: Identifiable {
            let id: String
            let titleKey: String
        }

        private func locText(_ key: String) -> Text {
            Text(LocalizedStringKey(key), bundle: .module)
        }

        struct ContentView: View {
            @State private var selectedRoute: MediaRoute
            @State private var selectedTrackID: String?
            @State private var isPlaying = false
            @State private var showTranscript = true

            #if DEBUG
            @State private var activeFixture: FaberFixtureMode
            private let toolbarMode: FaberToolbarMode?

            init(
                initialRoute: String = "player",
                fixture: FaberFixtureMode = .populated,
                toolbarMode: FaberToolbarMode? = nil
            ) {
                let route = MediaRoute(rawValue: initialRoute) ?? .player
                _selectedRoute = State(initialValue: route)
                _selectedTrackID = State(initialValue: fixture == .populated ? "track-one" : nil)
                _activeFixture = State(initialValue: fixture)
                self.toolbarMode = toolbarMode
            }
            #else
            init() {
                _selectedRoute = State(initialValue: .player)
                _selectedTrackID = State(initialValue: "track-one")
            }
            #endif

            private var tracks: [MediaTrack] {
                #if DEBUG
                if activeFixture != .populated {
                    return []
                }
                #endif
                return [
                    MediaTrack(id: "track-one", titleKey: "item.trackOne"),
                    MediaTrack(id: "track-two", titleKey: "item.trackTwo"),
                ]
            }

            private var activeTrack: MediaTrack? {
                tracks.first { $0.id == selectedTrackID }
            }

            private func stepTrack(by delta: Int) {
                guard !tracks.isEmpty else { return }
                let currentIndex = tracks.firstIndex { $0.id == selectedTrackID } ?? 0
                let nextIndex = (currentIndex + delta + tracks.count) % tracks.count
                selectedTrackID = tracks[nextIndex].id
            }

            @ViewBuilder
            private func toolbarLabel(_ key: String, systemImage: String) -> some View {
                let label = Label {
                    locText(key)
                } icon: {
                    Image(systemName: systemImage)
                }
                #if DEBUG
                if toolbarMode == .iconOnly {
                    label.labelStyle(.iconOnly)
                } else {
                    label
                }
                #else
                label
                #endif
            }

            var body: some View {
                NavigationSplitView {
                    List(MediaRoute.allCases, selection: $selectedRoute) { route in
                        Label {
                            locText(route.titleKey)
                        } icon: {
                            Image(systemName: route.symbolName)
                        }
                        .tag(route)
                        .accessibilityIdentifier("faber.nav.\\(route.rawValue)")
                    }
                    .listStyle(.sidebar)
                    .navigationSplitViewColumnWidth(min: DS.sidebarMin, ideal: DS.sidebarIdeal)
                } detail: {
                    VStack(spacing: DS.spaceNone) {
                        detailRouteContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        playbackBar
                    }
                    .background(DS.surface)
                    .accessibilityIdentifier("faber.\\(selectedRoute.rawValue).root")
                }
                .inspector(isPresented: $showTranscript) {
                    transcriptInspector
                        .inspectorColumnWidth(
                            min: DS.inspectorMin,
                            ideal: DS.inspectorIdeal,
                            max: DS.inspectorMax
                        )
                }
                .toolbar(id: "\(bundleID).main.toolbar") {
                    ToolbarItem(id: "toggle-transcript", placement: .primaryAction) {
                        Button {
                            showTranscript.toggle()
                        } label: {
                            toolbarLabel("player.transcript", systemImage: "text.bubble")
                        }
                        .accessibilityIdentifier("faber.player.toggle-transcript")
                    }
                }
            }

            @ViewBuilder
            private var detailRouteContent: some View {
                switch selectedRoute {
                case .player:
                    mediaStage
                case .library:
                    libraryList
                }
            }

            @ViewBuilder
            private var libraryList: some View {
                if tracks.isEmpty {
                    emptyStage
                } else {
                    List(tracks, selection: $selectedTrackID) { track in
                        Label {
                            locText(track.titleKey)
                        } icon: {
                            Image(systemName: "waveform")
                        }
                        .tag(track.id)
                        .accessibilityIdentifier("faber.library.item.\\(track.id)")
                    }
                    .accessibilityIdentifier("faber.library.content")
                }
            }

            @ViewBuilder
            private var mediaStage: some View {
                #if DEBUG
                if activeFixture == .error {
                    ContentUnavailableView {
                        Label {
                            locText("error.title")
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                    } description: {
                        locText("error.description")
                    } actions: {
                        Button {
                            activeFixture = .populated
                            selectedTrackID = tracks.first?.id
                        } label: {
                            locText("action.retry")
                        }
                        .accessibilityIdentifier("faber.player.retry")
                    }
                    .accessibilityIdentifier("faber.player.error")
                } else if tracks.isEmpty {
                    emptyStage
                } else {
                    cleanStage
                }
                #else
                if tracks.isEmpty {
                    emptyStage
                } else {
                    cleanStage
                }
                #endif
            }

            private var emptyStage: some View {
                ContentUnavailableView {
                    Label {
                        locText("empty.title")
                    } icon: {
                        Image(systemName: "waveform")
                    }
                } description: {
                    locText("empty.description")
                }
                .accessibilityIdentifier("faber.player.empty")
            }

            private var cleanStage: some View {
                VStack(spacing: DS.spaceLG) {
                    RoundedRectangle(cornerRadius: DS.radiusLG)
                        .fill(DS.elevated)
                        .frame(width: DS.artworkBox, height: DS.artworkBox)
                        .overlay {
                            Image(systemName: "waveform")
                                .font(.largeTitle)
                                .foregroundStyle(DS.accent)
                        }
                    locText(activeTrack?.titleKey ?? "player.stageReady")
                        .font(.title2)
                        .foregroundStyle(DS.primaryText)
                }
                .padding(DS.spaceXL)
                .frame(maxWidth: .infinity, minHeight: DS.stageMinHeight)
                .accessibilityIdentifier("faber.player.content")
            }

            private var playbackBar: some View {
                HStack(spacing: DS.spaceLG) {
                    Button {
                        stepTrack(by: -1)
                    } label: {
                        Label {
                            locText("player.previous")
                        } icon: {
                            Image(systemName: "backward.fill")
                        }
                    }
                    .disabled(tracks.isEmpty)
                    .accessibilityIdentifier("faber.player.previous")

                    Button {
                        isPlaying.toggle()
                    } label: {
                        Label {
                            locText(isPlaying ? "player.pause" : "player.play")
                        } icon: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        }
                    }
                    .disabled(tracks.isEmpty)
                    .accessibilityIdentifier("faber.player.play-toggle")

                    Button {
                        stepTrack(by: 1)
                    } label: {
                        Label {
                            locText("player.next")
                        } icon: {
                            Image(systemName: "forward.fill")
                        }
                    }
                    .disabled(tracks.isEmpty)
                    .accessibilityIdentifier("faber.player.next")
                }
                .padding(DS.spaceMD)
                .frame(maxWidth: .infinity)
                .background(DS.elevated)
                .accessibilityIdentifier("faber.player.controls")
            }

            private var transcriptInspector: some View {
                VStack(alignment: .leading, spacing: DS.spaceMD) {
                    locText("player.transcript")
                        .font(.headline)
                    locText(activeTrack?.titleKey ?? "inspector.empty")
                        .foregroundStyle(DS.secondaryText)
                    Spacer()
                }
                .padding(DS.spaceLG)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("faber.player.transcript")
            }
        }
        """
    }

    private static func macOSAuditUITestsSwift(moduleName: String) -> String {
        """
        // Xcode UI-test bundle template (requires an Xcode UI Testing target with XCUIApplication).
        // Not executed by pure SwiftPM `swift test` alone.
        #if canImport(XCTest)
        import XCTest

        final class FaberAuditUITests: XCTestCase {
            @MainActor
            func testAccessibilityAudit() throws {
                #if os(macOS)
                let app = XCUIApplication()
                app.launchArguments = ["--faber-fixture", "populated"]
                app.launch()
                try app.performAccessibilityAudit(for: .all)
                #endif
            }
        }
        #endif
        """
    }

    // MARK: - Web Golden Shell

    private static func webFiles(
        appName: String,
        projectID: String,
        archetype: GoldenShellArchetype
    ) -> [GoldenShellFile] {
        let primaryRoute = archetype == .mediaPlayer ? "player" : "home"
        let secondaryRoute = archetype == .mediaPlayer ? "library" : "settings"
        return [
            GoldenShellFile(relativePath: "web/tokens.css", contents: webTokensCSS()),
            GoldenShellFile(relativePath: "web/styles.css", contents: webStylesCSS()),
            GoldenShellFile(relativePath: "web/index.html", contents: webIndexHTML(appName: appName, primaryRoute: primaryRoute, secondaryRoute: secondaryRoute)),
            GoldenShellFile(relativePath: "web/faber-harness.js", contents: webHarnessJS(primaryRoute: primaryRoute, secondaryRoute: secondaryRoute)),
            GoldenShellFile(relativePath: "web/app.js", contents: webAppJS(appName: appName, primaryRoute: primaryRoute, secondaryRoute: secondaryRoute)),
            GoldenShellFile(relativePath: "web/playwright.config.ts", contents: webPlaywrightConfigTS()),
            GoldenShellFile(relativePath: "web/tests/faber-audit.spec.ts", contents: webAuditSpecTS(primaryRoute: primaryRoute)),
            GoldenShellFile(relativePath: "web/package.json", contents: webPackageJSON(projectID: projectID)),
        ]
    }

    private static func webTokensCSS() -> String {
        """
        :root {
          color-scheme: light dark;
          --ds-bg: #f7f7f8;
          --ds-surface: #ffffff;
          --ds-text: #18181b;
          --ds-muted: #52525b;
          --ds-accent: #0f766e;
          --ds-border: #d4d4d8;
          --ds-space-xs: 0.25rem;
          --ds-space-sm: 0.5rem;
          --ds-space-md: 1rem;
          --ds-space-lg: 1.5rem;
          --ds-radius-sm: 0.375rem;
          --ds-radius-md: 0.625rem;
          --ds-sidebar-width: 15rem;
          --ds-aside-width: 18rem;
          --ds-focus-width: 0.125rem;
          --ds-focus-offset: 0.125rem;
          --ds-border-width: 1px;
          --ds-font-body: system-ui, -apple-system, sans-serif;
          --ds-text-sm: 0.875rem;
          --ds-text-base: 1rem;
          --ds-text-lg: 1.25rem;
          --ds-motion-fast: 150ms;
          --ds-viewport-min: 100dvh;
        }

        :root[data-theme="light"] {
          color-scheme: light;
        }

        @media (prefers-color-scheme: dark) {
          :root:not([data-theme="light"]) {
            --ds-bg: #111113;
            --ds-surface: #1b1b1f;
            --ds-text: #f4f4f5;
            --ds-muted: #a1a1aa;
            --ds-accent: #2dd4bf;
            --ds-border: #3f3f46;
          }
        }

        :root[data-theme="dark"] {
          color-scheme: dark;
          --ds-bg: #111113;
          --ds-surface: #1b1b1f;
          --ds-text: #f4f4f5;
          --ds-muted: #a1a1aa;
          --ds-accent: #2dd4bf;
          --ds-border: #3f3f46;
        }
        """
    }

    private static func webStylesCSS() -> String {
        """
        *, *::before, *::after {
          box-sizing: border-box;
        }

        body {
          margin: 0;
          font-family: var(--ds-font-body);
          font-size: var(--ds-text-base);
          color: var(--ds-text);
          background-color: var(--ds-bg);
          min-height: var(--ds-viewport-min);
        }

        .ds-shell {
          display: grid;
          grid-template-columns: var(--ds-sidebar-width) 1fr var(--ds-aside-width);
          gap: var(--ds-space-md);
          min-height: var(--ds-viewport-min);
          padding: var(--ds-space-md);
        }

        .ds-shell > * {
          min-width: 0;
        }

        .ds-header {
          grid-column: 1 / -1;
          display: flex;
          align-items: center;
          justify-content: space-between;
          padding: var(--ds-space-md);
          background-color: var(--ds-surface);
          border: var(--ds-border-width) solid var(--ds-border);
          border-radius: var(--ds-radius-md);
        }

        .ds-nav,
        .ds-main,
        .ds-aside {
          padding: var(--ds-space-md);
          background-color: var(--ds-surface);
          border: var(--ds-border-width) solid var(--ds-border);
          border-radius: var(--ds-radius-md);
        }

        .ds-nav-list {
          list-style: none;
          margin: 0;
          padding: 0;
          display: grid;
          gap: var(--ds-space-xs);
        }

        .ds-nav-link {
          display: block;
          padding: var(--ds-space-sm) var(--ds-space-md);
          border-radius: var(--ds-radius-sm);
          color: var(--ds-text);
          text-decoration: none;
          transition: background-color var(--ds-motion-fast) ease;
        }

        .ds-nav-link[aria-current="page"] {
          background-color: var(--ds-accent);
          color: var(--ds-surface);
        }

        .ds-card {
          padding: var(--ds-space-md);
          border: var(--ds-border-width) solid var(--ds-border);
          border-radius: var(--ds-radius-sm);
          margin-bottom: var(--ds-space-sm);
        }

        .ds-muted {
          color: var(--ds-muted);
          font-size: var(--ds-text-sm);
        }

        .ds-footer {
          grid-column: 1 / -1;
          padding: var(--ds-space-sm) var(--ds-space-md);
          color: var(--ds-muted);
          font-size: var(--ds-text-sm);
        }

        :focus-visible {
          outline: var(--ds-focus-width) solid var(--ds-accent);
          outline-offset: var(--ds-focus-offset);
        }

        @media (max-width: 768px) {
          .ds-shell {
            grid-template-columns: 1fr;
          }
        }

        @media (prefers-reduced-motion: reduce) {
          .ds-nav-link {
            transition: none;
          }
        }
        """
    }

    private static func webIndexHTML(appName: String, primaryRoute: String, secondaryRoute: String) -> String {
        let escapedName = htmlEscaped(appName)
        return """
        <!doctype html>
        <html lang="en">
          <head>
            <meta charset="utf-8" />
            <meta name="viewport" content="width=device-width, initial-scale=1" />
            <title>\(escapedName)</title>
            <link rel="stylesheet" href="tokens.css" />
            <link rel="stylesheet" href="styles.css" />
          </head>
          <body>
            <div id="app-shell" class="ds-shell" data-testid="faber.\(primaryRoute).root">
              <header class="ds-header">
                <h1 id="app-title" data-testid="faber.\(primaryRoute).title">\(escapedName)</h1>
                <button id="theme-toggle" type="button" data-testid="faber.\(primaryRoute).theme-toggle">Toggle theme</button>
              </header>
              <nav id="primary-nav" class="ds-nav" aria-label="Primary navigation">
                <ul class="ds-nav-list">
                  <li><a id="nav-primary" class="ds-nav-link" href="#\(primaryRoute)" aria-current="page" data-testid="faber.nav.\(primaryRoute)">Workspace</a></li>
                  <li><a id="nav-secondary" class="ds-nav-link" href="#\(secondaryRoute)" data-testid="faber.nav.\(secondaryRoute)">Preferences</a></li>
                </ul>
              </nav>
              <main id="main-content" class="ds-main" data-testid="faber.\(primaryRoute).content"></main>
              <aside id="inspector-panel" class="ds-aside" aria-label="Selection inspector" data-testid="faber.\(primaryRoute).inspector"></aside>
              <footer class="ds-footer">
                <span id="status-line" class="ds-muted">Ready</span>
              </footer>
            </div>
            <script type="module" src="app.js"></script>
          </body>
        </html>
        """
    }

    private static func webHarnessJS(primaryRoute: String, secondaryRoute: String) -> String {
        """
        export function parseFaberHarness(search = window.location.search, hash = window.location.hash) {
          const params = new URLSearchParams(search);
          const rawFixture = params.get("faber_fixture");
          const fixture = rawFixture === "empty" ? "empty" : "populated";
          const rawTheme = params.get("faber_theme");
          const theme = rawTheme === "light" || rawTheme === "dark" ? rawTheme : null;
          const rawLang = params.get("faber_lang");
          const lang = rawLang === "zh-Hans" ? "zh-Hans" : "en";
          const hashRoute = hash.replace(/^#/, "");
          const requestedRoute = params.get("faber_route") || hashRoute || "\(primaryRoute)";
          const route = requestedRoute === "\(secondaryRoute)" ? "\(secondaryRoute)" : "\(primaryRoute)";
          return { route, fixture, theme, lang };
        }
        """
    }

    private static func webAppJS(appName: String, primaryRoute: String, secondaryRoute: String) -> String {
        let escaped = jsonString(appName)
        return """
        import { parseFaberHarness } from "./faber-harness.js";

        const PRIMARY_ROUTE = "\(primaryRoute)";
        const SECONDARY_ROUTE = "\(secondaryRoute)";

        const COPY = {
          en: {
            navLabel: "Primary navigation",
            inspectorLabel: "Selection inspector",
            navPrimary: PRIMARY_ROUTE === "player" ? "Now Playing" : "Workspace",
            navSecondary: SECONDARY_ROUTE === "library" ? "Library" : "Preferences",
            themeToggle: "Toggle theme",
            emptyTitle: "No items yet",
            emptyBody: "Add an entry to populate this view.",
            secondaryTitle: SECONDARY_ROUTE === "library" ? "Library" : "Preferences",
            secondaryBody: SECONDARY_ROUTE === "library" ? "Browse saved tracks." : "Appearance follows system settings.",
            inspectorHeading: "Selection details",
            statusReady: "Ready",
            items: [
              { id: "item-one", title: "Architecture brief", summary: "Semantic tokens and landmark layout." },
              { id: "item-two", title: "Release checklist", summary: "Automated accessibility and visual checks." },
            ],
          },
          "zh-Hans": {
            navLabel: "主导航",
            inspectorLabel: "选中项检查器",
            navPrimary: PRIMARY_ROUTE === "player" ? "正在播放" : "工作区",
            navSecondary: SECONDARY_ROUTE === "library" ? "资料库" : "偏好设置",
            themeToggle: "切换主题",
            emptyTitle: "暂无内容",
            emptyBody: "添加条目以填充当前视图。",
            secondaryTitle: SECONDARY_ROUTE === "library" ? "资料库" : "偏好设置",
            secondaryBody: SECONDARY_ROUTE === "library" ? "浏览已保存的曲目。" : "外观跟随系统设置。",
            inspectorHeading: "选中项详情",
            statusReady: "就绪",
            items: [
              { id: "item-one", title: "架构简报", summary: "语义化令牌与地标布局。" },
              { id: "item-two", title: "发布清单", summary: "自动化无障碍与视觉检查。" },
            ],
          },
        };

        function renderState(route, fixture, lang) {
          const copy = COPY[lang];
          document.documentElement.lang = lang;
          document.title = \(escaped);

          const shellEl = document.getElementById("app-shell");
          if (shellEl) {
            shellEl.dataset.testid = `faber.${route}.root`;
          }
          const titleEl = document.getElementById("app-title");
          if (titleEl) {
            titleEl.textContent = \(escaped);
            titleEl.dataset.testid = `faber.${route}.title`;
          }
          const navEl = document.getElementById("primary-nav");
          if (navEl) {
            navEl.setAttribute("aria-label", copy.navLabel);
          }
          const navPrimary = document.getElementById("nav-primary");
          const navSecondary = document.getElementById("nav-secondary");
          if (navPrimary) {
            navPrimary.textContent = copy.navPrimary;
            if (route === PRIMARY_ROUTE) {
              navPrimary.setAttribute("aria-current", "page");
            } else {
              navPrimary.removeAttribute("aria-current");
            }
          }
          if (navSecondary) {
            navSecondary.textContent = copy.navSecondary;
            if (route === SECONDARY_ROUTE) {
              navSecondary.setAttribute("aria-current", "page");
            } else {
              navSecondary.removeAttribute("aria-current");
            }
          }

          const toggleEl = document.getElementById("theme-toggle");
          if (toggleEl) {
            toggleEl.textContent = copy.themeToggle;
            toggleEl.dataset.testid = `faber.${route}.theme-toggle`;
          }

          const mainEl = document.getElementById("main-content");
          const inspectorEl = document.getElementById("inspector-panel");
          const statusEl = document.getElementById("status-line");
          if (statusEl) {
            statusEl.textContent = copy.statusReady;
          }

          if (mainEl) {
            mainEl.replaceChildren();
            if (route === SECONDARY_ROUTE) {
              mainEl.dataset.testid = `faber.${SECONDARY_ROUTE}.content`;
              const heading = document.createElement("h2");
              heading.textContent = copy.secondaryTitle;
              const body = document.createElement("p");
              body.className = "ds-muted";
              body.textContent = copy.secondaryBody;
              mainEl.append(heading, body);
            } else if (fixture === "empty") {
              mainEl.dataset.testid = `faber.${PRIMARY_ROUTE}.empty`;
              const heading = document.createElement("h2");
              heading.textContent = copy.emptyTitle;
              const body = document.createElement("p");
              body.className = "ds-muted";
              body.textContent = copy.emptyBody;
              mainEl.append(heading, body);
            } else {
              mainEl.dataset.testid = `faber.${PRIMARY_ROUTE}.content`;
              for (const item of copy.items) {
                const card = document.createElement("article");
                card.className = "ds-card";
                card.dataset.testid = `faber.${PRIMARY_ROUTE}.item.${item.id}`;
                const h = document.createElement("h2");
                h.textContent = item.title;
                const p = document.createElement("p");
                p.className = "ds-muted";
                p.textContent = item.summary;
                card.append(h, p);
                mainEl.append(card);
              }
            }
          }

          if (inspectorEl) {
            inspectorEl.setAttribute("aria-label", copy.inspectorLabel);
            inspectorEl.dataset.testid = `faber.${route}.inspector`;
            inspectorEl.replaceChildren();
            const heading = document.createElement("h2");
            heading.textContent = copy.inspectorHeading;
            inspectorEl.append(heading);
          }
        }

        export function bootstrapApp() {
          const harness = parseFaberHarness();
          if (harness.theme) {
            document.documentElement.dataset.theme = harness.theme;
          }
          renderState(harness.route, harness.fixture, harness.lang);

          const toggleEl = document.getElementById("theme-toggle");
          if (toggleEl) {
            toggleEl.addEventListener("click", () => {
              const next = document.documentElement.dataset.theme === "dark" ? "light" : "dark";
              document.documentElement.dataset.theme = next;
            });
          }

          window.addEventListener("hashchange", () => {
            const updated = parseFaberHarness();
            renderState(updated.route, updated.fixture, updated.lang);
          });
        }

        if (typeof document !== "undefined") {
          bootstrapApp();
        }
        """
    }

    private static func webPlaywrightConfigTS() -> String {
        """
        import { defineConfig } from "@playwright/test";

        export default defineConfig({
          testDir: "./tests",
          use: {
            baseURL: "http://127.0.0.1:4173",
          },
        });
        """
    }

    private static func webAuditSpecTS(primaryRoute: String) -> String {
        """
        import AxeBuilder from "@axe-core/playwright";
        import { expect, test } from "@playwright/test";

        test("golden shell landmark ARIA snapshot and axe audit (en light)", async ({ page }) => {
          await page.goto("/?faber_fixture=populated&faber_theme=light&faber_lang=en");
          await expect(page.getByTestId("faber.\(primaryRoute).root")).toBeVisible();
          await expect(page.locator("main")).toMatchAriaSnapshot(`
            - main:
              - article:
                - heading "Architecture brief" [level=2]
                - paragraph: Semantic tokens and landmark layout.
              - article:
                - heading "Release checklist" [level=2]
                - paragraph: Automated accessibility and visual checks.
          `);
          const results = await new AxeBuilder({ page }).analyze();
          expect(results.violations).toEqual([]);
        });

        test("golden shell localization and axe audit (zh-Hans dark)", async ({ page }) => {
          await page.goto("/?faber_fixture=populated&faber_theme=dark&faber_lang=zh-Hans");
          await expect(page.getByTestId("faber.\(primaryRoute).content")).toBeVisible();
          await expect(page.locator("main")).toContainText("架构简报");
          const results = await new AxeBuilder({ page }).analyze();
          expect(results.violations).toEqual([]);
        });
        """
    }

    private static func webPackageJSON(projectID: String) -> String {
        """
        {
          "name": \(jsonString(projectID + "-web")),
          "private": true,
          "type": "module",
          "scripts": {
            "test:faber": "playwright test tests/faber-audit.spec.ts"
          },
          "devDependencies": {
            "@axe-core/playwright": "^4.10.2",
            "@playwright/test": "^1.52.0"
          }
        }
        """
    }

    // MARK: - Escaping Helpers

    private static func jsonString(_ value: String) -> String {
        RepoInitAnalyzer.yamlQuoted(value)
    }

    private static func swiftStringLiteral(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x22: out += "\\\""
            case 0x5C: out += "\\\\"
            case 0x09: out += "\\t"
            case 0x0A: out += "\\n"
            case 0x0D: out += "\\r"
            case 0x00...0x1F, 0x7F, 0x85, 0x2028, 0x2029:
                out += String(format: "\\u{%X}", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func htmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
