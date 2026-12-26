@testable import FaberApp
import FaberDaemonCore
import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("UI Truthfulness & Decision #210 Immunity Gates (#3276)")
struct UITruthfulnessGateTests {
    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func makeTempDir(_ prefix: String = "faber-ui-truth") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class SpyReviewV2Transport: FaberReviewV2Transport, @unchecked Sendable {
        var usesLiveDaemonSocket: Bool { true }
        var controlSocketExists: Bool { true }
        private(set) var recordedRequests: [ReviewV2Request] = []

        func reviewV2(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
            recordedRequests.append(request)
            return ReviewV2Receipt(
                ok: true,
                code: "ok",
                message: "Scar promoted",
                packets: [],
                anchors: [],
                decisions: [],
                patches: [],
                scars: []
            )
        }
    }

    @Test("Open project never reports 'No project open' in Health & Daemon checklist")
    @MainActor
    func openProjectNeverShowsNoProjectOpen() throws {
        let tmp = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let manifestURL = tmp.appendingPathComponent("faber.yaml")
        let model = HealthDoctorModel(
            daemonPaths: DaemonPaths(
                controlURL: tmp.appendingPathComponent("control.sock"),
                mediaURL: tmp.appendingPathComponent("media.sock")
            ),
            machinesConfigURL: tmp.appendingPathComponent("machines.json"),
            runnersConfigURL: tmp.appendingPathComponent("runners.json"),
            isFixtureBacked: true,
            errorStateStore: nil
        )

        model.syncLiveProjectContext(
            projectURL: manifestURL,
            readyTargetCount: 3,
            runningTargetCount: 1,
            runningPlatforms: [.web]
        )

        let summary = model.checklistSummaryLine
        #expect(!summary.contains("No project open"))
        #expect(summary.contains("Project opened"))
        #expect(summary.contains("3 targets"))
        #expect(summary.contains("1 live"))
    }

    @Test("Configured LAN SSH target never triggers Provision CTA")
    @MainActor
    func configuredLanSSHNeverShowsProvision() throws {
        let suite = "faber.tests.ui-truth.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var machines = MachinesConfigDocument.defaultDocument()
        machines.platforms[FaberPlatform.linux.rawValue] = MachinePlatformConfig(
            activeMode: .lanSSH,
            selectedMachineId: "lan-linux-box"
        )
        let tmp = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let healthModel = HealthDoctorModel(
            daemonPaths: DaemonPaths(
                controlURL: tmp.appendingPathComponent("control.sock"),
                mediaURL: tmp.appendingPathComponent("media.sock")
            ),
            machinesConfigURL: tmp.appendingPathComponent("machines.json"),
            runnersConfigURL: tmp.appendingPathComponent("runners.json"),
            initialMachines: machines,
            isFixtureBacked: true,
            errorStateStore: nil
        )
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project:
          id: truth-lan
          name: "Truth LAN"
        platforms:
          linux: { gtk: "4.16", libadwaita: "1.5" }
        targets:
          linux:
            platform: linux
            desktop: gnome
            posture: desktop
            viewport: [1280, 800]
        routes:
          home:
            title: "Home"
            linux: { open: "/" }
        """)
        let vm = WorkbenchViewModel(
            manifest: manifest,
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("workbench-state.json"),
            healthModel: healthModel,
            errorStateStore: nil
        )

        let linuxTarget = try #require(vm.targets.first(where: { $0.platform == .linux }))
        #expect(vm.isRemoteTarget(linuxTarget))
        #expect(linuxTarget.isRemoteConfigured)
        #expect(linuxTarget.isRemoteTarget)
        #expect(!linuxTarget.needsProvisioning)

        // Positive control: local unprovisioned Linux target with missing VM DOES require provisioning.
        var localMachines = MachinesConfigDocument.defaultDocument()
        localMachines.platforms[FaberPlatform.linux.rawValue] = MachinePlatformConfig(
            activeMode: .localVM,
            selectedMachineId: nil
        )
        let localHealth = HealthDoctorModel(
            daemonPaths: DaemonPaths(
                controlURL: tmp.appendingPathComponent("local-control.sock"),
                mediaURL: tmp.appendingPathComponent("local-media.sock")
            ),
            machinesConfigURL: tmp.appendingPathComponent("local-machines.json"),
            runnersConfigURL: tmp.appendingPathComponent("local-runners.json"),
            initialMachines: localMachines,
            isFixtureBacked: true,
            errorStateStore: nil
        )
        let localVM = WorkbenchViewModel(
            manifest: manifest,
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("local-workbench-state.json"),
            healthModel: localHealth,
            errorStateStore: nil
        )
        var unprovisioned = try #require(localVM.targets.first(where: { $0.platform == .linux }))
        unprovisioned.runtimeStatus = "UNKNOWN"
        unprovisioned.isRemoteConfigured = false
        #expect(!localVM.isRemoteTarget(unprovisioned))
        #expect(unprovisioned.needsProvisioning)
        var remoteEligible = unprovisioned
        remoteEligible.isRemoteConfigured = true
        #expect(!remoteEligible.needsProvisioning)

        let focusSource = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Workbench/FocusStageView.swift"),
            encoding: .utf8
        )
        #expect(focusSource.contains("target.needsProvisioning && !viewModel.isRemoteTarget(target)"))
    }

    @Test("Health & Daemon loading state never instructs 'Click Refresh'")
    func healthLoadingStateNeverSaysClickRefresh() throws {
        let source = try String(
            contentsOf: Self.repoRoot.appendingPathComponent("Sources/FaberPluginUICraft/Onboarding/HealthDoctorTabsPrimary.swift"),
            encoding: .utf8
        )
        let loadingMarker = "else if healthModel.isRefreshing {"
        let loadingRange = try #require(source.range(of: loadingMarker))
        let tail = source[loadingRange.upperBound...]
        let endRange = try #require(tail.range(of: "} else {"))
        let loadingBranch = String(tail[..<endRange.lowerBound])

        #expect(loadingBranch.contains("ProgressView()"))
        #expect(loadingBranch.contains("Scanning daemon health"))
        #expect(!loadingBranch.contains("Click Refresh"))
    }

    @Test("RUN LEDGER deduplicates consecutive identical entries and records ISO-8601 timestamps")
    @MainActor
    func runLedgerDeduplicatesAndTimestamps() throws {
        let suite = "faber.tests.ui-truth.ledger.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tmp = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let vm = WorkbenchViewModel(
            manifest: .starter,
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("workbench-state.json"),
            errorStateStore: nil
        )

        vm.recordLedgerEntry(kind: "audit.static", verdict: "PASS", detail: "0 findings")
        vm.recordLedgerEntry(kind: "audit.static", verdict: "PASS", detail: "0 findings")
        #expect(vm.runLedger.count == 1)
        let firstPass = try #require(vm.runLedger.first)
        #expect(firstPass.count == 2)
        #expect(ISO8601DateFormatter().date(from: firstPass.timestamp) != nil)

        vm.recordLedgerEntry(kind: "audit.static", verdict: "FAIL", detail: "1 finding")
        #expect(vm.runLedger.count == 2)
        let firstFail = try #require(vm.runLedger.first)
        #expect(firstFail.verdict == "FAIL")
        #expect(firstFail.count == 1)
        #expect(ISO8601DateFormatter().date(from: firstFail.timestamp) != nil)
    }

    @Test("promoteScar sends apply: true through ReviewV2Request")
    @MainActor
    func promoteScarPassesApplyTrue() async throws {
        let tmp = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let spy = SpyReviewV2Transport()
        let model = UniversalReviewModel(
            transport: spy,
            projectRootURL: tmp,
            sourcePathsStoreURL: tmp.appendingPathComponent("review-source-paths.json"),
            errorStateStore: nil
        )
        model.packets = [
            ReviewPacketV2(
                packetId: "pkt-truth-1",
                outputId: "out-truth-1",
                revisionId: "rev-truth-1",
                sequence: 1,
                bladeId: "faber.doc-v1",
                sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "text/plain", bytes: 42)
            ),
        ]
        model.selectedPacketId = "pkt-truth-1"
        model.scarRuleId = "SCAR-TRUTH-1"
        model.scarRationale = "Guard against silent dry-run promotion"

        await model.promoteScar()

        let request = try #require(spy.recordedRequests.first(where: { $0.op == .promoteScar }))
        #expect(request.apply == true)
        #expect(request.projectRoot == tmp.path)
        #expect(request.outputId == "out-truth-1")
    }

    @Test("GUI errors mirror synchronously to LiveWallStateStore")
    @MainActor
    func guiErrorsMirrorToLiveWallStateStore() throws {
        let tmp = try Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let suite = "faber.tests.ui-truth.errors.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let stateURL = tmp.appendingPathComponent("live-wall-state.json")
        let store = LiveWallStateStore(fileURL: stateURL)

        let healthModel = HealthDoctorModel(
            daemonPaths: DaemonPaths(
                controlURL: tmp.appendingPathComponent("control.sock"),
                mediaURL: tmp.appendingPathComponent("media.sock")
            ),
            machinesConfigURL: tmp.appendingPathComponent("machines.json"),
            runnersConfigURL: tmp.appendingPathComponent("runners.json"),
            isFixtureBacked: true,
            errorStateStore: store
        )
        let vm = WorkbenchViewModel(
            manifest: .starter,
            userDefaults: defaults,
            workbenchStateURL: tmp.appendingPathComponent("workbench-state.json"),
            healthModel: healthModel,
            errorStateStore: store
        )

        vm.daemonError = "Daemon unreachable during truthfulness check"
        healthModel.errorMessage = "LAN probe timed out"

        let state = try #require(try store.readIfPresent())
        #expect(state.activeGUIErrors?.contains(where: { $0.key == "workbench.daemonError" && $0.value.message.contains("Daemon unreachable") }) == true)
        #expect(state.activeGUIErrors?.contains(where: { $0.key == "health-doctor.error" && $0.value.message.contains("LAN probe timed out") }) == true)

        let report = try store.errorsReport(limit: 10)
        #expect(report.activeErrorCount >= 1)
        #expect(report.errorHistory.contains(where: { $0.action == "workbench.daemonError" && $0.message.contains("Daemon unreachable") }))
        #expect(report.errorHistory.contains(where: { $0.action == "health-doctor.error" && $0.message.contains("LAN probe timed out") }))

        vm.daemonError = nil
        let afterClear = try #require(try store.readIfPresent())
        #expect(afterClear.activeGUIErrors?["workbench.daemonError"] == nil)
        #expect(afterClear.activeGUIErrors?["health-doctor.error"] != nil)
        let reportAfterClear = try store.errorsReport(limit: 10)
        #expect(reportAfterClear.activeErrorCount >= 1)
        #expect(reportAfterClear.lastBannerError?.action == "health-doctor.error")
        #expect(reportAfterClear.lastErrorMessage?.contains("LAN probe timed out") == true)
    }

    @Test("FaberSplitWorkspaceShell stays pure SwiftUI with zero NSWindow or CADisplayLink symbols")
    func shellUsesPureSwiftUIWithoutWindowOrDisplayLink() throws {
        let shellURL = Self.repoRoot.appendingPathComponent("Sources/FaberPluginHostUI/Shell/FaberSplitWorkspaceShell.swift")
        let code = try String(contentsOf: shellURL, encoding: .utf8)
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        #expect(!code.contains("NSWindow"))
        #expect(!code.contains("CADisplayLink"))
        #expect(!code.contains("NSHostingView"))
        #expect(!code.contains("NSApplicationDelegate"))
        #expect(!code.contains("FaberSidebarWindowCoordinator"))
        #expect(code.contains("NavigationSplitView("))

        let coordinatorURL = Self.repoRoot.appendingPathComponent("Sources/FaberPluginHostUI/Shell/FaberSidebarWindowCoordinator.swift")
        #expect(!FileManager.default.fileExists(atPath: coordinatorURL.path))
    }
}
