import FaberProtocol
import FaberRust
import Foundation

enum LiveWorkflow {
    enum Phase: UInt8 {
        case start, navigate, act, capture, verify, complete
        func next(success: Bool, first: Bool = false) -> Phase? {
            let result = faber_live_step_v1(rawValue, success, first)
            return result == 0 ? nil : Phase(rawValue: result)
        }
    }

    static func accepted(_ receipt: LiveCaptureReceipt, on platform: LivePlatform, at output: URL) -> Bool {
        let actual = URL(fileURLWithPath: receipt.outputPath).standardizedFileURL
        let identity = receipt.platform == platform && actual.resolvingSymlinksInPath() == output.resolvingSymlinksInPath()
        let data = identity ? try? Data(contentsOf: output, options: .mappedIfSafe) : nil
        let readable = data.map { $0.count == receipt.bytes && ReviewEvidenceAvailability.validateDecodablePNG($0) != nil }
        return faber_live_frame_v1(receipt.ok, UInt64(clamping: receipt.bytes), readable == true,
                                   identity, receipt.visualGrade?.failed != true)
    }

    struct Expression {
        let key: String
        let op: String
        let code: UInt8
        let rhs: String
        let visual: Bool
        let accessibility: Bool

        init?(_ expression: String) {
            let parts = expression.utf8CString.withUnsafeBufferPointer { buffer in
                faber_live_expression_v1(UnsafeRawPointer(buffer.baseAddress!).assumingMemoryBound(to: UInt8.self),
                                         buffer.count - 1)
            }
            guard parts.op != 0 else { return nil }
            let bytes = expression.utf8
            key = String(decoding: bytes.prefix(parts.start), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            op = String(decoding: bytes.dropFirst(parts.start).prefix(parts.length), as: UTF8.self)
                .trimmingCharacters(in: .whitespaces)
            code = parts.op
            rhs = String(decoding: bytes.dropFirst(parts.start + parts.length), as: UTF8.self)
            visual = parts.visual != 0
            accessibility = parts.accessibility != 0
        }
    }
}
