import FaberProtocol
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

// MARK: - Frozen Web A/B Matrix Types

public struct WebMatrixRequiredSpec: Codable, Equatable, Sendable {
    public let targets: [String: [String]]
    public let scenes: [String]
    public let viewportCSS: [Int]
    public let fixture: String
    public let checks: [String]
    public let bundles: [String: String]
    public let versions: [String: [String]]
    public let run: String

    public static let canonicalTargetOrder = ["web-safari", "web-chrome", "web-firefox"]

    public init(
        targets: [String: [String]],
        scenes: [String],
        viewportCSS: [Int],
        fixture: String,
        checks: [String],
        bundles: [String: String],
        versions: [String: [String]],
        run: String
    ) {
        self.targets = targets
        self.scenes = scenes
        self.viewportCSS = viewportCSS
        self.fixture = fixture
        self.checks = checks
        self.bundles = bundles
        self.versions = versions
        self.run = run
    }

    public var orderedKeys: [WebMatrixCellKey] {
        Self.canonicalTargetOrder.flatMap { target in
            scenes.map { scene in WebMatrixCellKey(target: target, scene: scene) }
        }
    }
}

public struct WebMatrixCellKey: Codable, Hashable, Sendable {
    public let target: String
    public let scene: String

    public init(target: String, scene: String) {
        self.target = target
        self.scene = scene
    }
}

public struct WebMatrixObservationRow: Codable, Equatable, Sendable {
    public let run: String?
    public let fixture: String?
    public let viewportCSS: [Int]?
    public let target: String
    public let scene: String
    public let side: String
    public let bundle: String?
    public let product: String?
    public let driver: String?
    public let observedVersion: String?
    public let driverVersion: String?
    public let capture: String?
    public let freshCapture: Bool?
    public let checks: [String: String]

    public init(
        run: String?,
        fixture: String?,
        viewportCSS: [Int]?,
        target: String,
        scene: String,
        side: String,
        bundle: String?,
        product: String?,
        driver: String?,
        observedVersion: String?,
        driverVersion: String?,
        capture: String?,
        freshCapture: Bool?,
        checks: [String: String]
    ) {
        self.run = run
        self.fixture = fixture
        self.viewportCSS = viewportCSS
        self.target = target
        self.scene = scene
        self.side = side
        self.bundle = bundle
        self.product = product
        self.driver = driver
        self.observedVersion = observedVersion
        self.driverVersion = driverVersion
        self.capture = capture
        self.freshCapture = freshCapture
        self.checks = checks
    }

    /// Parses a flat JSON dictionary row (matching `web-cases.json` format where check names are top-level keys).
    public static func fromFlatDictionary(_ dict: [String: Any], checkNames: [String]) -> WebMatrixObservationRow {
        let viewport = (dict["viewportCSS"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue }
        var checks: [String: String] = [:]
        if let nested = dict["checks"] as? [String: String] {
            checks = nested
        }
        for name in checkNames {
            if let val = dict[name] as? String {
                checks[name] = val
            }
        }
        let fresh: Bool?
        if let b = dict["freshCapture"] as? Bool {
            fresh = b
        } else {
            fresh = nil
        }
        return WebMatrixObservationRow(
            run: dict["run"] as? String,
            fixture: dict["fixture"] as? String,
            viewportCSS: viewport,
            target: dict["target"] as? String ?? "",
            scene: dict["scene"] as? String ?? "",
            side: dict["side"] as? String ?? "",
            bundle: dict["bundle"] as? String,
            product: dict["product"] as? String,
            driver: dict["driver"] as? String,
            observedVersion: dict["observedVersion"] as? String,
            driverVersion: dict["driverVersion"] as? String,
            capture: dict["capture"] as? String,
            freshCapture: fresh,
            checks: checks
        )
    }
}

public enum WebMatrixCellOutcome: String, Codable, Equatable, Sendable {
    case pass
    case fail
    case incomplete
}

public struct WebMatrixCellReport: Codable, Equatable, Sendable {
    public let target: String
    public let scene: String
    public let product: String?
    public let driver: String?
    public let expectedBrowserVersion: String?
    public let expectedDriverVersion: String?
    public let outcome: WebMatrixCellOutcome
    public let hasGap: Bool
    public let baselineValid: Bool
    public let regressionAttributed: Bool
    public let captureReused: Bool
    public let failedChecks: [String]
    public let preservedDuplicateFailures: [String]
    public let reason: String?

    public init(
        target: String,
        scene: String,
        product: String?,
        driver: String?,
        expectedBrowserVersion: String?,
        expectedDriverVersion: String?,
        outcome: WebMatrixCellOutcome,
        hasGap: Bool,
        baselineValid: Bool,
        regressionAttributed: Bool,
        captureReused: Bool,
        failedChecks: [String],
        preservedDuplicateFailures: [String],
        reason: String?
    ) {
        self.target = target
        self.scene = scene
        self.product = product
        self.driver = driver
        self.expectedBrowserVersion = expectedBrowserVersion
        self.expectedDriverVersion = expectedDriverVersion
        self.outcome = outcome
        self.hasGap = hasGap
        self.baselineValid = baselineValid
        self.regressionAttributed = regressionAttributed
        self.captureReused = captureReused
        self.failedChecks = failedChecks
        self.preservedDuplicateFailures = preservedDuplicateFailures
        self.reason = reason
    }
}

public struct WebMatrixCounts: Codable, Equatable, Sendable {
    public let pass: Int
    public let fail: Int
    public let incomplete: Int

    public init(pass: Int, fail: Int, incomplete: Int) {
        self.pass = pass
        self.fail = fail
        self.incomplete = incomplete
    }
}

public struct WebMatrixEvaluationResult: Codable, Equatable, Sendable {
    public let run: String
    public let requiredCount: Int
    public let counts: WebMatrixCounts
    public let rejected: Int
    public let gapCount: Int
    public let jobOutcome: String
    public let exitCode: Int32
    public let cells: [WebMatrixCellReport]
    public let specErrors: [String]

    public var ok: Bool { exitCode == 0 && specErrors.isEmpty }

    public init(
        run: String,
        requiredCount: Int,
        counts: WebMatrixCounts,
        rejected: Int,
        gapCount: Int,
        jobOutcome: String,
        exitCode: Int32,
        cells: [WebMatrixCellReport],
        specErrors: [String] = []
    ) {
        self.run = run
        self.requiredCount = requiredCount
        self.counts = counts
        self.rejected = rejected
        self.gapCount = gapCount
        self.jobOutcome = jobOutcome
        self.exitCode = exitCode
        self.cells = cells
        self.specErrors = specErrors
    }

    private enum CodingKeys: String, CodingKey {
        case run, requiredCount, counts, rejected, gapCount, jobOutcome, exitCode, cells, specErrors
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.run = try c.decode(String.self, forKey: .run)
        self.requiredCount = try c.decode(Int.self, forKey: .requiredCount)
        self.counts = try c.decode(WebMatrixCounts.self, forKey: .counts)
        self.rejected = try c.decode(Int.self, forKey: .rejected)
        self.gapCount = try c.decode(Int.self, forKey: .gapCount)
        self.jobOutcome = try c.decode(String.self, forKey: .jobOutcome)
        self.exitCode = try c.decode(Int32.self, forKey: .exitCode)
        self.cells = try c.decode([WebMatrixCellReport].self, forKey: .cells)
        self.specErrors = try c.decodeIfPresent([String].self, forKey: .specErrors) ?? []
    }
}

// MARK: - Evaluator

/// Frozen-set 6-cell A/B web browser matrix evaluator (3 products × 2 scenes = 6 cells / 12 unique captures).
/// Enforces exact exit code precedence:
///   2 (invalid spec or rejected undeclared rows) > 5 (unknown jobOutcome) > 1 (confirmed B failure) > 3 (incomplete/gaps) > 0 (all pass).
public enum WebMatrixEvaluator {
    /// Server-fixed canonical `(product, driver)` bindings for the 3 required desktop browser targets.
    /// Callers cannot alias multiple target keys onto the same browser product or driver.
    public static let canonicalTargetSpecs: [String: (products: Set<String>, driver: String)] = [
        "web-safari": (products: ["safari"], driver: "safaridriver"),
        "web-chrome": (products: ["chrome", "google chrome"], driver: "chromedriver"),
        "web-firefox": (products: ["firefox", "mozilla firefox"], driver: "geckodriver"),
    ]

    /// Validates that a frozen `WebMatrixRequiredSpec` declares a complete, non-empty,
    /// duplicate-free 3-product × ≥2-scene A/B suite with verified non-empty A & B bundles
    /// and server-fixed distinct canonical `(product, driver)` pairs.
    public static func validateSpec(_ required: WebMatrixRequiredSpec) -> [String] {
        var errors: [String] = []

        if required.run.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("Required spec 'run' identifier must be non-empty.")
        }
        if required.fixture.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            errors.append("Required spec 'fixture' identifier must be non-empty.")
        }
        if required.viewportCSS.count != 2 || required.viewportCSS[0] <= 0 || required.viewportCSS[1] <= 0 {
            errors.append("Required spec 'viewportCSS' must specify two positive integers [width, height].")
        }
        if required.checks.isEmpty {
            errors.append("Required spec 'checks' must be non-empty.")
        } else {
            let trimmedChecks = required.checks.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if trimmedChecks.contains(where: \.isEmpty) {
                errors.append("Required spec 'checks' must not contain empty check names.")
            }
            if Set(trimmedChecks).count != trimmedChecks.count {
                errors.append("Required spec 'checks' must not contain duplicate check names.")
            }
        }

        if required.targets.isEmpty {
            errors.append("Required spec 'targets' must not be empty.")
        } else {
            let expectedKeys = Set(WebMatrixRequiredSpec.canonicalTargetOrder)
            if Set(required.targets.keys) != expectedKeys {
                errors.append("Required spec 'targets' must declare exactly the 3 canonical keys: \(WebMatrixRequiredSpec.canonicalTargetOrder.joined(separator: ", ")).")
            }
            var seenProducts: Set<String> = []
            var seenDrivers: Set<String> = []
            for canonical in WebMatrixRequiredSpec.canonicalTargetOrder {
                guard let spec = required.targets[canonical],
                      spec.count == 2
                else {
                    errors.append("Required spec 'targets' missing valid [product, driver] for '\(canonical)'.")
                    continue
                }
                let product = spec[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let driver = spec[1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard !product.isEmpty, !driver.isEmpty else {
                    errors.append("Required spec 'targets' missing valid [product, driver] for '\(canonical)'.")
                    continue
                }
                let normalizedProduct = product.lowercased()
                let normalizedDriver = driver.lowercased()
                if let canonicalSpec = canonicalTargetSpecs[canonical] {
                    if !canonicalSpec.products.contains(normalizedProduct) || normalizedDriver != canonicalSpec.driver {
                        errors.append(
                            "Required spec 'targets[\(canonical)]' must bind to canonical product/driver (\(canonicalSpec.products.sorted().joined(separator: "/")), \(canonicalSpec.driver)); got (\(product), \(driver))."
                        )
                    }
                }
                if !seenProducts.insert(normalizedProduct).inserted {
                    errors.append("Required spec 'targets' aliases duplicate browser product '\(product)'.")
                }
                if !seenDrivers.insert(normalizedDriver).inserted {
                    errors.append("Required spec 'targets' aliases duplicate WebDriver '\(driver)'.")
                }
                guard let versionSpec = required.versions[canonical],
                      versionSpec.count == 2,
                      !versionSpec[0].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !versionSpec[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else {
                    errors.append("Required spec 'versions' missing valid [browserVersion, driverVersion] for '\(canonical)'.")
                    continue
                }
            }
        }

        if required.scenes.isEmpty {
            errors.append("Required spec 'scenes' must not be empty.")
        } else {
            let trimmedScenes = required.scenes.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if trimmedScenes.contains(where: \.isEmpty) {
                errors.append("Required spec 'scenes' must not contain empty scene names.")
            }
            if Set(trimmedScenes).count != trimmedScenes.count {
                errors.append("Required spec 'scenes' contains duplicate scene declarations.")
            }
            if Set(trimmedScenes).count < 2 {
                errors.append("Required spec 'scenes' must declare at least 2 distinct scenes.")
            }
        }

        let keys = required.orderedKeys
        if keys.isEmpty || Set(keys).count != keys.count {
            errors.append("Required spec must produce distinct non-empty (target, scene) keys.")
        }

        for side in ["A", "B"] {
            let bundle = required.bundles[side]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if bundle.isEmpty {
                errors.append("Required spec 'bundles[\(side)]' must be present and non-empty.")
            }
        }

        return errors
    }

    public static func evaluate(
        required: WebMatrixRequiredSpec,
        rows: [WebMatrixObservationRow],
        jobOutcome: String = "known"
    ) -> WebMatrixEvaluationResult {
        let specErrors = validateSpec(required)
        if !specErrors.isEmpty {
            return WebMatrixEvaluationResult(
                run: required.run,
                requiredCount: 0,
                counts: WebMatrixCounts(pass: 0, fail: 0, incomplete: 0),
                rejected: rows.count,
                gapCount: 0,
                jobOutcome: jobOutcome,
                exitCode: 2,
                cells: [],
                specErrors: specErrors
            )
        }

        let keys = required.orderedKeys
        let keySet = Set(keys)
        let validSides: Set<String> = ["A", "B"]

        // 1. Count rejected undeclared rows (target/scene not in frozen set OR side not A/B).
        var rejected = 0
        var captureIdCounts: [String: Int] = [:]
        for row in rows {
            let key = WebMatrixCellKey(target: row.target, scene: row.scene)
            if !keySet.contains(key) || !validSides.contains(row.side) {
                rejected += 1
            } else if let cap = row.capture, !cap.isEmpty {
                captureIdCounts[cap, default: 0] += 1
            }
        }

        // 2. Evaluate each frozen (target, scene) cell against A and B.
        var passCount = 0
        var failCount = 0
        var incompleteCount = 0
        var gapCount = 0
        var reports: [WebMatrixCellReport] = []
        reports.reserveCapacity(keys.count)

        for key in keys {
            let a = observed(rows: rows, required: required, key: key, side: "A")
            let b = observed(rows: rows, required: required, key: key, side: "B")

            let aReused = a.flatMap(\.capture).map { (captureIdCounts[$0] ?? 0) != 1 } ?? false
            let bReused = b.flatMap(\.capture).map { (captureIdCounts[$0] ?? 0) != 1 } ?? false
            let reused = aReused || bReused

            let validA: Bool
            if let a {
                validA = required.checks.allSatisfy { a.checks[$0] == "passed" }
            } else {
                validA = false
            }

            let bResults: Set<String>
            let failedChecks: [String]
            if let b, !reused {
                bResults = Set(required.checks.map { b.checks[$0] ?? "" })
                failedChecks = required.checks.filter { b.checks[$0] == "failed" }
            } else {
                bResults = []
                failedChecks = []
            }

            // Preserve suspicious failures on duplicated B rows for diagnostics without picking a winner.
            let rawBRows = rows.filter { $0.target == key.target && $0.scene == key.scene && $0.side == "B" }
            let preservedDupFailures: [String]
            if rawBRows.count > 1 {
                preservedDupFailures = Array(Set(rawBRows.flatMap { row in
                    required.checks.filter { row.checks[$0] == "failed" }
                })).sorted()
            } else {
                preservedDupFailures = []
            }

            let gap = !validA || bResults.isEmpty || !bResults.isSubset(of: ["passed", "failed"])
            if gap { gapCount += 1 }

            let outcome: WebMatrixCellOutcome
            if bResults.contains("failed") {
                outcome = .fail
                failCount += 1
            } else if gap {
                outcome = .incomplete
                incompleteCount += 1
            } else {
                outcome = .pass
                passCount += 1
            }

            let regressionAttributed = (outcome == .fail) && validA
            let reason = diagnosticReason(
                outcome: outcome,
                validA: validA,
                hasB: b != nil,
                reused: reused,
                rawBRowCount: rawBRows.count,
                failedChecks: failedChecks,
                gap: gap
            )

            let targetSpec = required.targets[key.target]
            let versionSpec = required.versions[key.target]
            reports.append(WebMatrixCellReport(
                target: key.target,
                scene: key.scene,
                product: targetSpec?.first,
                driver: targetSpec?.dropFirst().first,
                expectedBrowserVersion: versionSpec?.first,
                expectedDriverVersion: versionSpec?.dropFirst().first,
                outcome: outcome,
                hasGap: gap,
                baselineValid: validA,
                regressionAttributed: regressionAttributed,
                captureReused: reused,
                failedChecks: failedChecks,
                preservedDuplicateFailures: preservedDupFailures,
                reason: reason
            ))
        }

        let pending = (jobOutcome != "known")
        let exitCode: Int32
        if rejected > 0 {
            exitCode = 2
        } else if pending {
            exitCode = 5
        } else if failCount > 0 {
            exitCode = 1
        } else if gapCount > 0 {
            exitCode = 3
        } else {
            exitCode = 0
        }

        return WebMatrixEvaluationResult(
            run: required.run,
            requiredCount: keys.count,
            counts: WebMatrixCounts(pass: passCount, fail: failCount, incomplete: incompleteCount),
            rejected: rejected,
            gapCount: gapCount,
            jobOutcome: jobOutcome,
            exitCode: exitCode,
            cells: reports
        )
    }

    private static func observed(
        rows: [WebMatrixObservationRow],
        required: WebMatrixRequiredSpec,
        key: WebMatrixCellKey,
        side: String
    ) -> WebMatrixObservationRow? {
        let found = rows.filter { $0.target == key.target && $0.scene == key.scene && $0.side == side }
        guard found.count == 1, let row = found.first else {
            return nil
        }
        guard row.run == required.run,
              row.fixture == required.fixture,
              row.viewportCSS == required.viewportCSS
        else {
            return nil
        }
        guard let targetSpec = required.targets[key.target], targetSpec.count == 2,
              let canonicalSpec = canonicalTargetSpecs[key.target],
              let rowProduct = row.product,
              let rowDriver = row.driver,
              rowProduct == targetSpec[0],
              rowDriver == targetSpec[1],
              canonicalSpec.products.contains(rowProduct.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()),
              rowDriver.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == canonicalSpec.driver
        else {
            return nil
        }
        guard let versionSpec = required.versions[key.target], versionSpec.count == 2,
              let obsVer = row.observedVersion, !obsVer.isEmpty,
              let drvVer = row.driverVersion, !drvVer.isEmpty,
              obsVer == versionSpec[0],
              drvVer == versionSpec[1]
        else {
            return nil
        }
        guard let expectedBundle = required.bundles[side]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !expectedBundle.isEmpty,
              let rowBundle = row.bundle?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rowBundle.isEmpty,
              rowBundle == expectedBundle
        else {
            return nil
        }
        guard let capture = row.capture, !capture.isEmpty else {
            return nil
        }
        guard row.freshCapture == true else {
            return nil
        }
        return row
    }

    private static func diagnosticReason(
        outcome: WebMatrixCellOutcome,
        validA: Bool,
        hasB: Bool,
        reused: Bool,
        rawBRowCount: Int,
        failedChecks: [String],
        gap: Bool
    ) -> String? {
        switch outcome {
        case .pass:
            return nil
        case .fail:
            let checksLabel = failedChecks.joined(separator: ", ")
            if !validA {
                return "Candidate B failed (\(checksLabel)); baseline A missing/invalid so regression is not attributed."
            }
            if gap {
                return "Candidate B failed (\(checksLabel)) with additional unknown/missing checks."
            }
            return "Candidate B failed (\(checksLabel))."
        case .incomplete:
            if reused {
                return "Reused capture ID detected across cells or A/B sides."
            }
            if rawBRowCount > 1 {
                return "Duplicate candidate B observations detected; cannot pick a winner."
            }
            if !hasB {
                return "Missing or invalid candidate B observation."
            }
            if !validA {
                return "Missing or invalid baseline A observation."
            }
            return "Incomplete or unknown check status."
        }
    }
}

// MARK: - Shared Image & Review Evidence Availability Policy (Blocker 2 + Med 2)

/// Single source of truth for PNG/image decodability and A/B evidence readability across
/// daemon artifact freezing, formal matrix evaluation, and Workbench card/summary/history/detail views.
public enum ReviewEvidenceAvailability {
    public struct CellEvidenceState: Equatable, Sendable {
        public let hasReadableBefore: Bool
        public let hasReadableAfter: Bool
        public let isFormallyPassed: Bool
        public let isIncomparable: Bool
        public let badgeLabel: String
        public let incomparableReason: String?

        public init(
            hasReadableBefore: Bool,
            hasReadableAfter: Bool,
            isFormallyPassed: Bool,
            isIncomparable: Bool,
            badgeLabel: String,
            incomparableReason: String?
        ) {
            self.hasReadableBefore = hasReadableBefore
            self.hasReadableAfter = hasReadableAfter
            self.isFormallyPassed = isFormallyPassed
            self.isIncomparable = isIncomparable
            self.badgeLabel = badgeLabel
            self.incomparableReason = incomparableReason
        }
    }

    static func matchesViewport(width: Int, height: Int, viewport: [Int], dpr: Double) -> Bool {
        viewport.count == 2 && viewport.allSatisfy { $0 > 0 } && dpr.isFinite && dpr > 0
            && (Double(viewport[0]) * dpr).rounded() == Double(width)
            && (Double(viewport[1]) * dpr).rounded() == Double(height)
    }

    /// Validates that raw bytes decode as a real PNG image with positive pixel dimensions.
    /// Rejects 8-byte PNG stubs, truncated files, JSON blobs, and non-PNG data.
    public static func validateDecodablePNG(_ data: Data) -> (width: Int, height: Int)? {
        guard data.count >= 24,
              data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        else {
            return nil
        }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0,
              image.height > 0
        else {
            return nil
        }
        return (image.width, image.height)
        #else
        return nil
        #endif
    }

    /// Returns `true` iff `path` is non-empty, readable on disk, and decodes via `ImageIO`
    /// as a valid image with positive pixel dimensions.
    public static func isReadableImage(at path: String?) -> Bool {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return false
        }
        let url = URL(fileURLWithPath: raw)
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            return false
        }
        #if canImport(ImageIO)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width > 0,
              image.height > 0
        else {
            return false
        }
        return true
        #else
        return false
        #endif
    }

    /// Shared cell evidence evaluator used by Workbench cards, summary, ledger history, and diff detail.
    /// Deleting or corrupting either Baseline (A) or Candidate (B) on disk immediately marks all surfaces INCOMPARABLE.
    public static func evaluateCell(
        passed: Bool,
        evidenceStatus: String?,
        incomparableReason: String?,
        beforeImagePath: String?,
        afterImagePath: String?
    ) -> CellEvidenceState {
        let hasBefore = isReadableImage(at: beforeImagePath)
        let hasAfter = isReadableImage(at: afterImagePath)
        let status = evidenceStatus?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let nonPassStatuses: Set<String> = ["observed", "skipped", "incomplete", "incomparable", "fail"]

        if let explicit = incomparableReason?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            let label: String
            switch status {
            case "observed": label = "Observed"
            case "skipped": label = "Skipped"
            case "incomplete": label = "Incomplete"
            default: label = "Incomparable"
            }
            return CellEvidenceState(
                hasReadableBefore: hasBefore,
                hasReadableAfter: hasAfter,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: label,
                incomparableReason: explicit
            )
        }

        if status == "observed" {
            return CellEvidenceState(
                hasReadableBefore: hasBefore,
                hasReadableAfter: hasAfter,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: "Observed",
                incomparableReason: "Capture-only (OBSERVED): no Baseline (A) for formal verification."
            )
        }

        if status == "skipped" {
            return CellEvidenceState(
                hasReadableBefore: hasBefore,
                hasReadableAfter: hasAfter,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: "Skipped",
                incomparableReason: "Cell was skipped during capture."
            )
        }

        if !hasBefore && !hasAfter {
            return CellEvidenceState(
                hasReadableBefore: false,
                hasReadableAfter: false,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: "Incomparable",
                incomparableReason: "Incomparable: Missing or unreadable Baseline (A) and Candidate (B) captures."
            )
        }
        if !hasBefore {
            return CellEvidenceState(
                hasReadableBefore: false,
                hasReadableAfter: hasAfter,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: "Incomparable",
                incomparableReason: "Incomparable: Missing or unreadable Baseline (A) capture — never borrowing Candidate (B) or recent live frame."
            )
        }
        if !hasAfter {
            return CellEvidenceState(
                hasReadableBefore: hasBefore,
                hasReadableAfter: false,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: "Incomparable",
                incomparableReason: "Incomparable: Missing or unreadable Candidate (B) capture — never borrowing Baseline (A) or recent live frame."
            )
        }

        if status == "incomplete" || status == "incomparable" {
            return CellEvidenceState(
                hasReadableBefore: true,
                hasReadableAfter: true,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: status == "incomplete" ? "Incomplete" : "Incomparable",
                incomparableReason: "Incomparable: Cell evidence is incomplete."
            )
        }

        if status == "fail" || !passed {
            return CellEvidenceState(
                hasReadableBefore: true,
                hasReadableAfter: true,
                isFormallyPassed: false,
                isIncomparable: false,
                badgeLabel: "Fail",
                incomparableReason: nil
            )
        }

        if nonPassStatuses.contains(status) {
            return CellEvidenceState(
                hasReadableBefore: true,
                hasReadableAfter: true,
                isFormallyPassed: false,
                isIncomparable: true,
                badgeLabel: "Incomparable",
                incomparableReason: "Incomparable: Cell status '\(status)' is not formally passed."
            )
        }

        return CellEvidenceState(
            hasReadableBefore: true,
            hasReadableAfter: true,
            isFormallyPassed: true,
            isIncomparable: false,
            badgeLabel: "Pass",
            incomparableReason: nil
        )
    }

    /// Shared summary & ledger history verdict calculation from live cell evidence states.
    public static func summarizeVerdict(
        states: [CellEvidenceState],
        evidenceStatuses: [String?],
        captureOnly: Bool
    ) -> (verdict: String, detail: String) {
        guard !states.isEmpty else {
            return ("INCOMPARABLE", "0 cells — empty matrix cannot pass")
        }
        if captureOnly {
            let observedCount = zip(states, evidenceStatuses).filter { state, rawStatus in
                rawStatus?.lowercased() == "observed" && state.hasReadableAfter
            }.count
            let skippedCount = states.count - observedCount
            let verdict = skippedCount == 0 ? "OBSERVED" : "INCOMPLETE"
            return (verdict, "\(observedCount)/\(states.count) cells observed (capture-only, unverified)")
        }
        let failCount = states.filter { !$0.isFormallyPassed && !$0.isIncomparable }.count
        let passCount = states.filter(\.isFormallyPassed).count
        let incompleteCount = states.count - failCount - passCount
        if failCount > 0 {
            return ("FAIL", "\(passCount)/\(states.count) passed, \(failCount) failed, \(incompleteCount) incomplete")
        }
        if incompleteCount > 0 {
            return ("INCOMPARABLE", "\(passCount)/\(states.count) passed, \(incompleteCount) incomparable/incomplete")
        }
        return ("PASS", "\(passCount)/\(states.count) cells formally verified")
    }
}
