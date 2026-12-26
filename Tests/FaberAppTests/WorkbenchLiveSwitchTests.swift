import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("Live Workbench switching & seq/review guards")
@MainActor
struct WorkbenchLiveSwitchTests {
    private func makeRepo(id: String, name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-switch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let yaml = """
        version: 1
        project:
          id: \(id)
          name: \(name)
        targets:
          web:
            platform: web
            app: http://127.0.0.1:3000
        """
        try Data(yaml.utf8).write(to: dir.appendingPathComponent("faber.yaml"))
        return dir
    }

    @Test("Test #10: Stale seq ignored, self ack ignored, busy PNG review deferred safely, idle seq applies")
    func switchOrderingAndBusyReviewGuard() throws {
        let (suite, defaults) = FaberDesignFixtureLaunchConfig.makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }

        let stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-state-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stateDir) }
        let stateURL = stateDir.appendingPathComponent("workbench-state.json")

        let repoA = try makeRepo(id: "proj-a", name: "Alpha")
        let repoB = try makeRepo(id: "proj-b", name: "Beta")
        defer {
            try? FileManager.default.removeItem(at: repoA)
            try? FileManager.default.removeItem(at: repoB)
        }

        let vm = WorkbenchViewModel(userDefaults: defaults, workbenchStateURL: stateURL, allowTempManifests: true)

        // seq=2 valid applies (4)
        let r2 = try WorkbenchStateStore.publish(
            manifestPath: repoA.appendingPathComponent("faber.yaml").path,
            workspace: "workbench",
            lens: "icon",
            source: "cli",
            projectId: "proj-a",
            projectName: "Alpha",
            to: stateURL
        )
        let r2b = try WorkbenchStateStore.publish(
            manifestPath: repoA.appendingPathComponent("faber.yaml").path,
            workspace: "workbench",
            lens: "icon",
            source: "cli",
            projectId: "proj-a",
            projectName: "Alpha",
            to: stateURL
        )
        #expect(r2.seq == 1 && r2b.seq == 2)
        #expect(vm.evaluateExternalSwitch(r2b) == 4)
        vm.markSwitchApplied(seq: r2b.seq)

        // Replay seq=1 is stale (0)
        #expect(vm.evaluateExternalSwitch(r2) == 0)

        // Self-origin seq=3 returns IGNORE_SELF_ACK (1)
        let localRec = try vm.recordLocalProjectOpen(
            manifestURL: repoA.appendingPathComponent("faber.yaml"),
            workspace: .workbench,
            lens: .focus
        )
        #expect(localRec.seq == 3)
        #expect(vm.evaluateExternalSwitch(localRec) == 1)
        vm.markSelfAck(seq: localRec.seq)

        // Invalid manifest seq=4 returns REJECT_INVALID_MANIFEST (2)
        let invalid = WorkbenchStateRecord(
            seq: 4,
            manifestPath: repoA.appendingPathComponent("does-not-exist.yaml").path,
            source: "cli",
            requestId: UUID().uuidString
        )
        #expect(vm.evaluateExternalSwitch(invalid) == 2)

        // Valid seq=5 while PNG review is busy returns DEFER_BUSY_REVIEW (3)
        let busyPNG = stateDir.appendingPathComponent("review.png")
        try Data([137, 80, 78, 71]).write(to: busyPNG)
        let review = PNGReviewSession(file: busyPNG, daemon: vm.daemonClient, enableReview: false)
        review.draft = "Unsaved review note"
        vm.pngReview = review
        let r5 = try WorkbenchStateStore.publish(
            manifestPath: repoB.appendingPathComponent("faber.yaml").path,
            workspace: "workbench",
            lens: "compare",
            source: "mcp",
            projectId: "proj-b",
            projectName: "Beta",
            to: stateURL
        )
        #expect(vm.evaluateExternalSwitch(r5) == 3)
        #expect(vm.pngReview === review)

        // Once review clears, seq=5 applies (4)
        vm.pngReview = nil
        #expect(vm.evaluateExternalSwitch(r5) == 4)

        // Corrupt state file fails closed on publish (never resets seq to 1)
        try Data("{corrupt".utf8).write(to: stateURL)
        #expect(throws: (any Error).self) {
            try WorkbenchStateStore.publish(
                manifestPath: repoB.appendingPathComponent("faber.yaml").path,
                source: "cli",
                to: stateURL
            )
        }
    }
}
