import Foundation
import FaberRust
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
        guard viewport.count == 2 else { return false }
        return faber_evidence_viewport_v1(Int64(width), Int64(height), Int64(viewport[0]), Int64(viewport[1]), dpr)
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
        let explicit = incomparableReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let result = withMatrixText(evidenceStatus) {
            faber_matrix_display_v1($0, passed, explicit?.isEmpty == false, hasBefore, hasAfter)
        }
        let detail: String? = switch result.reason {
        case 0: nil
        case 2: explicit
        case 3: observedText
        case 4: skippedText
        case 5: "Incomparable: Missing or unreadable Baseline (A) and Candidate (B) captures."
        case 6: "Incomparable: Missing or unreadable Baseline (A) capture — never borrowing Candidate (B) or recent live frame."
        case 7: "Incomparable: Missing or unreadable Candidate (B) capture — never borrowing Baseline (A) or recent live frame."
        default: "Incomparable: Cell evidence is incomplete."
        }
        return CellEvidenceState(hasReadableBefore: hasBefore, hasReadableAfter: hasAfter,
            isFormallyPassed: result.status == 1, isIncomparable: result.reason != 0,
            badgeLabel: badge(result.status), incomparableReason: detail)
    }

    /// Shared summary & ledger history verdict calculation from live cell evidence states.
    public static func summarizeVerdict(
        states: [CellEvidenceState],
        evidenceStatuses: [String?],
        captureOnly: Bool
    ) -> (verdict: String, detail: String) {
        var counts = FaberMatrixCounts()
        for (i, state) in states.enumerated() {
            counts = withMatrixText(evidenceStatuses.indices.contains(i) ? evidenceStatuses[i] : nil) {
                faber_matrix_count_v1(counts, $0, state.isFormallyPassed, state.isIncomparable,
                    state.hasReadableBefore, state.hasReadableAfter, captureOnly)
            }
        }
        let code = counts.verdict
        let (passCount, failCount) = (counts.passed, counts.failed)
        let (observed, incompleteCount) = (counts.observed, counts.incomplete)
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
