import CoreGraphics
import Darwin
import FaberConformance
import FaberDaemonCore
import FaberProtocol
import FaberRust
import Foundation
import ImageIO

/// Empirical real-evaluator app/contract defect injections (5/5 MUST yield `.fail`).
extension SmokeFaultMatrix {
    static func patternedPNG(width: Int = 400, height: Int = 300) -> Data {
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return samplePNG
        }
        for band in 0..<10 {
            let shade = CGFloat(band) / 10.0
            ctx.setFillColor(CGColor(red: shade, green: 0.25 + shade * 0.6, blue: 1.0 - shade * 0.7, alpha: 1))
            ctx.fill(CGRect(x: 0, y: band * (height / 10), width: width, height: height / 10))
        }
        ctx.setFillColor(CGColor(red: 0.08, green: 0.11, blue: 0.16, alpha: 1))
        ctx.fill(CGRect(x: 20, y: 20, width: 120, height: 32))
        ctx.setFillColor(CGColor(red: 0.96, green: 0.97, blue: 0.99, alpha: 1))
        ctx.fill(CGRect(x: 180, y: 60, width: 160, height: 90))
        guard let image = ctx.makeImage() else { return samplePNG }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else {
            return samplePNG
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return samplePNG }
        return out as Data
    }

    static func runGraderInspect(
        tag: String,
        payload: [String: Any]
    ) throws -> GraderReceipt {
        let dir = try makeTempDir(tag)
        defer { try? FileManager.default.removeItem(at: dir) }
        let jsonURL = dir.appendingPathComponent("inspect.json")
        let imgURL = dir.appendingPathComponent("frame.png")
        let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        try jsonData.write(to: jsonURL)
        try patternedPNG().write(to: imgURL)
        return try GraderBridge().gradeInspectObservation(
            inspectJSONURL: jsonURL,
            imageURL: imgURL,
            platform: payload["platform"] as? String ?? "macos"
        )
    }

    static func empiricalResult(
        index: Int,
        id: String,
        name: String,
        category: String,
        expected: SmokeVerdict,
        observed: SmokeVerdict,
        evaluator: String,
        errorCode: String?,
        detail: String
    ) -> EmpiricalCaseResult {
        let requiredCode = EmpiricalFaultGate.requiredErrorCodes[id]
        let matched = observed == expected && (requiredCode.map { errorCode == $0 } ?? true)
        return EmpiricalCaseResult(
            index: index,
            id: id,
            name: name,
            category: category,
            expectedVerdict: expected,
            verdict: observed,
            ok: matched,
            expectedFailureObserved: matched,
            evaluator: evaluator,
            errorCode: errorCode,
            detail: detail
        )
    }

    static func empFail01LayoutOverlapClip() -> EmpiricalCaseResult {
        let payload: [String: Any] = [
            "platform": "macos",
            "snapshot": "emp-fail-01",
            "viewport": ["x": 0, "y": 0, "width": 400, "height": 300],
            "nodes": [
                [
                    "id": "toolbar",
                    "role": "group",
                    "rect": ["x": 0, "y": 0, "width": 400, "height": 64],
                    "visible": true,
                ],
                [
                    "id": "btn-save",
                    "role": "button",
                    "parentRef": "toolbar",
                    "rowGroup": "toolbar",
                    "interactive": true,
                    "enabled": true,
                    "name": "Save",
                    "fgColor": "#111111",
                    "bgColor": "#FFFFFF",
                    "rect": ["x": 20, "y": 16, "width": 120, "height": 32],
                ],
                [
                    "id": "btn-cancel",
                    "role": "button",
                    "parentRef": "toolbar",
                    "rowGroup": "toolbar",
                    "interactive": true,
                    "enabled": true,
                    "name": "Cancel",
                    "fgColor": "#111111",
                    "bgColor": "#FFFFFF",
                    "rect": ["x": 80, "y": 16, "width": 120, "height": 32],
                ],
                [
                    "id": "btn-clipped",
                    "role": "button",
                    "interactive": true,
                    "enabled": true,
                    "name": "Overflow",
                    "fgColor": "#111111",
                    "bgColor": "#FFFFFF",
                    "rect": ["x": 360, "y": 96, "width": 100, "height": 32],
                ],
            ],
        ]
        do {
            let receipt = try runGraderInspect(tag: "emp-f01", payload: payload)
            let codes = Set(receipt.findings.map(\.code))
            let hasOverlap = codes.contains("layout.sibling-overlap")
            let hasClip = codes.contains("layout.clip")
            let observed: SmokeVerdict
            if receipt.verdict.uppercased() == "PASS" {
                observed = .pass
            } else if receipt.failed && hasOverlap && hasClip {
                observed = .fail
            } else {
                observed = .inconclusive
            }
            return empiricalResult(
                index: 1,
                id: "emp_fail_01_layout_overlap_clip",
                name: "Injected layout sibling overlap and viewport clipping defect",
                category: "app_contract_defect",
                expected: .fail,
                observed: observed,
                evaluator: "conformance/grader.py",
                errorCode: hasOverlap && hasClip ? "layout.sibling-overlap,layout.clip" : codes.sorted().first,
                detail: "graderVerdict=\(receipt.verdict) findings=\(codes.sorted().joined(separator: ","))"
            )
        } catch {
            return empiricalResult(
                index: 1,
                id: "emp_fail_01_layout_overlap_clip",
                name: "Injected layout sibling overlap and viewport clipping defect",
                category: "app_contract_defect",
                expected: .fail,
                observed: .inconclusive,
                evaluator: "conformance/grader.py",
                errorCode: "GRADER_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empFail02InsufficientContrast() -> EmpiricalCaseResult {
        let payload: [String: Any] = [
            "platform": "macos",
            "snapshot": "emp-fail-02",
            "viewport": ["x": 0, "y": 0, "width": 400, "height": 300],
            "nodes": [
                [
                    "id": "lbl-low-contrast",
                    "role": "text",
                    "text": "Muted body copy",
                    "name": "Muted body copy",
                    "fgColor": "#999999",
                    "bgColor": "#FFFFFF",
                    "isLargeText": false,
                    "fontSizePt": 13,
                    "rect": ["x": 20, "y": 24, "width": 200, "height": 32],
                ],
            ],
        ]
        do {
            let receipt = try runGraderInspect(tag: "emp-f02", payload: payload)
            let codes = Set(receipt.findings.map(\.code))
            let hasContrastFail = codes.contains("contrast.wcag-aa.text") || codes.contains("contrast.wcag-aa.ui")
            let observed: SmokeVerdict
            if receipt.verdict.uppercased() == "PASS" {
                observed = .pass
            } else if receipt.failed && hasContrastFail {
                observed = .fail
            } else {
                observed = .inconclusive
            }
            let ratioText = receipt.contrast?.minTextRatio.map { String(format: "%.2f", $0) } ?? "nil"
            return empiricalResult(
                index: 2,
                id: "emp_fail_02_insufficient_contrast",
                name: "Injected insufficient WCAG 2.2 AA text contrast defect",
                category: "app_contract_defect",
                expected: .fail,
                observed: observed,
                evaluator: "conformance/grader.py",
                errorCode: hasContrastFail ? "contrast.wcag-aa.text" : codes.sorted().first,
                detail: "graderVerdict=\(receipt.verdict) minTextRatio=\(ratioText) findings=\(codes.sorted().joined(separator: ","))"
            )
        } catch {
            return empiricalResult(
                index: 2,
                id: "emp_fail_02_insufficient_contrast",
                name: "Injected insufficient WCAG 2.2 AA text contrast defect",
                category: "app_contract_defect",
                expected: .fail,
                observed: .inconclusive,
                evaluator: "conformance/grader.py",
                errorCode: "GRADER_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empFail03UndersizedHitTarget() -> EmpiricalCaseResult {
        let payload: [String: Any] = [
            "platform": "macos",
            "snapshot": "emp-fail-03",
            "viewport": ["x": 0, "y": 0, "width": 400, "height": 300],
            "nodes": [
                [
                    "id": "btn-tiny",
                    "role": "button",
                    "interactive": true,
                    "enabled": true,
                    "name": "Close",
                    "fgColor": "#111111",
                    "bgColor": "#FFFFFF",
                    "rect": ["x": 20, "y": 24, "width": 12, "height": 12],
                    "hitRect": ["x": 20, "y": 24, "width": 12, "height": 12],
                ],
            ],
        ]
        do {
            let receipt = try runGraderInspect(tag: "emp-f03", payload: payload)
            let codes = Set(receipt.findings.map(\.code))
            let hitCode = codes.sorted().first { $0.hasSuffix(".target.hit-area") }
            let observed: SmokeVerdict
            if receipt.verdict.uppercased() == "PASS" {
                observed = .pass
            } else if receipt.failed && hitCode != nil {
                observed = .fail
            } else {
                observed = .inconclusive
            }
            return empiricalResult(
                index: 3,
                id: "emp_fail_03_undersized_hit_target",
                name: "Injected undersized 12x12 (<16x16) interactive hit target defect",
                category: "app_contract_defect",
                expected: .fail,
                observed: observed,
                evaluator: "conformance/grader.py",
                errorCode: hitCode ?? codes.sorted().first,
                detail: "graderVerdict=\(receipt.verdict) size=12x12 findings=\(codes.sorted().joined(separator: ","))"
            )
        } catch {
            return empiricalResult(
                index: 3,
                id: "emp_fail_03_undersized_hit_target",
                name: "Injected undersized 12x12 (<16x16) interactive hit target defect",
                category: "app_contract_defect",
                expected: .fail,
                observed: .inconclusive,
                evaluator: "conformance/grader.py",
                errorCode: "GRADER_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empFail04BundleDigestDrift() -> EmpiricalCaseResult {
        do {
            let dir = try makeTempDir("emp-f04")
            defer { try? FileManager.default.removeItem(at: dir) }
            let store = ArtifactStore(root: dir.appendingPathComponent("artifacts/sha256", isDirectory: true))
            let original = Data(#"{"contract":"faber.bundle.v1","version":1}"#.utf8)
            let digest = try store.put(original)
            guard (try store.read(digest)) == original else {
                return empiricalResult(
                    index: 4,
                    id: "emp_fail_04_bundle_digest_drift",
                    name: "Injected contract/bundle SHA-256 digest drift (tampered blob)",
                    category: "app_contract_defect",
                    expected: .fail,
                    observed: .inconclusive,
                    evaluator: "ArtifactStore.read",
                    errorCode: "CONTROL_READ_FAILED",
                    detail: "pre-tamper control read did not match original bytes"
                )
            }
            let objectURL = try store.url(for: digest)
            guard Darwin.chmod(objectURL.path, 0o600) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES)
            }
            var tampered = original
            tampered[tampered.count - 2] = UInt8(ascii: "2")
            try tampered.write(to: objectURL)

            do {
                _ = try store.read(digest)
                return empiricalResult(
                    index: 4,
                    id: "emp_fail_04_bundle_digest_drift",
                    name: "Injected contract/bundle SHA-256 digest drift (tampered blob)",
                    category: "app_contract_defect",
                    expected: .fail,
                    observed: .pass,
                    evaluator: "ArtifactStore.read",
                    errorCode: "DIGEST_DRIFT_MISSED",
                    detail: "tampered artifact passed digest verification"
                )
            } catch ArtifactStore.Failure.corruptObject {
                return empiricalResult(
                    index: 4,
                    id: "emp_fail_04_bundle_digest_drift",
                    name: "Injected contract/bundle SHA-256 digest drift (tampered blob)",
                    category: "app_contract_defect",
                    expected: .fail,
                    observed: .fail,
                    evaluator: "ArtifactStore.read",
                    errorCode: "CONTRACT_DIGEST_DRIFT",
                    detail: "control=verified tampered=rejected(corruptObject) digestPrefix=\(digest.prefix(12))"
                )
            }
        } catch {
            return empiricalResult(
                index: 4,
                id: "emp_fail_04_bundle_digest_drift",
                name: "Injected contract/bundle SHA-256 digest drift (tampered blob)",
                category: "app_contract_defect",
                expected: .fail,
                observed: .inconclusive,
                evaluator: "ArtifactStore.read",
                errorCode: "DIGEST_TEST_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empFail05SilentMutationAttempt() -> EmpiricalCaseResult {
        do {
            let dir = try makeTempDir("emp-f05")
            defer { try? FileManager.default.removeItem(at: dir) }
            let docURL = dir.appendingPathComponent("contract.md")
            let original = Data("# Canonical\nImmutable source body.\n".utf8)
            try original.write(to: docURL)

            let store = ArtifactStore(root: dir.appendingPathComponent("artifacts/sha256", isDirectory: true))
            let baseDigest = try store.put(original)
            let ledger = try SQLiteLedger(url: dir.appendingPathComponent("review.db"), readOnly: false)
            let registry = BladeRegistry(
                repoRoot: BladeRegistry.detectBuiltInRepoRoot(),
                trustStoreURL: dir.appendingPathComponent("trusted-blades.json")
            )
            let engine = ReviewV2Engine(ledger: ledger, artifacts: store, registry: registry)
            let receipt = engine.run(ReviewV2Request(
                op: .patch,
                bladeId: "faber.doc-v1",
                path: docURL.path,
                dryRun: false,
                confirm: false,
                baseDigest: baseDigest
            ))
            let sourceUnchanged = (try? Data(contentsOf: docURL)) == original
            let directWriteRoute = faber_review_v2_patch_route(4, 1, 1, 0, 1, 1, 1)

            let observed: SmokeVerdict
            if receipt.ok || !sourceUnchanged {
                observed = .pass
            } else if receipt.code == "invalidRequest"
                && receipt.message.contains("confirm: true")
                && directWriteRoute == 1 {
                observed = .fail
            } else {
                observed = .inconclusive
            }
            return empiricalResult(
                index: 5,
                id: "emp_fail_05_silent_mutation_attempt",
                name: "Injected silent-mutation patch attempt (INV_ZERO_SILENT_MUTATION)",
                category: "app_contract_defect",
                expected: .fail,
                observed: observed,
                evaluator: "ReviewV2Engine.runPatch+faber_review_v2_patch_route",
                errorCode: observed == .fail ? "INV_ZERO_SILENT_MUTATION" : receipt.code,
                detail: "receiptOK=\(receipt.ok) code=\(receipt.code) sourceUnchanged=\(sourceUnchanged) directWriteRoute=\(directWriteRoute)"
            )
        } catch {
            return empiricalResult(
                index: 5,
                id: "emp_fail_05_silent_mutation_attempt",
                name: "Injected silent-mutation patch attempt (INV_ZERO_SILENT_MUTATION)",
                category: "app_contract_defect",
                expected: .fail,
                observed: .inconclusive,
                evaluator: "ReviewV2Engine.runPatch+faber_review_v2_patch_route",
                errorCode: "SILENT_MUTATION_ERROR",
                detail: error.localizedDescription
            )
        }
    }
}
