import Foundation
import FaberRust

extension ReviewEvidenceAvailability {
    package struct Assessment: Equatable {
        package let status: String
        package let reason: String?
        package var passed: Bool { status == "pass" }
    }

    /// Preserve legacy boolean receipts only when the formal field is absent.
    /// An unknown formal verdict, a skip or an explicit gap cannot become green.
    package static func assess(captureOnly: Bool, captureStatus: String?, verdict: String?, legacy: Bool?,
                               before: Bool, after: Bool, missing: String?, reason: String?) -> Assessment {
        let result = withMatrixText(captureStatus) { status in
            withMatrixText(verdict) { formal in
                faber_matrix_assess_v1(captureOnly, status, formal, verdict != nil,
                    legacy.map { $0 ? 1 : 2 } ?? 0, before, after,
                    missing?.isEmpty == false, reason?.isEmpty == false)
            }
        }
        let detail: String? = switch result.reason {
        case 0: nil
        case 1: missing
        case 2: reason
        case 3: observedText
        case 4: skippedText
        case 5: "Incomparable: Missing both Baseline (A) and Candidate (B) captures."
        case 6: "Incomparable: Missing Baseline (A) capture."
        case 7: "Incomparable: Missing Candidate (B) capture."
        default: "Incomparable: Missing formal verification verdict."
        }
        return Assessment(status: badge(result.status).lowercased(), reason: detail)
    }

    static func withMatrixText<T>(_ text: String?, _ action: (FaberMatrixText) -> T) -> T {
        Array((text ?? "").utf8).withUnsafeBufferPointer {
            action(FaberMatrixText(data: $0.baseAddress, len: $0.count))
        }
    }

    static let observedText = "Capture-only (OBSERVED): no Baseline (A) for formal verification."
    static let skippedText = "Cell was skipped during capture."

    static func badge(_ code: UInt8) -> String {
        switch code {
        case 1: "Pass"
        case 2: "Fail"
        case 3: "Observed"
        case 4: "Skipped"
        case 5: "Incomplete"
        default: "Incomparable"
        }
    }
}
