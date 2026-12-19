import Foundation
#if FABER_RUST_CORE
import FaberRust
#endif
#if canImport(ImageIO)
import ImageIO
#endif

// MARK: - Shared Image & Review Evidence Availability Policy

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

    public static func matchesViewport(width: Int, height: Int, viewport: [Int], dpr: Double) -> Bool {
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
        let observed = zip(states, evidenceStatuses).filter { state, rawStatus in
            rawStatus?.lowercased() == "observed" && state.hasReadableAfter
        }.count
        let failCount = states.filter { !$0.isFormallyPassed && !$0.isIncomparable }.count
        let passCount = states.filter { $0.isFormallyPassed && !$0.isIncomparable
            && $0.hasReadableBefore && $0.hasReadableAfter }.count
        let incompleteCount = states.count - failCount - passCount
        let code: UInt8
        #if FABER_RUST_CORE
        code = faber_matrix_summary_v1(!states.isEmpty, captureOnly, observed == states.count,
                                       failCount > 0, passCount == states.count)
        #else
        if states.isEmpty { code = 0 }
        else if captureOnly { code = observed == states.count ? 3 : 4 }
        else if failCount > 0 { code = 2 }
        else { code = incompleteCount > 0 ? 0 : 1 }
        #endif
        if states.isEmpty { return ("INCOMPARABLE", "0 cells — empty matrix cannot pass") }
        if code == 3 || code == 4 {
            return (code == 3 ? "OBSERVED" : "INCOMPLETE", "\(observed)/\(states.count) cells observed (capture-only, unverified)")
        }
        if code == 2 {
            return ("FAIL", "\(passCount)/\(states.count) passed, \(failCount) failed, \(incompleteCount) incomplete")
        }
        if code != 1 {
            return ("INCOMPARABLE", "\(passCount)/\(states.count) passed, \(incompleteCount) incomparable/incomplete")
        }
        return ("PASS", "\(passCount)/\(states.count) cells formally verified")
    }
}
