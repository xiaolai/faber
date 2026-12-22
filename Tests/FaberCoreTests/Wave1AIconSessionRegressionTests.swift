import Foundation
import Testing
@testable import FaberCore
@testable import FaberPluginIconStudio

@Suite("Wave 1A IconSession & IconWorkspace P1 Regressions")
struct Wave1AIconSessionRegressionTests {
    @Test("Defect 8: Dangling parent directory symlink fails closed in IconSession.liveDocument")
    func danglingParentSymlinkFailsClosed() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let missingTarget = base.appendingPathComponent("does-not-exist")
        let danglingParent = base.appendingPathComponent("dangling-parent")
        try FileManager.default.createSymbolicLink(at: danglingParent, withDestinationURL: missingTarget)
        let sessionDir = danglingParent.appendingPathComponent("studio-session")

        #expect(throws: SafeFileIOError.self) {
            _ = try IconSession.liveDocument(from: sessionDir)
        }
    }

    @MainActor
    @Test("Defect 8: Broken standalone launch preserves isStandaloneIconMode and recover() clears sessionIssue")
    func brokenStandaloneLaunchAndRecoverClearSessionIssue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let liveDir = root.appendingPathComponent("live")
        let recoveryDir = root.appendingPathComponent("recovery")
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try Data("not-json".utf8).write(to: liveDir.appendingPathComponent("faber.json"))

        let workspace = IconWorkspace(project: IconProject(name: "Init"), assets: [:], neutral: .crispWhiteBase)
        #expect(workspace.resumeStandalone(from: liveDir))
        #expect(workspace.isStandaloneIconMode)
        #expect(workspace.sessionIssue != nil)
        #expect(workspace.project.foregroundLayers.isEmpty)

        let valid = IconProject(name: "Recovered")
        try IconSession.save(project: valid, assets: [:], hidden: [], recovery: true, exporting: false, to: recoveryDir)
        let recovered = try workspace.recover(from: recoveryDir, allowSamePID: true)
        #expect(recovered)
        #expect(workspace.sessionIssue == nil)
        #expect(workspace.project.name == "Recovered")
    }
}
