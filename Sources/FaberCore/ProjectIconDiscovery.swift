import CoreGraphics
import FaberRust
import Foundation
import ImageIO

/// Platform bucket for a discovered icon asset inside an opened project repository.
package enum ProjectIconPlatform: String, CaseIterable, Identifiable, Sendable, Hashable {
    case apple
    case android
    case windows
    case harmony
    case linux
    case web
    case tray
    case generic

    package var id: String { rawValue }

    package var displayName: String {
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

    package var systemImage: String {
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

    package var sortOrder: Int {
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
package enum ProjectIconKind: String, Sendable, Equatable, Hashable {
    case appleIconBundle
    case appIconSet
    case vectorSVG
    case rasterImage
    case macICNS

    package var badgeTitle: String {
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
package struct DiscoveredProjectIcon: Identifiable, Equatable, Hashable, Sendable {
    package let id: String
    package let url: URL
    package let relativePath: String
    package let displayName: String
    package let platform: ProjectIconPlatform
    package let kind: ProjectIconKind
    package let isTray: Bool
    package let pixelSize: Int?
    package let priorityScore: Int

    package var detailSubtitle: String {
        if let pixelSize, pixelSize > 0, kind != .appleIconBundle, kind != .vectorSVG {
            return "\(kind.badgeTitle) · \(pixelSize)×\(pixelSize)"
        }
        return kind.badgeTitle
    }
}

/// Complete app-agnostic icon discovery result for an opened project repository.
package struct ProjectIconDiscoveryResult: Equatable, Sendable {
    package let repoURL: URL
    package let primaryAppIcon: DiscoveredProjectIcon?
    package let primaryTrayIcon: DiscoveredProjectIcon?
    package let discoveredIcons: [DiscoveredProjectIcon]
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
package enum ProjectIconDiscovery {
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
    package static func discover(in repoURL: URL) -> ProjectIconDiscoveryResult {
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
                   candidate(nameLower, size: 0).platform == 8 {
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

            // Exclude unrelated files before opening them. The second call
            // uses the decoded dimensions for minimum size and final ranking.
            guard candidate(relativePath, size: 1024).platform != 0 else { continue }
            let size: Int?
            let kind: ProjectIconKind
            switch ext {
            case "icns":
                size = highestICNSDimension(at: itemURL)
                kind = .macICNS
            case "svg":
                guard isValidSVGFile(at: itemURL) else { continue }
                size = 1024
                kind = .vectorSVG
            default:
                guard rasterExtensions.contains(ext), let dimension = rasterMaxDimension(at: itemURL) else { continue }
                size = dimension
                kind = .rasterImage
            }
            let choice = candidate(relativePath, size: size ?? 0)
            guard let platform = platforms[choice.platform] else { continue }
            let icon = DiscoveredProjectIcon(
                id: relativePath, url: itemURL, relativePath: relativePath,
                displayName: itemURL.deletingPathExtension().lastPathComponent,
                platform: platform, kind: kind, isTray: platform == .tray, pixelSize: size,
                priorityScore: Int(choice.score)
            )
            if icon.isTray { trayCandidates.append(icon) } else { appCandidates.append(icon) }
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
        let score = Int(candidate(rel, size: 1024).score)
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
        return DiscoveredProjectIcon(
            id: rel,
            url: bestPNG.url,
            relativePath: rel,
            displayName: iconSetURL.deletingPathExtension().lastPathComponent,
            platform: .apple,
            kind: .appIconSet,
            isTray: false,
            pixelSize: bestPNG.pixelSize,
            priorityScore: Int(candidate(rel, size: bestPNG.pixelSize).score)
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
            priorityScore: Int(candidate(rel, size: best.pixelSize).score)
        )
    }

    private static let platforms: [UInt8: ProjectIconPlatform] = [
        1: .apple, 2: .android, 3: .windows, 4: .harmony,
        5: .linux, 6: .web, 7: .generic, 8: .tray
    ]

    private static func candidate(_ path: String, size: Int) -> FaberIconCandidate {
        path.withCString { faber_icon_candidate_v1($0, UInt32(clamping: size)) }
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
    package static func decodeHighestResolutionICNS(from data: Data) -> CGImage? {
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
