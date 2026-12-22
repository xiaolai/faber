#if DirectStudio
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

@Test @MainActor func runHistoryKeepsOriginalVerdictAndRechecksEvidence() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = dir.appendingPathComponent("a.png")
    let b = dir.appendingPathComponent("b.png")
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
    try png.write(to: a)
    try png.write(to: b)
    let cell = ReviewScenarioCell(id: "case", targetId: "web", platform: .web, screenId: "index",
                                  screenTitle: "Home", scenarioName: "initial", appearance: .light,
                                  beforeImagePath: a.path, afterImagePath: b.path, passed: true, ssim: 1)
    let entry = RunLedgerEntry(id: "run", timestamp: "", kind: "matrix.run", verdict: "PASS",
                               detail: "1 passed", evidenceCells: [cell])
    #expect(entry.currentSummary.verdict == "PASS")
    try FileManager.default.removeItem(at: a)
    #expect(entry.verdict == "PASS")
    #expect(entry.currentSummary.verdict == "INCOMPARABLE")
    #expect(ReviewStageView.evidenceState(for: cell).isIncomparable)
    try png.write(to: a)
    try Data("broken".utf8).write(to: b)
    #expect(entry.currentSummary.verdict == "INCOMPARABLE")
}
#endif
