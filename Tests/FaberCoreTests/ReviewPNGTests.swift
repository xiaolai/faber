import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Review PNG input")
struct ReviewPNGTests {
    private func sample() throws -> Data {
        let canvas = try #require(CGContext(data: nil, width: 80, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return try LayerNormalizer.pngData(from: #require(canvas.makeImage()))
    }

    @Test func stableFileAndInvalidReplacements() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent("Review.PNG")
        let bytes = try sample()
        var info = stat()
        try #require(lstat(root.path, &info) == 0)
        let identity = "\(info.st_dev):\(info.st_ino)"
        try bytes.write(to: file, options: .atomic)
        let first = try ReviewPNG.read(file, expectedParent: identity)
        #expect(first.width == 80 && first.height == 40)
        #expect(first.data == bytes)
        #expect(first.digest.count == 64)
        #expect(throws: ReviewPNG.Failure.unavailable) { try ReviewPNG.read(file, expectedParent: "other") }
        for bad in [Data("text".utf8), Data(bytes.dropLast()), Data(bytes.prefix(24)) + Data(bytes.suffix(12))] {
            try bad.write(to: file, options: .atomic)
            #expect(throws: ReviewPNG.Failure.invalid) { try ReviewPNG.read(file) }
        }
        try Data(count: ReviewPNG.byteLimit + 1).write(to: file)
        #expect(throws: ReviewPNG.Failure.tooLarge) { try ReviewPNG.read(file) }
        try bytes.write(to: file, options: .atomic)
        #expect(try ReviewPNG.read(file, expectedParent: identity).digest == first.digest)
        let link = root.appendingPathComponent("Alias.png")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: ReviewPNG.Failure.unavailable) { try ReviewPNG.read(link) }
        let folder = root.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: folder, withDestinationURL: root)
        #expect(throws: ReviewPNG.Failure.unavailable) { try ReviewPNG.read(folder.appendingPathComponent("Review.PNG")) }
    }
}
