#if !FABER_APP_STORE
import CoreGraphics
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Review history pagination")
struct ReviewHistoryTests {
    @Test func historyPagesRecoverEarlyNotesAndEvents() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let daemon = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        let image = root.appendingPathComponent("screen.png")
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 128,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        try LayerNormalizer.pngData(from: #require(context.makeImage())).write(to: image, options: .atomic)

        func run(_ request: ReviewRequest) throws -> ReviewReceipt {
            try daemon.handle("review.run", JSONValue(encoding: request)).decode(ReviewReceipt.self)
        }

        let opened = try run(.init(op: .open, operationId: "open", path: image.path, following: false))
        let output = try #require(opened.outputId)
        let revision = try #require(opened.revisionId)
        let notes = (1...102).map { "Note \($0)" }
        for (index, note) in notes.enumerated() {
            let mark = try run(.init(op: .mark, operationId: "mark-\(index)", outputId: output,
                                     revisionId: revision, note: note))
            try #require(mark.ok)
            if index == 99 {
                let page = try run(.init(op: .get, outputId: output))
                #expect(page.issues.count == 100)
                #expect(page.nextOffset == 100)
                let older = try run(.init(op: .get, outputId: output, offset: 100))
                #expect(older.issues.isEmpty)
                #expect(older.events.map(\.sequence) == [1])
                #expect(older.nextOffset == nil)
            }
        }

        for operation in [ReviewOp.get, .context, .export] {
            let recent = try run(.init(op: operation, outputId: output))
            let nextOffset = try #require(recent.nextOffset)
            #expect(nextOffset == 100)
            let older = try run(.init(op: operation, outputId: output, offset: nextOffset))
            #expect(recent.ok && older.ok)
            #expect(recent.cursor == 103 && older.cursor == 103)
            #expect(recent.revisions.map(\.id) == [revision] && older.revisions.isEmpty)
            #expect(recent.issues.map(\.note) == Array(notes.suffix(100)))
            #expect(older.issues.map(\.note) == Array(notes.prefix(2)))
            #expect(recent.events.map(\.sequence) == Array(4...103))
            #expect(older.events.map(\.sequence) == [1, 2, 3])
            #expect(older.nextOffset == nil)
        }
    }
}
#endif
