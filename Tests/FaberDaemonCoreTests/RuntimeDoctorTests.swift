#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Four-stage runtime doctor")
struct RuntimeDoctorTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var paths: DaemonPaths { .init(rootURL: root) }
    private var governor: ResourceGovernor { .init(physicalRAM: 64 << 30, capacity: { _ in 100 << 30 }) }
    private var wall: LiveWallStateStore { .init(fileURL: root.appendingPathComponent("live-wall-state.json")) }
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private final class Fixture: RuntimeCanary, Sendable {
        struct State {
            var host = "host-a", sdk = "sdk-a"
            var missing: String?
            var failed: String?
            var discoveries = 0, canaries = 0
            var onDiscover: (@Sendable () throws -> Void)?
        }
        let state = Mutex(State())
        let directory: URL

        init(root: URL) throws {
            directory = root.appendingPathComponent("installation")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for key in ["toolchain", "agent", "image"] {
                try Data("\(key)-a".utf8).write(to: directory.appendingPathComponent(key))
            }
        }

        func inputs(for platform: FaberPlatform) throws -> RuntimeInputs {
            let files = Dictionary(uniqueKeysWithValues:
                ["toolchain", "agent", "image"].map { ($0, RuntimeComponent(directory.appendingPathComponent($0))) })
            return state.withLock { .init(platform: platform, sdkBuild: $0.sdk, hostBuild: $0.host, files: files) }
        }

        func discover(_ inputs: RuntimeInputs) throws -> CanaryEvidence {
            try state.withLock { state in
                state.discoveries += 1
                try state.onDiscover?()
                return CanaryEvidence(passed: CanaryRequirements(inputs.platform).discover.subtracting([state.missing ?? ""]))
            }
        }

        func canary(_ inputs: RuntimeInputs, run: inout CanaryRun) throws -> CanaryEvidence {
            state.withLock { state in
                state.canaries += 1
                let stop = inputs.platform == .windows ? "verifiedProcessExit" : "verifiedStop"
                run.mayBeRunning = inputs.platform != .web && (state.missing == stop || state.failed == stop)
                return CanaryEvidence(passed: CanaryRequirements(inputs.platform).canary.subtracting([state.missing ?? ""]),
                                      failed: state.failed.map { [$0] } ?? [])
            }
        }
    }

    @Test(arguments: [FaberPlatform.ios, .android, .harmony])
    func deepRecheckDoesNotDisableLivePreview(_ platform: FaberPlatform) throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let doctor = try RuntimeDoctor(paths: paths, ledger: ledger, governor: governor, probe: fixture)
        #expect(try doctor.run(platform: platform, deep: true).ok)
        let first = try #require(try ledger.runtimeCapability(platform))
        _ = try ledger.startSession(targetId: "mobile", platform: platform)
        let deferred = try doctor.run(platform: platform, deep: true)
        #expect(!deferred.ok && deferred.exitCode == 3 && !deferred.platforms[0].cacheHit)
        #expect(deferred.platforms[0].steps.last == "active-session")
        #expect(try ledger.runtimeCapability(platform) == first)
        #expect(wall.load().runtimeCapabilities?[platform.rawValue] == first)
        #expect(try doctor.run(platform: platform).platforms[0].cacheHit)
        #expect(fixture.state.withLock { $0.canaries } == 1)

        // Drift still invalidates the old proof, even while a guest is running.
        fixture.state.withLock { $0.sdk = "sdk-b"; $0.failed = "verifiedStop" }
        #expect(try !doctor.run(platform: platform, deep: true).ok)
        #expect(try ledger.runtimeCapability(platform)?.fingerprint != first.fingerprint)
    }

    @Test func allSevenRequireRealEvidenceAndCacheOnlyAfterVerification() throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let doctor = try RuntimeDoctor(paths: paths, governor: governor, probe: fixture)
        let report = try doctor.run(fix: true)
        #expect(report.ok && report.exitCode == 0)
        #expect(report.coverage == ["verified": 7, "requested": 7])
        #expect(report.sourceDigests.count == 7)
        #expect(FileManager.default.fileExists(atPath: paths.artifactsURL.path))
        #expect(report.platforms.allSatisfy { $0.steps == ["fingerprint", "discover", "canary", "cache"] })
        #expect(wall.load().runtimeCapabilities?.count == 7)
        let reopened = try RuntimeDoctor(paths: paths, governor: governor, probe: fixture)
        let cached = try reopened.run()
        #expect(cached.platforms.allSatisfy { $0.cacheHit })
        #expect(fixture.state.withLock { $0.canaries } == 7)
        let deep = try reopened.run(platform: .web, deep: true)
        #expect(deep.ok && !deep.platforms[0].cacheHit)
        #expect(fixture.state.withLock { $0.canaries } == 8)
    }

    @Test func invalidateBothViewsBeforeDiscoveryAndRetainTheRealLastVerifiedPair() throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let ledger = try SQLiteLedger(url: paths.databaseURL)
        let doctor = try RuntimeDoctor(paths: paths, ledger: ledger, governor: governor, probe: fixture)
        let store = wall
        try store.update { $0.selectedRouteId = "settings" }
        let first = try doctor.run(platform: .linux)
        #expect(first.ok)
        try Data("image-b".utf8).write(to: fixture.directory.appendingPathComponent("image"))
        try Data("toolchain-b".utf8).write(to: fixture.directory.appendingPathComponent("toolchain"))
        fixture.state.withLock { state in
            state.failed = "grimPNG"
            state.onDiscover = { () throws -> Void in
                let duringDiscovery = try ledger.runtimeCapability(.linux)
                #expect(duringDiscovery == nil)
                #expect(store.load().runtimeCapabilities?["linux"] == nil)
            }
        }
        let failed = try doctor.run(platform: .linux)
        #expect(failed.status == "INCOMPATIBLE" && failed.exitCode == 5)
        #expect(failed.platforms[0].fingerprint != first.platforms[0].fingerprint)
        #expect(failed.platforms[0].quarantined == ["grimPNG"])
        #expect(failed.platforms[0].passed.contains("atSPI2"))
        #expect(store.load().selectedRouteId == "settings")
        #expect(store.load().runtimeCapabilities?["linux"]?.remediation != nil)
        let folder = root.appendingPathComponent("vms/linux")
        #expect(try Data(contentsOf: folder.appendingPathComponent("verified-prev/image")) == Data("image-a".utf8))
        #expect(try Data(contentsOf: folder.appendingPathComponent("verified-prev/toolchain")) == Data("toolchain-a".utf8))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("verified-current").path))
        fixture.state.withLock { $0.failed = nil }
        #expect(try doctor.run(platform: .linux).ok)
        #expect(try Data(contentsOf: folder.appendingPathComponent("verified-current/image")) == Data("image-b".utf8))
        fixture.state.withLock { $0.sdk = "sdk-c" }
        #expect(try doctor.run(platform: .linux).ok)
        #expect(try Data(contentsOf: folder.appendingPathComponent("verified-prev/image")) == Data("image-b".utf8))
    }

    @Test func allFingerprintComponentsInvalidateAndMissingFilesFailClosed() throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let doctor = try RuntimeDoctor(paths: paths, governor: governor, probe: fixture)
        var seen = Set<String>()
        func check() throws {
            let report = try doctor.run(platform: .ios)
            #expect(report.ok && !report.platforms[0].cacheHit)
            let value = try #require(report.platforms[0].fingerprint)
            #expect(seen.insert(value).inserted)
        }
        try check()
        fixture.state.withLock { $0.host = "host-b" }
        try check()
        fixture.state.withLock { $0.sdk = "sdk-b" }
        try check()
        for part in ["toolchain", "agent", "image"] {
            try Data("another-\(part)".utf8).write(to: fixture.directory.appendingPathComponent(part))
            try check()
        }
        try FileManager.default.removeItem(at: fixture.directory.appendingPathComponent("agent"))
        let missing = try doctor.run(platform: .ios)
        #expect(missing.status == "UNKNOWN" && missing.exitCode == 3)
        #expect(missing.platforms[0].fingerprint == nil)
        #expect(wall.load().runtimeCapabilities?["ios"]?.passed == [])
    }

    @Test func noOptimismOnMissingDiscoveryProofOrUnverifiedStop() throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let capacity = governor
        let doctor = try RuntimeDoctor(paths: paths, governor: capacity, probe: fixture)
        fixture.state.withLock { $0.missing = "devEco61" }
        let unsupported = try doctor.run(platform: .harmony)
        #expect(unsupported.exitCode == 3)
        #expect(capacity.usage.reservedBytes == ResourceGovernor.baselineBytes)
        #expect(fixture.state.withLock { $0.canaries } == 0)
        fixture.state.withLock { $0.missing = "verifiedProcessExit" }
        let failed = try doctor.run(platform: .windows)
        #expect(failed.exitCode == 3)
        #expect(failed.platforms[0].quarantined == ["verifiedProcessExit"])
        #expect(failed.remediation.first?.contains("remain reserved") == true)
        #expect(capacity.usage.reservedBytes == 11 << 30)
        #expect(capacity.usage.cloneGrowthBytes == 10 << 30)
        let again = try doctor.run(platform: .windows)
        #expect(!again.platforms[0].cacheHit)
        #expect(fixture.state.withLock { $0.canaries } == 2)
    }

    @Test func governorDenialPreventsCanary() throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let low = ResourceGovernor(physicalRAM: 16 << 30, capacity: { _ in 100 << 30 })
        let doctor = try RuntimeDoctor(paths: paths, governor: low, probe: fixture)
        let report = try doctor.run(platform: .macos)
        #expect(report.exitCode == 3)
        #expect(report.remediation.first?.contains("RAM") == true)
        #expect(fixture.state.withLock { $0.canaries } == 0)
    }

    @Test func damagedRetainedImageCannotBecomeThePreviousPair() throws {
        defer { cleanup() }
        let fixture = try Fixture(root: root)
        let doctor = try RuntimeDoctor(paths: paths, governor: governor, probe: fixture)
        let folder = root.appendingPathComponent("vms/web")
        #expect(try doctor.run(platform: .web).ok)
        try Data("image-b".utf8).write(to: fixture.directory.appendingPathComponent("image"))
        #expect(try doctor.run(platform: .web).ok)
        try Data("damaged".utf8).write(to: folder.appendingPathComponent("verified-current/image"))
        let repaired = try doctor.run(platform: .web)
        #expect(repaired.ok && !repaired.platforms[0].cacheHit)
        #expect(try Data(contentsOf: folder.appendingPathComponent("verified-prev/image")) == Data("image-a".utf8))
        #expect(try Data(contentsOf: folder.appendingPathComponent("verified-current/image")) == Data("image-b".utf8))
    }

    @Test func rejectMismatchedCanaryIdentityAndAlwaysRequestTeardown() throws {
        defer { cleanup() }
        let driver = root.appendingPathComponent("vms/linux/doctor")
        let script = #"""
        #!/bin/sh
        instance="$5"
        case "$1" in
          discover) checks='"limaJSONInventory"' ;;
          canary) checks='"grimPNG","atSPI2","notoSansCJKSC"'; instance=stale ;;
          teardown) checks='"verifiedStop"'; echo done > teardown-receipt ;;
        esac
        printf '{"platform":"linux","instance":"%s","isolated":true,"passed":[%s],"failed":[]}' "$instance" "$checks"
        """#
        try install(script, in: driver)
        let capacity = governor
        let report = try RuntimeDoctor(paths: paths, governor: capacity).run(platform: .linux)
        #expect(report.exitCode == 5)
        #expect(capacity.usage.reservedBytes == ResourceGovernor.baselineBytes)
        #expect(capacity.usage.cloneGrowthBytes == 0)
        #expect(report.platforms[0].passed == ["limaJSONInventory"])
        #expect(FileManager.default.fileExists(atPath: driver.appendingPathComponent("teardown-receipt").path))
    }

    @Test func installedAdapterAlwaysTearsDownAndRejectsPhysicalAndroid() throws {
        defer { cleanup() }
        let driver = root.appendingPathComponent("vms/android/doctor")
        let script = #"""
        #!/bin/sh
        case "$1" in
          discover) checks='"avdMatch"' ;;
          canary) checks='"emulatorSerial","bootCompleted","scrcpy","uiAutomation","posture"' ;;
          teardown) checks='"verifiedStop"'; echo done > teardown-receipt ;;
        esac
        printf '{"platform":"android","instance":"%s","isolated":true,"serial":"usb-device","passed":[%s],"failed":[]}' "$5" "$checks"
        """#
        try install(script, in: driver)
        let report = try RuntimeDoctor(paths: paths, governor: governor).run(platform: .android)
        #expect(report.exitCode == 5)
        #expect(report.remediation.first?.contains("emulator-*") == true)
        #expect(FileManager.default.fileExists(atPath: driver.appendingPathComponent("teardown-receipt").path))
    }

    @Test(arguments: ["malformed", "negative", "missing", "mismatched", "nonzero", "verified"])
    func onlyMatchingPositiveTeardownRefundsNativeReservation(_ mode: String) throws {
        defer { cleanup() }
        let driver = root.appendingPathComponent("vms/linux/doctor")
        let script = #"""
        #!/bin/sh
        instance="$5"
        failed=''
        case "$1" in
          discover) checks='"limaJSONInventory"' ;;
          canary) checks='"grimPNG","atSPI2","notoSansCJKSC","verifiedStop"' ;;
          teardown)
            checks='"verifiedStop"'
            case "\#(mode)" in
              malformed) echo 'not JSON'; exit 0 ;;
              negative) failed='"verifiedStop"' ;;
              missing) checks='' ;;
              mismatched) instance=stale ;;
              nonzero) exit 3 ;;
            esac ;;
        esac
        printf '{"platform":"linux","instance":"%s","isolated":true,"passed":[%s],"failed":[%s]}' "$instance" "$checks" "$failed"
        """#
        try install(script, in: driver)
        let capacity = governor
        let result = try RuntimeDoctor(paths: paths, governor: capacity).run(platform: .linux)
        if mode == "verified" {
            #expect(result.ok)
            #expect(capacity.usage.reservedBytes == ResourceGovernor.baselineBytes)
            #expect(capacity.usage.cloneGrowthBytes == 0)
        } else {
            #expect(result.status == "UNKNOWN" && result.exitCode == 3)
            #expect(result.remediation.first?.contains("remain reserved") == true)
            #expect(capacity.usage.reservedBytes == 11 << 30)
            #expect(capacity.usage.cloneGrowthBytes == 10 << 30)
            #expect(capacity.usage.activeHeavyVMs == 1)
        }
    }

    @Test func windowsDriverCannotRefundByClaimingALiveProcessExited() throws {
        defer { cleanup() }
        let driver = root.appendingPathComponent("vms/windows/doctor")
        let script = #"""
        #!/bin/sh
        case "$1" in
          discover) checks='"qemuHVF"' ;;
          canary) checks='"qmpQueryCommands","agentHealth","wgc","uia"' ;;
          teardown) checks='"verifiedProcessExit"' ;;
        esac
        printf '{"platform":"windows","instance":"%s","isolated":true,"pid":%s,"passed":[%s],"failed":[]}' "$5" "$PPID" "$checks"
        """#
        try install(script, in: driver)
        let capacity = governor
        let result = try RuntimeDoctor(paths: paths, governor: capacity).run(platform: .windows)
        #expect(result.exitCode == 3)
        #expect(result.remediation.first?.contains("remain reserved") == true)
        #expect(capacity.usage.activeHeavyVMs == 1)
        #expect(capacity.usage.cloneGrowthBytes == 10 << 30)
    }

    private func install(_ script: String, in driver: URL) throws {
        try FileManager.default.createDirectory(at: driver, withIntermediateDirectories: true)
        for name in ["toolchain", "agent", "image", "sdk-build", "faber-canary"] {
            let file = driver.appendingPathComponent(name)
            try Data((name == "faber-canary" ? script : name).utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
    }
}
#endif
