import Foundation
#if FABER_RUST_CORE
import FaberRust
#endif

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
        let status = captureStatus?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let raw = verdict?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let skip = status == "SKIPPED"
        let observed = captureOnly || (status == "OBSERVED" && raw == nil && legacy == nil)
        let missing = missing.flatMap { $0.isEmpty ? nil : $0 }
        let reason = reason.flatMap { $0.isEmpty ? nil : $0 }
        let blocked = reason != nil || (raw != nil && raw != "PASS" && raw != "FAIL")
            || ["INCOMPLETE", "INCOMPARABLE", "ERROR", "FAILED"].contains(status ?? "")
        let fail = raw == "FAIL" || legacy == false
        let pass = raw == "PASS" || legacy == true
        let code: UInt8
        #if FABER_RUST_CORE
        code = faber_matrix_cell_v1(skip, missing != nil, observed, before, after, blocked, fail, pass)
        #else
        if skip { code = 4 }
        else if missing != nil { code = 0 }
        else if observed && after { code = 3 }
        else if observed || blocked || !before || !after { code = 0 }
        else if fail { code = 2 }
        else { code = pass ? 1 : 0 }
        #endif
        switch code {
        case 1: return Assessment(status: "pass", reason: nil)
        case 2: return Assessment(status: "fail", reason: nil)
        case 3: return Assessment(status: "observed", reason: reason ?? "Capture-only (OBSERVED): no Baseline (A) for formal verification.")
        case 4: return Assessment(status: "skipped", reason: missing ?? reason ?? "Cell was skipped during capture.")
        default:
            let detail: String
            if let explicit = missing ?? reason { detail = explicit }
            else if observed { detail = "Capture-only (OBSERVED): no Baseline (A) for formal verification." }
            else if !before && !after { detail = "Incomparable: Missing both Baseline (A) and Candidate (B) captures." }
            else if !before { detail = "Incomparable: Missing Baseline (A) capture." }
            else if !after { detail = "Incomparable: Missing Candidate (B) capture." }
            else { detail = "Incomparable: Missing formal verification verdict." }
            return Assessment(status: "incomparable", reason: detail)
        }
    }
}
