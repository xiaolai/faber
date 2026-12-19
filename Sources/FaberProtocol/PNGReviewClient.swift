public protocol PNGReviewClient: Sendable {
    func review(_ request: ReviewRequest) async throws -> ReviewReceipt
}
