import FaberCore
import FaberProtocol
import Foundation
import ImageIO

typealias PNGReviewSession = ReviewSession<CGImage>

extension ReviewSession where Image == CGImage {
    convenience init(file: URL, daemon: any PNGReviewClient,
                     enableReview: Bool, canConnect: Bool = !WorkbenchMode.isAppStoreBuild) {
        self.init(file: file, daemon: daemon, enableReview: enableReview, canConnect: canConnect,
                  decode: { try await Self.decodePixels($0, revision: $1) })
    }

    @concurrent private static func decodePixels(_ data: Data, revision: ReviewRevision) async throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              image.width == revision.width, image.height == revision.height else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }
}
