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
            for column in receipt.columns where column.digest != nil {
                if faber_frame_reuse_v1(previous?.receipt.id == id,
                   previous?.receipt.columns.contains(where: {
                       $0.browser == column.browser && $0.digest == column.digest
                   }) == true, previous?.frames[column.browser] != nil),
                   let image = previous?.frames[column.browser] {
                    frames[column.browser] = image
                    continue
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
