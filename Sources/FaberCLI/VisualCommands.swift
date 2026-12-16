import FaberCore
import FaberRuntime
import Foundation

// MARK: - Subcommand ASTs

enum BaselineSubcommand: Equatable, Sendable {
    case save(
        imagePath: String,
        platform: String,
        name: String,
        theme: String,
        posture: String,
        dirPath: String?,
        scale: Double,
        ignoreRegions: [IgnoreRegion],
        json: Bool
    )
    case check(
        imagePath: String,
        platform: String,
        name: String,
        theme: String,
        posture: String,
        dirPath: String?,
        threshold: Double,
        minSSIM: Double,
        heatmapPath: String?,
        contactSheetPath: String?,
        ignoreRegions: [IgnoreRegion],
        json: Bool
    )
    case list(
        platform: String?,
        dirPath: String?,
        json: Bool
    )
}

struct ContactSheetInputSpec: Equatable, Sendable {
    let label: String?
    let path: String
}

// MARK: - Visual Command Handlers (diff, baseline, contact-sheet)

enum VisualCommands {
    // MARK: - faber diff

    static func runDiff(
        beforePath: String,
        afterPath: String,
        outputSheetPath: String?,
        heatmapPath: String?,
        threshold: Double,
        minSSIM: Double,
        ignoreRegions: [IgnoreRegion],
        json: Bool
    ) throws -> CLIOutput {
        let beforeURL = URL(fileURLWithPath: beforePath).standardizedFileURL
        let afterURL = URL(fileURLWithPath: afterPath).standardizedFileURL
        let sheetURL = outputSheetPath.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let heatmapURL = heatmapPath.map { URL(fileURLWithPath: $0).standardizedFileURL }

        var isDirA: ObjCBool = false
        var isDirB: ObjCBool = false
        let fm = FileManager.default
        let existsA = fm.fileExists(atPath: beforeURL.path, isDirectory: &isDirA)
        let existsB = fm.fileExists(atPath: afterURL.path, isDirectory: &isDirB)

        if existsA && existsB && (isDirA.boolValue || isDirB.boolValue) {
            let receipt = try VisualDiffEngine.diffAuditRuns(
                runAURL: beforeURL,
                runBURL: afterURL,
                outputPathURL: sheetURL,
                heatmapOutputURL: heatmapURL,
                threshold: threshold,
                ssimThreshold: minSSIM,
                ignoreRegions: ignoreRegions
            )
            let exitCode: Int32 = receipt.passed ? 0 : 1
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
            }
            let status = receipt.passed ? "PASS" : "FAIL"
            var lines = [
                "DIFF \(status): minSSIM=\(String(format: "%.4f", receipt.minSSIM)) (min=\(String(format: "%.4f", minSSIM))), maxPixelDiff=\(String(format: "%.4f", receipt.maxPixelDiffRatio)) (threshold=\(String(format: "%.4f", threshold))), items=\(receipt.items.count)",
            ]
            if let sheet = receipt.contactSheetPath {
                lines.append("  contactSheet: \(sheet)")
            }
            return CLIOutput(
                stdout: receipt.passed ? lines.joined(separator: "\n") + "\n" : "",
                stderr: receipt.passed ? "" : lines.joined(separator: "\n") + "\n",
                exitCode: exitCode
            )
        }

        let receipt = try VisualDiffEngine.diffImages(
            beforeURL: beforeURL,
            afterURL: afterURL,
            outputContactSheetURL: sheetURL,
            heatmapOutputURL: heatmapURL,
            threshold: threshold,
            ssimThreshold: minSSIM,
            ignoreRegions: ignoreRegions
        )
        let exitCode: Int32 = receipt.passed ? 0 : 1
        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
        }
        let status = receipt.passed ? "PASS" : "FAIL"
        var lines = [
            "DIFF \(status): ssim=\(String(format: "%.4f", receipt.ssim)) (min=\(String(format: "%.4f", minSSIM))), pixelDiff=\(String(format: "%.2f", receipt.pixelDiffPercent))% (threshold=\(String(format: "%.2f", threshold * 100.0))%), dhash=\(receipt.dhashDistance)",
        ]
        if let hm = receipt.heatmapPath {
            lines.append("  heatmap: \(hm)")
        }
        if let sheet = receipt.contactSheetPath {
            lines.append("  contactSheet: \(sheet)")
        }
        return CLIOutput(
            stdout: receipt.passed ? lines.joined(separator: "\n") + "\n" : "",
            stderr: receipt.passed ? "" : lines.joined(separator: "\n") + "\n",
            exitCode: exitCode
        )
    }

    // MARK: - faber baseline

    static func runBaseline(_ subcommand: BaselineSubcommand) throws -> CLIOutput {
        switch subcommand {
        case .save(let imagePath, let platform, let name, let theme, let posture, let dirPath, let scale, let ignoreRegions, let json):
            let store = VisualBaselineStore(rootURL: dirPath.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let receipt = try store.save(
                imageURL: URL(fileURLWithPath: imagePath),
                platform: platform,
                name: name,
                theme: theme,
                posture: posture,
                scale: scale,
                ignoreRegions: ignoreRegions
            )
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            let b = receipt.baseline
            let line = "BASELINE \(receipt.action.uppercased()): \(b.id) (\(b.width)×\(b.height), sha256=\(b.sha256.prefix(12))) -> \(b.imagePath)\n"
            return CLIOutput(stdout: line, stderr: "", exitCode: 0)

        case .check(let imagePath, let platform, let name, let theme, let posture, let dirPath, let threshold, let minSSIM, let heatmapPath, let contactSheetPath, let ignoreRegions, let json):
            let store = VisualBaselineStore(rootURL: dirPath.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let receipt = try store.check(
                imageURL: URL(fileURLWithPath: imagePath),
                platform: platform,
                name: name,
                theme: theme,
                posture: posture,
                threshold: threshold,
                minSSIM: minSSIM,
                heatmapOutputURL: heatmapPath.map { URL(fileURLWithPath: $0) },
                contactSheetOutputURL: contactSheetPath.map { URL(fileURLWithPath: $0) },
                extraIgnoreRegions: ignoreRegions
            )
            let exitCode: Int32 = receipt.passed ? 0 : 1
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: exitCode)
            }
            let status = receipt.passed ? "PASS" : "FAIL"
            var lines = [
                "BASELINE CHECK \(status): \(receipt.baseline.id) ssim=\(String(format: "%.4f", receipt.diff.ssim)) (min=\(String(format: "%.4f", minSSIM))), pixelDiff=\(String(format: "%.2f", receipt.diff.pixelDiffPercent))% (threshold=\(String(format: "%.2f", threshold * 100.0))%)",
            ]
            if let hm = receipt.diff.heatmapPath {
                lines.append("  heatmap: \(hm)")
            }
            if let sheet = receipt.diff.contactSheetPath {
                lines.append("  contactSheet: \(sheet)")
            }
            return CLIOutput(
                stdout: receipt.passed ? lines.joined(separator: "\n") + "\n" : "",
                stderr: receipt.passed ? "" : lines.joined(separator: "\n") + "\n",
                exitCode: exitCode
            )

        case .list(let platform, let dirPath, let json):
            let store = VisualBaselineStore(rootURL: dirPath.map { URL(fileURLWithPath: $0, isDirectory: true) })
            let receipt = try store.list(platform: platform)
            if json {
                return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
            }
            if receipt.baselines.isEmpty {
                return CLIOutput(stdout: "No baselines found under \(receipt.baselinesDir)\n", stderr: "", exitCode: 0)
            }
            var lines = ["Baselines (\(receipt.count)) under \(receipt.baselinesDir):"]
            for b in receipt.baselines {
                lines.append("  \(b.id)  \(b.width)×\(b.height)  sha256:\(b.sha256.prefix(12))  \(b.savedAt)")
            }
            return CLIOutput(stdout: lines.joined(separator: "\n") + "\n", stderr: "", exitCode: 0)
        }
    }

    // MARK: - faber contact-sheet / faber live grid

    static func runContactSheet(
        inputs: [ContactSheetInputSpec],
        directoryPath: String?,
        fromLiveState: Bool,
        outputPath: String,
        columns: Int?,
        cellWidth: Int,
        cellHeight: Int,
        title: String?,
        json: Bool
    ) throws -> CLIOutput {
        var resolvedInputs: [ContactSheetInput] = []

        for spec in inputs {
            let url = URL(fileURLWithPath: spec.path).standardizedFileURL
            let derivedLabel = spec.label ?? deriveLabel(from: url)
            let derivedPlatform = detectPlatform(from: derivedLabel) ?? detectPlatform(from: url.path)
            resolvedInputs.append(ContactSheetInput(
                label: derivedLabel,
                platform: derivedPlatform,
                imageURL: url
            ))
        }

        if let directoryPath {
            let dirURL = URL(fileURLWithPath: directoryPath, isDirectory: true).standardizedFileURL
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
                throw CLIError.runtime("Contact-sheet directory not found at '\(dirURL.path)'.")
            }
            let outStdPath = URL(fileURLWithPath: outputPath).standardizedFileURL.path
            let pngs = collectContactSheetPNGs(in: dirURL, excludingPath: outStdPath)
            for fileURL in pngs {
                let label = deriveLabel(from: fileURL, relativeTo: dirURL)
                let platform = detectPlatform(from: label) ?? detectPlatform(from: fileURL.path)
                resolvedInputs.append(ContactSheetInput(
                    label: label,
                    platform: platform,
                    imageURL: fileURL
                ))
            }
        }

        if fromLiveState {
            let store = LiveWallStateStore()
            let snapshot = store.load()
            for platform in LivePlatform.allCases {
                guard let frame = snapshot.capturedFrames[platform.rawValue],
                      !frame.path.isEmpty,
                      FileManager.default.fileExists(atPath: frame.path)
                else {
                    continue
                }
                let badge = frame.error == nil ? "OK" : "ERR"
                resolvedInputs.append(ContactSheetInput(
                    label: platform.displayName,
                    platform: platform.rawValue,
                    imageURL: URL(fileURLWithPath: frame.path),
                    subtitle: frame.routeId,
                    badge: badge
                ))
            }
        }

        guard !resolvedInputs.isEmpty else {
            throw CLIError.usage("No PNG inputs provided for contact-sheet. Pass <image.png> / <label=image.png>, --dir <dir>, or --from-live-state.")
        }

        let receipt = try VisualDiffEngine.renderGridContactSheet(
            items: resolvedInputs,
            outputURL: URL(fileURLWithPath: outputPath),
            columns: columns,
            cellWidth: cellWidth,
            cellHeight: cellHeight,
            title: title
        )

        if json {
            return CLIOutput(stdout: try CLIRunner.encodeJSON(receipt) + "\n", stderr: "", exitCode: 0)
        }
        let line = "CONTACT SHEET: \(receipt.cellCount) cell(s) (\(receipt.columns)×\(receipt.rows), \(receipt.width)×\(receipt.height)) -> \(receipt.outputPath)\n"
        return CLIOutput(stdout: line, stderr: "", exitCode: 0)
    }

    private static func collectContactSheetPNGs(in directory: URL, excludingPath: String) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var urls: [URL] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "png" else { continue }
            let std = fileURL.standardizedFileURL
            if std.path == excludingPath { continue }
            let lower = std.lastPathComponent.lowercased()
            if lower.contains("contact-sheet") || lower.hasPrefix("heatmap-") { continue }
            urls.append(std)
        }
        urls.sort { $0.path < $1.path }
        return urls
    }

    private static func deriveLabel(from url: URL, relativeTo root: URL? = nil) -> String {
        if let root {
            let base = root.standardizedFileURL.path
            let full = url.standardizedFileURL.path
            if full.hasPrefix(base + "/") {
                let rel = String(full.dropFirst(base.count + 1))
                let withoutExt = (rel as NSString).deletingPathExtension
                return withoutExt.replacingOccurrences(of: "/", with: " / ")
            }
        }
        return url.deletingPathExtension().lastPathComponent
    }

    private static func detectPlatform(from text: String) -> String? {
        let lower = text.lowercased()
        let known = ["macos", "ios", "android", "web", "windows", "linux", "harmony"]
        return known.first(where: { lower.contains($0) })
    }
}
