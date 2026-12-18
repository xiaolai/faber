import CoreGraphics
import FaberCore
import Foundation
import ImageIO

/// Platform bucket for a discovered icon asset inside an opened project repository.
enum ProjectIconPlatform: String, CaseIterable, Identifiable, Sendable, Hashable {
    case apple
    case android
    case windows
    case harmony
    case linux
    case web
    case tray
    case generic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .apple: return "Apple"
        case .android: return "Android"
        case .windows: return "Windows"
        case .harmony: return "HarmonyOS"
        case .linux: return "Linux"
        case .web: return "Web"
        case .tray: return "Tray"
        case .generic: return "Brand"
        }
    }

    var systemImage: String {
        switch self {
        case .apple: return "apple.logo"
        case .android: return "iphone.gen3"
        case .windows: return "desktopcomputer"
        case .harmony: return "circle.hexagongrid"
        case .linux: return "terminal"
        case .web: return "globe"
        case .tray: return "menubar.rectangle"
        case .generic: return "app.dashed"
        }
    }

    var sortOrder: Int {
        switch self {
        case .apple: return 0
        case .android: return 1
        case .windows: return 2
        case .harmony: return 3
        case .linux: return 4
        case .web: return 5
        case .generic: return 6
        case .tray: return 7
        }
    }
}

/// Canonical source format of a discovered project icon asset.
enum ProjectIconKind: String, Sendable, Equatable, Hashable {
    case appleIconBundle
    case appIconSet
    case vectorSVG
    case rasterImage
    case macICNS

    var badgeTitle: String {
        switch self {
        case .appleIconBundle: return ".icon"
        case .appIconSet: return ".appiconset"
        case .vectorSVG: return "SVG"
        case .rasterImage: return "PNG"
        case .macICNS: return ".icns"
        }
    }
}

/// Single discovered app or tray icon candidate inside a project repository.
struct DiscoveredProjectIcon: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let url: URL
    let relativePath: String
    let displayName: String
    let platform: ProjectIconPlatform
    let kind: ProjectIconKind
    let isTray: Bool
    let pixelSize: Int?
    let priorityScore: Int

    var detailSubtitle: String {
        if let pixelSize, pixelSize > 0, kind != .appleIconBundle, kind != .vectorSVG {
            return "\(kind.badgeTitle) · \(pixelSize)×\(pixelSize)"
        }
        return kind.badgeTitle
    }
}

/// Complete app-agnostic icon discovery result for an opened project repository.
struct ProjectIconDiscoveryResult: Equatable, Sendable {
    let repoURL: URL
    let primaryAppIcon: DiscoveredProjectIcon?
    let primaryTrayIcon: DiscoveredProjectIcon?
    let discoveredIcons: [DiscoveredProjectIcon]
}

/// App-agnostic scanner that discovers real app & tray icons in any opened project repository.
///
/// Priority order for primary app icon:
/// 1. Apple `.icon` bundle (`*.icon/icon.json` + `Assets/`)
/// 2. `AppIcon.appiconset` (highest-resolution PNG)
/// 3. Master SVG/PNG icon assets (`assets/*icon*.{svg,png}`, `*AppIcon*.png`, `icon-1024.png`,
///    `logo.svg`, `web/public/*icon*.{svg,png}`, `android/**/ic_launcher*.png`,
///    `windows/**/Square*Logo*.png`, `harmony/**/app_icon*.png`, etc.)
/// 4. macOS `.icns`
enum ProjectIconDiscovery {
    private static let ignoredDirectoryNames: Set<String> = [
        ".git",
        "node_modules",
        ".build",
        "DerivedData",
        "dist",
        "build",
        ".wt",
        "Pods",
        ".next",
        ".nuxt",
        ".turbo",
        ".cache",
        "target",
        "vendor",
        ".gradle",
        "out",
        "coverage",
        "__pycache__",
        ".venv",
        ".faber",
        "Carthage",
        ".swiftpm",
        "Tests",
        "UITests",
        "Fixtures",
        "fixtures",
        "__tests__",
        "test-results",
    ]

    private static let rasterExtensions: Set<String> = ["png", "webp", "jpg", "jpeg"]

    /// Scans `repoURL` (read-only, ignoring build/dependency folders and symlinks) and returns
    /// the highest-priority primary app icon, primary tray icon, and curated per-platform icon list.
    static func discover(in repoURL: URL) -> ProjectIconDiscoveryResult {
        let rootURL = repoURL.standardizedFileURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir), isDir.boolValue else {
            return ProjectIconDiscoveryResult(
                repoURL: rootURL,
                primaryAppIcon: nil,
                primaryTrayIcon: nil,
                discoveredIcons: []
            )
        }

        var appCandidates: [DiscoveredProjectIcon] = []
        var trayCandidates: [DiscoveredProjectIcon] = []

        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .nameKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: nil
        ) else {
            return ProjectIconDiscoveryResult(
                repoURL: rootURL,
                primaryAppIcon: nil,
                primaryTrayIcon: nil,
                discoveredIcons: []
            )
        }

        let rootPathWithSlash = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"

        while let itemURL = enumerator.nextObject() as? URL {
            let values = try? itemURL.resourceValues(forKeys: Set(keys))
            if values?.isSymbolicLink == true {
                if values?.isDirectory == true {
                    enumerator.skipDescendants()
                }
                continue
            }

            let name = values?.name ?? itemURL.lastPathComponent
            let nameLower = name.lowercased()
            let isDirectory = values?.isDirectory ?? false

            if isDirectory {
                if ignoredDirectoryNames.contains(name) {
                    enumerator.skipDescendants()
                    continue
                }
                // Check Apple `.icon` bundle
                if nameLower.hasSuffix(".icon") {
                    enumerator.skipDescendants()
                    if let discovered = evaluateAppleIconBundle(at: itemURL, rootPathWithSlash: rootPathWithSlash) {
                        appCandidates.append(discovered)
                    }
                    continue
                }
                // Check `AppIcon.appiconset`
                if nameLower.hasSuffix(".appiconset") {
                    enumerator.skipDescendants()
                    if let discovered = evaluateAppIconSet(at: itemURL, rootPathWithSlash: rootPathWithSlash) {
                        appCandidates.append(discovered)
                    }
                    continue
                }
                // Check `MenuBarIcon.imageset` / `*Tray*.imageset`
                if nameLower.hasSuffix(".imageset"),
                   isTrayPath(nameLower) {
                    enumerator.skipDescendants()
                    if let discovered = evaluateTrayImageSet(at: itemURL, rootPathWithSlash: rootPathWithSlash) {
                        trayCandidates.append(discovered)
                    }
                    continue
                }
                // Skip Xcode project/workspace internals
                if nameLower.hasSuffix(".xcodeproj") || nameLower.hasSuffix(".xcworkspace") || nameLower.hasSuffix(".app") {
                    enumerator.skipDescendants()
                    continue
                }
                continue
            }

            let relativePath = relativePathString(for: itemURL, rootPathWithSlash: rootPathWithSlash)
            let ext = itemURL.pathExtension.lowercased()

            if ext == "icns" {
                let platform = inferPlatform(relativePath: relativePath, isTray: false)
                let size = highestICNSDimension(at: itemURL)
                appCandidates.append(
                    DiscoveredProjectIcon(
                        id: relativePath,
                        url: itemURL,
                        relativePath: relativePath,
                        displayName: itemURL.deletingPathExtension().lastPathComponent,
                        platform: platform == .generic ? .apple : platform,
                        kind: .macICNS,
                        isTray: false,
                        pixelSize: size,
                        priorityScore: 400 - min(size ?? 0, 1024) / 32
                    )
                )
                continue
            }

            guard ext == "svg" || rasterExtensions.contains(ext) else { continue }

            if isTrayCandidate(fileNameLower: nameLower, relativePathLower: relativePath.lowercased()) {
                if let tray = evaluateTrayFile(at: itemURL, relativePath: relativePath, ext: ext) {
                    trayCandidates.append(tray)
                }
                continue
            }

            if let appIcon = evaluateMasterIconFile(at: itemURL, relativePath: relativePath, ext: ext) {
                appCandidates.append(appIcon)
            }
        }

        let sortedApps = appCandidates.sorted(by: compareCandidates)
        let sortedTrays = trayCandidates.sorted(by: compareCandidates)

        let primaryApp = sortedApps.first
        let primaryTray = sortedTrays.first

        let curated = curateDiscoveredList(apps: sortedApps, trays: sortedTrays)

        return ProjectIconDiscoveryResult(
            repoURL: rootURL,
            primaryAppIcon: primaryApp,
            primaryTrayIcon: primaryTray,
            discoveredIcons: curated
        )
    }

    // MARK: - Bundle & Asset Evaluators

    private static func evaluateAppleIconBundle(at bundleURL: URL, rootPathWithSlash: String) -> DiscoveredProjectIcon? {
        let fm = FileManager.default
        let manifestURL = bundleURL.appendingPathComponent(AppleIconBundleCodec.manifestFilename, isDirectory: false)
        let assetsDirURL = bundleURL.appendingPathComponent(AppleIconBundleCodec.assetsDirectoryName, isDirectory: true)
        guard fm.fileExists(atPath: manifestURL.path),
              fm.fileExists(atPath: assetsDirURL.path) else {
            return nil
        }
        // Validate bundle is readable so broken/empty .icon directories do not hijack discovery.
        guard (try? AppleIconBundleCodec.read(from: bundleURL)) != nil else {
            return nil
        }
        let rel = relativePathString(for: bundleURL, rootPathWithSlash: rootPathWithSlash)
        let stem = bundleURL.deletingPathExtension().lastPathComponent
        let isAppIconNamed = stem.lowercased().contains("appicon")
        let score = isAppIconNamed ? 95 : 100
        return DiscoveredProjectIcon(
            id: rel,
            url: bundleURL,
            relativePath: rel,
            displayName: bundleURL.lastPathComponent,
            platform: .apple,
            kind: .appleIconBundle,
            isTray: false,
            pixelSize: 1024,
            priorityScore: score
        )
    }

    private static func evaluateAppIconSet(at iconSetURL: URL, rootPathWithSlash: String) -> DiscoveredProjectIcon? {
        guard let bestPNG = bestRasterImage(in: iconSetURL) else { return nil }
        let rel = relativePathString(for: iconSetURL, rootPathWithSlash: rootPathWithSlash)
        let bonus = min(bestPNG.pixelSize, 1024) / 32
        return DiscoveredProjectIcon(
            id: rel,
            url: bestPNG.url,
            relativePath: rel,
            displayName: iconSetURL.deletingPathExtension().lastPathComponent,
            platform: .apple,
            kind: .appIconSet,
            isTray: false,
            pixelSize: bestPNG.pixelSize,
            priorityScore: 220 - bonus
        )
    }

    private static func evaluateTrayImageSet(at imageSetURL: URL, rootPathWithSlash: String) -> DiscoveredProjectIcon? {
        guard let best = bestRasterImage(in: imageSetURL) else { return nil }
        let rel = relativePathString(for: imageSetURL, rootPathWithSlash: rootPathWithSlash)
        return DiscoveredProjectIcon(
            id: rel,
            url: best.url,
            relativePath: rel,
            displayName: imageSetURL.deletingPathExtension().lastPathComponent,
            platform: .tray,
            kind: .rasterImage,
            isTray: true,
            pixelSize: best.pixelSize,
            priorityScore: 150 - min(best.pixelSize, 512) / 16
        )
    }

    private static func evaluateTrayFile(
        at fileURL: URL,
        relativePath: String,
        ext: String
    ) -> DiscoveredProjectIcon? {
        let nameLower = fileURL.lastPathComponent.lowercased()
        let kind: ProjectIconKind = (ext == "svg") ? .vectorSVG : .rasterImage
        let size: Int?
        if ext == "svg" {
            guard isValidSVGFile(at: fileURL) else { return nil }
            size = 1024
        } else {
            guard let dims = rasterMaxDimension(at: fileURL), dims >= 16 else { return nil }
            size = dims
        }

        var score = 200
        if nameLower.contains("template") { score -= 30 }
        if nameLower.contains("@3x") { score -= 20 }
        else if nameLower.contains("@2x") { score -= 10 }
        if ext == "svg" { score -= 25 }
        score -= min(size ?? 0, 512) / 32

        return DiscoveredProjectIcon(
            id: relativePath,
            url: fileURL,
            relativePath: relativePath,
            displayName: fileURL.deletingPathExtension().lastPathComponent,
            platform: .tray,
            kind: kind,
            isTray: true,
            pixelSize: size,
            priorityScore: score
        )
    }

    private static func evaluateMasterIconFile(
        at fileURL: URL,
        relativePath: String,
        ext: String
    ) -> DiscoveredProjectIcon? {
        let relLower = relativePath.lowercased()
        let nameLower = fileURL.lastPathComponent.lowercased()
        let stemLower = fileURL.deletingPathExtension().lastPathComponent.lowercased()

        // Exclude background-only or noise assets (splash screens, badges, screenshots, dark-only variants if primary exists).
        if stemLower.contains("background") || stemLower.contains("splash") || stemLower.contains("banner")
            || stemLower.contains("screenshot") || stemLower.contains("wallpaper") || stemLower.contains("badge") {
            return nil
        }

        let isMasterIconMatch = matchesMasterIconPattern(stemLower: stemLower, nameLower: nameLower, relLower: relLower, ext: ext)
        guard isMasterIconMatch else { return nil }

        let kind: ProjectIconKind = (ext == "svg") ? .vectorSVG : .rasterImage
        let pixelSize: Int?
        if ext == "svg" {
            guard isValidSVGFile(at: fileURL) else { return nil }
            pixelSize = 1024
        } else {
            guard let dims = rasterMaxDimension(at: fileURL), dims >= 32 else { return nil }
            pixelSize = dims
        }

        let platform = inferPlatform(relativePath: relativePath, isTray: false)
        var score = 340

        // Prefer dedicated high-res master icon files and SVGs
        if stemLower.contains("appicon") || stemLower == "app_icon_512" || stemLower == "app_icon" || stemLower == "icon-1024" || stemLower == "icon_1024" {
            score -= 40
        } else if stemLower == "icon-512" || stemLower == "icon_512" || stemLower == "icon" || stemLower == "logo" {
            score -= 30
        } else if stemLower.contains("ic_launcher") {
            score -= 22
            if relLower.contains("xxxhdpi") { score -= 12 }
            else if relLower.contains("xxhdpi") { score -= 8 }
            else if relLower.contains("xhdpi") { score -= 4 }
            if stemLower == "ic_launcher" { score -= 4 }
        } else if stemLower.contains("square") && stemLower.contains("logo") {
            score -= 18
        } else if stemLower.contains("apple-touch-icon") {
            score -= 14
        } else if stemLower.contains("favicon") {
            score += 15
        }

        if stemLower.contains("maskable") {
            score += 6
        }
        if stemLower.contains("foreground") {
            score += 4
        }
        if ext == "svg" {
            score -= 12
        } else if let size = pixelSize {
            if size >= 1024 { score -= 24 }
            else if size >= 512 { score -= 18 }
            else if size >= 192 { score -= 10 }
            else if size >= 128 { score -= 4 }
            else { score += 12 }
        }

        return DiscoveredProjectIcon(
            id: relativePath,
            url: fileURL,
            relativePath: relativePath,
            displayName: fileURL.deletingPathExtension().lastPathComponent,
            platform: platform,
            kind: kind,
            isTray: false,
            pixelSize: pixelSize,
            priorityScore: score
        )
    }

    private static func matchesMasterIconPattern(
        stemLower: String,
        nameLower: String,
        relLower: String,
        ext: String
    ) -> Bool {
        // Explicit cross-platform canonical paths & names
        if stemLower.contains("appicon") || stemLower.contains("app_icon") || stemLower.contains("app-icon") {
            return true
        }
        if stemLower == "ic_launcher" || stemLower == "ic_launcher_round" || stemLower == "ic_launcher_foreground" {
            return true
        }
        if (relLower.contains("windows/") || relLower.contains("msix/"))
            && (stemLower.contains("square") && stemLower.contains("logo") || stemLower == "storelogo" || stemLower.contains("icon")) {
            return true
        }
        if (relLower.contains("harmony/") || relLower.contains("harmonyos/"))
            && (stemLower.contains("icon") || stemLower.contains("logo")) {
            return true
        }
        if (relLower.contains("web/public/") || relLower.contains("public/"))
            && (stemLower.contains("icon") || stemLower.contains("favicon") || stemLower == "logo") {
            return true
        }
        if (relLower.contains("assets/") || relLower.contains("brand/") || relLower.contains("icons/") || relLower.contains("resources/"))
            && (stemLower.contains("icon") || stemLower == "logo") {
            return true
        }
        if (stemLower == "icon" || stemLower == "logo" || stemLower.hasPrefix("icon-") || stemLower.hasPrefix("icon_"))
            && (ext == "svg" || ext == "png") {
            return true
        }
        return false
    }

    private static func isTrayCandidate(fileNameLower: String, relativePathLower: String) -> Bool {
        isTrayPath(fileNameLower) || relativePathLower.contains("/tray/") || relativePathLower.contains("/menubar/")
    }

    private static func isTrayPath(_ valueLower: String) -> Bool {
        valueLower.contains("tray")
            || valueLower.contains("menubar")
            || valueLower.contains("menu_bar")
            || valueLower.contains("menu-bar")
            || valueLower.contains("statusbar")
            || valueLower.contains("status_icon")
    }

    private static func inferPlatform(relativePath: String, isTray: Bool) -> ProjectIconPlatform {
        if isTray { return .tray }
        let lower = relativePath.lowercased()
        if lower.hasSuffix(".icon") || lower.hasSuffix(".appiconset") || lower.hasSuffix(".icns")
            || lower.contains("apple/") || lower.contains("macos/") || lower.contains("ios/")
            || lower.contains("xcassets/") {
            return .apple
        }
        if lower.contains("android/") || lower.contains("mipmap-") || lower.contains("ic_launcher") {
            return .android
        }
        if lower.contains("windows/") || lower.contains("msix/") || lower.contains("square150x150") || lower.contains("square44x44") || lower.contains("storelogo") {
            return .windows
        }
        if lower.contains("harmony/") || lower.contains("harmonyos/") || lower.contains("appscope/") {
            return .harmony
        }
        if lower.contains("linux/") || lower.contains("hicolor/") || lower.contains("freedesktop/") {
            return .linux
        }
        if lower.contains("web/") || lower.contains("public/") || lower.contains("favicon") || lower.contains("apple-touch-icon") || lower.contains("pwa/") {
            return .web
        }
        return .generic
    }

    // MARK: - Resolution & Curation Helpers

    private static func compareCandidates(_ lhs: DiscoveredProjectIcon, _ rhs: DiscoveredProjectIcon) -> Bool {
        if lhs.priorityScore != rhs.priorityScore {
            return lhs.priorityScore < rhs.priorityScore
        }
        let lhsSize = lhs.pixelSize ?? 0
        let rhsSize = rhs.pixelSize ?? 0
        if lhsSize != rhsSize {
            return lhsSize > rhsSize
        }
        return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
    }

    /// Deduplicates density variants (e.g. Android `mipmap-mdpi`..`xxxhdpi`, `@1x`/`@2x`/`@3x` tray)
    /// while preserving all distinct per-platform icon assets sorted cleanly by platform.
    private static func curateDiscoveredList(
        apps: [DiscoveredProjectIcon],
        trays: [DiscoveredProjectIcon]
    ) -> [DiscoveredProjectIcon] {
        var bestBySlot: [String: DiscoveredProjectIcon] = [:]

        for item in apps {
            let normalizedName = normalizeDensityStem(item.displayName)
            let slotKey = "\(item.platform.rawValue)::\(item.kind.rawValue)::\(normalizedName)"
            if let existing = bestBySlot[slotKey] {
                if compareCandidates(item, existing) {
                    bestBySlot[slotKey] = item
                }
            } else {
                bestBySlot[slotKey] = item
            }
        }

        // Cap per-platform entries to keep sidebar crisp while keeping highest-res representatives.
        var groupedByPlatform: [ProjectIconPlatform: [DiscoveredProjectIcon]] = [:]
        for item in bestBySlot.values {
            groupedByPlatform[item.platform, default: []].append(item)
        }

        var result: [DiscoveredProjectIcon] = []
        for platform in ProjectIconPlatform.allCases.sorted(by: { $0.sortOrder < $1.sortOrder }) {
            guard platform != .tray else { continue }
            let items = (groupedByPlatform[platform] ?? []).sorted(by: compareCandidates)
            result.append(contentsOf: items.prefix(3))
        }

        // Deduplicate tray icons by normalized stem (@1x/@2x/@3x)
        var bestTrayBySlot: [String: DiscoveredProjectIcon] = [:]
        for tray in trays {
            let normalizedName = normalizeDensityStem(tray.displayName)
            if let existing = bestTrayBySlot[normalizedName] {
                if compareCandidates(tray, existing) {
                    bestTrayBySlot[normalizedName] = tray
                }
            } else {
                bestTrayBySlot[normalizedName] = tray
            }
        }
        let curatedTrays = bestTrayBySlot.values.sorted(by: compareCandidates).prefix(2)
        result.append(contentsOf: curatedTrays)

        return result
    }

    private static func normalizeDensityStem(_ stem: String) -> String {
        var s = stem.lowercased()
        for suffix in ["@3x", "@2x", "@1x", "-512", "_512", "-192", "_192", "-1024", "_1024", "-32x32", "-16x16"] {
            if s.hasSuffix(suffix) {
                s = String(s.dropLast(suffix.count))
            }
        }
        return s
    }

    private static func bestRasterImage(in directoryURL: URL) -> (url: URL, pixelSize: Int)? {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var best: (url: URL, pixelSize: Int, penalty: Int)?
        for fileURL in contents {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
            let ext = fileURL.pathExtension.lowercased()
            guard rasterExtensions.contains(ext) else { continue }
            guard let dim = rasterMaxDimension(at: fileURL), dim > 0 else { continue }
            let nameLower = fileURL.lastPathComponent.lowercased()
            let penalty = (nameLower.contains("dark") || nameLower.contains("tinted")) ? 1 : 0
            if let current = best {
                if penalty < current.penalty || (penalty == current.penalty && dim > current.pixelSize) {
                    best = (fileURL, dim, penalty)
                }
            } else {
                best = (fileURL, dim, penalty)
            }
        }
        return best.map { ($0.url, $0.pixelSize) }
    }

    private static func rasterMaxDimension(at url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = props[kCGImagePropertyPixelHeight] as? NSNumber else {
            return nil
        }
        return max(width.intValue, height.intValue)
    }

    private static func highestICNSDimension(at url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        var maxDim = 0
        for index in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
               let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = props[kCGImagePropertyPixelHeight] as? NSNumber {
                maxDim = max(maxDim, width.intValue, height.intValue)
            }
        }
        return maxDim > 0 ? maxDim : nil
    }

    /// Decodes the highest-resolution `CGImage` from an `.icns` container.
    static func decodeHighestResolutionICNS(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }

        var bestIndex = 0
        var bestPixels = 0
        for index in 0..<count {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
               let width = props[kCGImagePropertyPixelWidth] as? NSNumber,
               let height = props[kCGImagePropertyPixelHeight] as? NSNumber {
                let pixels = width.intValue * height.intValue
                if pixels > bestPixels {
                    bestPixels = pixels
                    bestIndex = index
                }
            }
        }
        return CGImageSourceCreateImageAtIndex(source, bestIndex, nil)
    }

    private static func isValidSVGFile(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return false }
        return SafeFileIO.isValidSVGData(data)
    }

    private static func relativePathString(for url: URL, rootPathWithSlash: String) -> String {
        let full = url.standardizedFileURL.path
        if full.hasPrefix(rootPathWithSlash) {
            return String(full.dropFirst(rootPathWithSlash.count))
        }
        return url.lastPathComponent
    }
}
