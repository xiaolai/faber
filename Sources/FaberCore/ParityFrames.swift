import CoreGraphics
import FaberProtocol
import FaberRust
import Foundation

package enum ParityFrames {
    package typealias Cache = (receipt: ParityReceipt, frames: [ParityBrowser: CGImage])

    /// A frame request made directly from the CLI may have no prior column.
    /// Board loads always provide the digest from their original receipt.
    package static func validated(_ reply: ParityReceipt, for request: ParityRequest,
                                  expectedDigest: String? = nil) -> CGImage? {
        guard request.op == .frame, let id = request.id, let revision = request.revision,
              let data = reply.data, let decoded = try? ReviewPNG.decodeImage(data) else { return nil }
        let matches = expectedDigest.map { $0 == decoded.png.digest } ?? true
        return faber_parity_frame_v1(reply.ok, reply.id == id, reply.revision == revision,
                                      !data.isEmpty, matches) ? decoded.image : nil
    }

    package static func load(_ receipt: ParityReceipt, reusing previous: Cache?,
                             send: @escaping @Sendable (ParityRequest) async throws -> ParityReceipt)
        async -> [ParityBrowser: CGImage] {
        guard let id = receipt.id, let revision = receipt.revision else { return [:] }
        var frames: [ParityBrowser: CGImage] = [:]
        return await withTaskGroup(of: (ParityBrowser, CGImage?).self) { group in
            for column in receipt.columns {
                let matches = previous?.receipt.columns.contains {
                    $0.browser == column.browser && $0.digest == column.digest
                } ?? false
                let cached = previous?.frames[column.browser]
                let reuse = faber_frame_reuse_v1(previous?.receipt.id == id, matches, cached != nil)
                switch faber_history_fetch_v1(receipt.id != nil, receipt.revision != nil,
                                              column.digest != nil, reuse, cached != nil) {
                case 2:
                    frames[column.browser] = cached
                    continue
                case 1: break
                default: continue
                }
                let browser = column.browser
                group.addTask {
                    let request = ParityRequest(op: .frame, id: id, browser: browser, revision: revision)
                    guard let reply = try? await send(request) else { return (browser, nil) }
                    return (browser, validated(reply, for: request, expectedDigest: column.digest))
                }
            }
            for await (browser, image) in group { frames[browser] = image }
            return frames
        }
    }
}
