import FaberConformance
import Foundation
import Testing

@Suite("HIG immunity bridge")
struct HIGImmunityBridgeTests {
    private static var conformanceDirURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("conformance")
    }

    @Test("brief card is at most 40 lines")
    func briefStaysWithinFortyLines() throws {
        let bridge = HIGImmunityBridge(conformanceDirectory: Self.conformanceDirURL)
        #if FABER_APP_STORE
        do {
            _ = try bridge.brief(platform: "macos", surfaces: "dock-icon,tray-icon")
            Issue.record("App Store build spawned a HIG script")
        } catch let error as ConformanceBridgeError {
            #expect(error.localizedDescription.contains("direct build"))
        }
        #else
        let stdout = try bridge.brief(platform: "macos", surfaces: "dock-icon,tray-icon")
        let card = try #require(JSONSerialization.jsonObject(with: Data(stdout.utf8)) as? [String: Any])
        let lineCount = try #require(card["lineCount"] as? Int)
        #expect(lineCount <= 40)
        #expect(card["ok"] as? Bool == true)

        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-bridge-assets-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let audit = try bridge.auditAssets(root: empty)
        #expect(audit.contains("ASSETS-NONE"))
        #endif
    }
}
