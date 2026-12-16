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

    enum CodingKeys: String, CodingKey {
        case layer
        case code
        case severity
        case message
        case cellId = "cell_id"
        case elementId = "element_id"
    }

    public init(
        layer: Int,
        code: String,
        severity: String,
        message: String,
        cellId: String? = nil,
        elementId: String? = nil
    ) {
        self.layer = layer
        self.code = code
        self.severity = severity
        self.message = message
        self.cellId = cellId
        self.elementId = elementId
    }
}

/// Summary counters returned by `conformance/grader.py`.
public struct GraderSummary: Codable, Equatable, Hashable, Sendable {
    public let totalCells: Int
    public let passedCells: Int
    public let failedCells: Int
    public let reviewCells: Int
    public let findingCount: Int
}

/// Contrast summary returned by `conformance/grader.py`.
public struct GraderContrastReport: Codable, Equatable, Hashable, Sendable {
    public let minTextRatio: Double
    public let minUIRatio: Double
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

    public var passed: Bool {
        verdict.uppercased() == "PASS"
    }

    public var failed: Bool {
        let upper = verdict.uppercased()
        return upper == "FAIL" || upper == "INFRA_ERROR"
    }

    public init(
        verdict: String,
        platform: String? = nil,
        bundleDir: String? = nil,
        summary: GraderSummary? = nil,
        contrast: GraderContrastReport? = nil,
        minFrameEntropy: Double? = nil,
        findings: [GraderFinding] = []
    ) {
        self.verdict = verdict
        self.platform = platform
        self.bundleDir = bundleDir
        self.summary = summary
        self.contrast = contrast
        self.minFrameEntropy = minFrameEntropy
        self.findings = findings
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
    }
}

/// Swift bridge wrapping `conformance/grader.py` for EvidenceBundles and single live captures.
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
