import FaberProtocol
import Foundation
import Testing

@Suite("Review v1")
struct ReviewContractTests {
    @Test func closedRequestsAndStableReceipts() throws {
        let invalid = [
            #"{"op":"open","operationId":"o","path":"relative.png"}"#,
            #"{"op":"open","path":"/one.png"}"#,
            #"{"op":"list","after":0}"#,
            #"{"op":"get","outputId":null}"#,
            #"{"op":"get","outputId":"out","secret":true}"#,
            #"{"op":"mark","outputId":"o","revisionId":"r","operationId":"k","note":"look","x":1}"#,
            #"{"op":"mark","outputId":"o","revisionId":"r","operationId":"k","note":" ","x":1,"y":0}"#,
            #"{"op":"deliver","outputId":"o","issueId":"i","operationId":"k","agent":"a","generation":1,"digest":"bad"}"#,
            #"{"op":"events","outputId":"o","after":-1}"#,
            #"{"op":"claim","outputId":"o","issueId":"i","operationId":"k","agent":"a","generation":1}"#,
            #"{"op":"accept","outputId":"o","operationId":"k"}"#
        ]
        for json in invalid {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(ReviewRequest.self, from: Data(json.utf8)) }
        }
        let mark = ReviewRequest(op: .mark, operationId: "k", outputId: "o", revisionId: "r",
                                 note: "  稍微往上移。\n保留边距。", x: 0, y: 1, zoom: 8)
        #expect(try JSONDecoder().decode(ReviewRequest.self, from: JSONEncoder().encode(mark)) == mark)
        let receipt = ReviewReceipt.descriptionReceipt
        #expect(receipt.operations == ReviewOp.allCases)
        #expect(try JSONDecoder().decode(ReviewReceipt.self, from: JSONEncoder().encode(receipt)) == receipt)
        #expect(["invalidRequest", "gap", "conflict", "denied"].map { ReviewReceipt.failure($0, "").exitCode } == [2, 3, 4, 5])
    }
}
