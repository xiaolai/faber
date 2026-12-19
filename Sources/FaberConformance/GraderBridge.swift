import FaberRust
import FaberProtocol
import Foundation

// MARK: - Grader Receipt Models (conformance/grader.py)

/// Finding emitted by Layer 1/2/3 checks inside `conformance/grader.py`.
public struct GraderFinding: Codable, Equatable, Hashable, Sendable {
    public let layer: Int
    public let code: String
    public let severity: String
    public let message: String
    public let cellId: String?
    public let elementId: String?
    public let confidence: String?
    public let legacyAlias: String?

    enum CodingKeys: String, CodingKey {
        case layer
        case code
        case severity
        case message
        case cellId = "cell_id"
        case elementId = "element_id"
        case confidence
        case legacyAlias = "legacy_alias"
    }

    public init(
        layer: Int,
        code: String,
        severity: String,
        message: String,
        cellId: String? = nil,
        elementId: String? = nil,
        confidence: String? = nil,
        legacyAlias: String? = nil
    ) {
        self.layer = layer
        self.code = code
        self.severity = severity
        self.message = message
        self.cellId = cellId
        self.elementId = elementId
        self.confidence = confidence
        self.legacyAlias = legacyAlias
    }
}

/// Summary counters returned by `conformance/grader.py`.
public struct GraderSummary: Codable, Equatable, Hashable, Sendable {
    public let totalCells: Int
    public let passedCells: Int
    public let failedCells: Int
    public let reviewCells: Int
    public let findingCount: Int
    public let elementsInspected: Int?

    public init(
        totalCells: Int,
        passedCells: Int,
        failedCells: Int,
        reviewCells: Int,
        findingCount: Int,
        elementsInspected: Int? = nil
    ) {
        self.totalCells = totalCells
        self.passedCells = passedCells
        self.failedCells = failedCells
        self.reviewCells = reviewCells
        self.findingCount = findingCount
        self.elementsInspected = elementsInspected
    }
}

/// Contrast summary returned by `conformance/grader.py` (BUG-03: nil when unmeasured).
public struct GraderContrastReport: Codable, Equatable, Hashable, Sendable {
    public let minTextRatio: Double?
    public let minUIRatio: Double?
    public let contrastStatus: String?
    public let checkedColorPairs: Int?
    public let minApcaAbsLc: Double?
    public let flattenedPixelPairs: Int?
    public let unverifiableCount: Int?
    public let unverifiable: [JSONValue]?

    public init(
        minTextRatio: Double? = nil,
        minUIRatio: Double? = nil,
        contrastStatus: String? = nil,
        checkedColorPairs: Int? = nil,
        minApcaAbsLc: Double? = nil,
        flattenedPixelPairs: Int? = nil,
        unverifiableCount: Int? = nil,
        unverifiable: [JSONValue]? = nil
    ) {
        self.minTextRatio = minTextRatio
        self.minUIRatio = minUIRatio
        self.contrastStatus = contrastStatus
        self.checkedColorPairs = checkedColorPairs
        self.minApcaAbsLc = minApcaAbsLc
        self.flattenedPixelPairs = flattenedPixelPairs
        self.unverifiableCount = unverifiableCount
        self.unverifiable = unverifiable
    }
}

/// Structured Layer 1-3 grading receipt decoded from `conformance/grader.py --json`.
public struct GraderReceipt: Codable, Equatable, Hashable, Sendable {
    public let verdict: String
    public let platform: String?
    public let bundleDir: String?
    public let summary: GraderSummary?
    public let contrast: GraderContrastReport?
    public let minFrameEntropy: Double?
    public let findings: [GraderFinding]
    public let consistency: String?
    public let settle: String?
    public let reason: String?
    public let exitCodeHint: Int?

    private var classification: UInt8 {
        let upper = verdict.uppercased()
        return faber_grade_v1(upper == "PASS", upper == "FAIL", upper == "INFRA_ERROR")
    }

    public var passed: Bool { classification == 1 }
    public var failed: Bool { classification == 2 }

    public init(
        verdict: String,
        platform: String? = nil,
        bundleDir: String? = nil,
        summary: GraderSummary? = nil,
        contrast: GraderContrastReport? = nil,
        minFrameEntropy: Double? = nil,
        findings: [GraderFinding] = [],
        consistency: String? = nil,
        settle: String? = nil,
        reason: String? = nil,
        exitCodeHint: Int? = nil
    ) {
        self.verdict = verdict
        self.platform = platform
        self.bundleDir = bundleDir
        self.summary = summary
        self.contrast = contrast
        self.minFrameEntropy = minFrameEntropy
        self.findings = findings
        self.consistency = consistency
        self.settle = settle
        self.reason = reason
        self.exitCodeHint = exitCodeHint
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.verdict = try container.decode(String.self, forKey: .verdict)
        self.platform = try container.decodeIfPresent(String.self, forKey: .platform)
        self.bundleDir = try container.decodeIfPresent(String.self, forKey: .bundleDir)
        self.summary = try container.decodeIfPresent(GraderSummary.self, forKey: .summary)
        self.contrast = try container.decodeIfPresent(GraderContrastReport.self, forKey: .contrast)
        self.minFrameEntropy = try container.decodeIfPresent(Double.self, forKey: .minFrameEntropy)
        self.findings = try container.decodeIfPresent([GraderFinding].self, forKey: .findings) ?? []
        self.consistency = try container.decodeIfPresent(String.self, forKey: .consistency)
        self.settle = try container.decodeIfPresent(String.self, forKey: .settle)
        self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
        self.exitCodeHint = try container.decodeIfPresent(Int.self, forKey: .exitCodeHint)
    }
}

/// Swift bridge wrapping `conformance/grader.py` for EvidenceBundles, single live captures, and inspect observations.
public struct GraderBridge: Sendable {
    private let runner: ConformanceProcessRunner

    public init(
        conformanceDirectory: URL? = nil,
        pythonExecutable: String = "python3"
    ) {
        self.runner = ConformanceProcessRunner(
            conformanceDirectory: conformanceDirectory,
            pythonExecutable: pythonExecutable
        )
    }

    /// Grades an existing EvidenceBundle directory (`capture-manifest.json` / `receipt.json`).
    public func gradeBundle(
        at bundleDirectory: URL,
        baselineDirectory: URL? = nil,
        midYTolerancePt: Double = 1.0,
        minEntropy: Double = 0.5
    ) throws -> GraderReceipt {
        var args: [String] = [
            bundleDirectory.path,
            "--midy-tolerance", String(midYTolerancePt),
            "--min-entropy", String(minEntropy),
            "--json",
        ]
        if let baselineDirectory {
            args.append(contentsOf: ["--baseline", baselineDirectory.path])
        }

        let output = try runner.run(scriptName: "grader.py", arguments: args)
        guard !output.stdout.isEmpty else {
            throw ConformanceBridgeError.executionFailed(
                script: "grader.py",
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }
        do {
            return try JSONDecoder().decode(GraderReceipt.self, from: output.stdout)
        } catch {
            throw ConformanceBridgeError.invalidJSONOutput(
                script: "grader.py",
                detail: error.localizedDescription,
                rawOutput: output.stdoutString
            )
        }
    }

    /// Grades a `faber inspect` or raw geometry JSON payload directly via `--geometry-json`.
    public func gradeInspectObservation(
        inspectJSONURL: URL,
        imageURL: URL? = nil,
        platform: String? = nil,
        baselineImageURL: URL? = nil,
        midYTolerancePt: Double = 1.0,
        minEntropy: Double = 0.5
    ) throws -> GraderReceipt {
        var args: [String] = [
            "--geometry-json", inspectJSONURL.path,
            "--midy-tolerance", String(midYTolerancePt),
            "--min-entropy", String(minEntropy),
            "--json",
        ]
        if let imageURL {
            args.append(contentsOf: ["--image", imageURL.path])
        }
        if let platform, !platform.isEmpty {
            args.append(contentsOf: ["--platform", platform])
        }
        if let baselineImageURL {
            args.append(contentsOf: ["--baseline", baselineImageURL.path])
        }

        let output = try runner.run(scriptName: "grader.py", arguments: args)
        guard !output.stdout.isEmpty else {
            throw ConformanceBridgeError.executionFailed(
                script: "grader.py",
                exitCode: output.exitCode,
                stderr: output.stderrString,
                stdout: output.stdoutString
            )
        }
        do {
            return try JSONDecoder().decode(GraderReceipt.self, from: output.stdout)
        } catch {
            throw ConformanceBridgeError.invalidJSONOutput(
                script: "grader.py",
                detail: error.localizedDescription,
                rawOutput: output.stdoutString
            )
        }
    }

    /// Grades a single live-captured PNG (+ optional geometry JSON) by staging an ephemeral EvidenceBundle
    /// and running `conformance/grader.py --json`.
    public func gradeCapture(
        imageURL: URL,
        platform: String,
        cellId: String = "live-frame",
        geometryURL: URL? = nil,
        baselineDirectory: URL? = nil,
        minEntropy: Double = 0.5
    ) throws -> GraderReceipt {
        let fm = FileManager.default
        let tempBundle = fm.temporaryDirectory
            .appendingPathComponent("faber-grader-bundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempBundle) }

        try fm.createDirectory(at: tempBundle, withIntermediateDirectories: true)
        let stagedImageName = "\(cellId).png"
        let stagedImageURL = tempBundle.appendingPathComponent(stagedImageName, isDirectory: false)
        try fm.copyItem(at: imageURL, to: stagedImageURL)

        var cellDict: [String: Any] = [
            "id": cellId,
            "image": stagedImageName,
        ]
        if let geometryURL, fm.fileExists(atPath: geometryURL.path) {
            let stagedGeomName = "\(cellId).geometry.json"
            let stagedGeomURL = tempBundle.appendingPathComponent(stagedGeomName, isDirectory: false)
            try fm.copyItem(at: geometryURL, to: stagedGeomURL)
            cellDict["geometry"] = stagedGeomName
        }

        let manifest: [String: Any] = [
            "platform": platform,
            "cells": [cellDict],
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try manifestData.write(to: tempBundle.appendingPathComponent("capture-manifest.json"), options: .atomic)

        return try gradeBundle(
            at: tempBundle,
            baselineDirectory: baselineDirectory,
            minEntropy: minEntropy
        )
    }
}

extension GraderBridge {
    package static func computeContrastReport(for observation: InspectObservation) async -> GraderContrastReport {
        let stable = observation.settle == .stable
        let unstable = observation.consistency == .unstable
        let unmeasured = GraderContrastReport(minTextRatio: nil, minUIRatio: nil, contrastStatus: "UNMEASURED", checkedColorPairs: 0)
        guard faber_contrast_plan_v1(stable, unstable, false, false) == 1 else { return unmeasured }
        return await Task.detached(priority: .utility) {
            do {
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("faber-inspect-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: tempURL) }
                let encoded = try JSONEncoder().encode(observation)
                try encoded.write(to: tempURL)
                let imgPath = observation.frame.clean.image
                let imgURL = FileManager.default.fileExists(atPath: imgPath) ? URL(fileURLWithPath: imgPath) : nil
                let receipt = try GraderBridge().gradeInspectObservation(
                    inspectJSONURL: tempURL,
                    imageURL: imgURL,
                    platform: observation.platform.specPlatformID.rawValue
                )
                guard faber_contrast_plan_v1(stable, unstable, true, receipt.contrast != nil) == 2,
                      let report = receipt.contrast else { return unmeasured }
                return report
            } catch {
                return unmeasured
            }
        }.value
    }
}
