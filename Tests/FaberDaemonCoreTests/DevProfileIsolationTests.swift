import FaberCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Dev Profile Isolation — Paths, LaunchAgent, VM Names & Sessions (Decision #279)")
struct DevProfileIsolationTests {
    @Test("Dev profile isolates DaemonPaths, FaberPaths, LaunchAgent, ExportSheetPilot, and VM names")
    func devIsolationPathsAndLabels() {
        let fakeHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-dev-iso-home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fakeHome) }
        let prodDev = FaberEnvironment.resolve(
            profile: .dev,
            environment: [:],
            explicitHomeDirectory: fakeHome,
            isTestProcess: false
        )

        FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            FaberEnvironment.$currentOverride.withValue(prodDev) {
                let expectedRoot = prodDev.dataDir.path
                let paths = DaemonPaths.standard
                #expect(paths.rootURL.path == expectedRoot)
                #expect(paths.controlURL.path == "\(expectedRoot)/daemon/control.sock")
                #expect(paths.mediaURL.path == "\(expectedRoot)/daemon/media.sock")
                #expect(paths.databaseURL.path == "\(expectedRoot)/state/faber.db")
                #expect(!paths.controlURL.path.contains("/.faber/"))
                #expect(FaberPaths.rootDirectory.path == expectedRoot)
                #expect(prodDev.dataDir.path == "\(fakeHome.path)/.faber-dev")

                let expectedVMRoot = prodDev.sharedGoldenVMRootDir.path
                #expect(FaberPaths.sharedGoldenVMRootDirectory.path == expectedVMRoot)
                #expect(prodDev.sharedGoldenVMRootDir.path == "\(fakeHome.path)/.faber/vms")
            }

            #expect(DaemonLaunchAgent.label == "review.faber.dev.daemon")
            #expect(DaemonLaunchAgent.legacyLabels.isEmpty)

            let job = DaemonLaunchAgent.job(executable: "/Applications/Faber Dev.app/Contents/Helpers/faberd-dev")
            #expect(job["Label"] as? String == "review.faber.dev.daemon")
            let env = job["EnvironmentVariables"] as? [String: String]
            #expect(env?["FABER_PROFILE"] == "dev")

            #expect(LocalVMManager.defaultVMName(for: .macos) == "dev-faber-macos")
            #expect(LocalVMManager.defaultVMName(for: .linux) == "dev-faber-linux")
            #expect(LocalVMManager.defaultVMName(for: .windows) == "dev-faber-windows")
            #expect(LocalVMManager.checkpointableLinuxName == "dev-faber-linux-qemu")

            #expect(ExportSheetPilot.app == "/Applications/Faber Dev.app")
            #expect(ExportSheetPilot.bundle == "review.faber.app.dev")

            #expect(FaberUpdateVerifier.expectedBundleIdentifier == "review.faber.app.dev")
            #expect(FaberUpdateVerifier.daemonLaunchAgentLabel == "review.faber.dev.daemon")
        }
    }

    @Test("Dev profile prefixes SQLiteLedger session IDs with dev-")
    func devSessionPrefixInSQLiteLedger() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-dev-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let ledger = try SQLiteLedger(url: tmpDir.appendingPathComponent("faber.db"))
        let devSession = try FaberRuntimeProfile.$currentOverride.withValue(.dev) {
            try ledger.startSession(targetId: "web-dev", platform: .web)
        }
        #expect(devSession.session.hasPrefix("dev-"))

        let stableSession = try FaberRuntimeProfile.$currentOverride.withValue(.stable) {
            try ledger.startSession(targetId: "web-stable", platform: .web)
        }
        #expect(!stableSession.session.hasPrefix("dev-"))
    }
}
