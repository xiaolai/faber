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

    @Test("Bug #5: auto-detects pinned local Android and Harmony runtimes when installation.json is absent")
    func autoDetectsPinnedLocalMobileRuntimes() throws {
        defer { cleanup() }
        let fm = FileManager.default
        let fakeHome = root.appendingPathComponent("home", isDirectory: true)
        let fakeApps = root.appendingPathComponent("Applications", isDirectory: true)
        let emuBin = fakeHome.appendingPathComponent("Library/Android/sdk/emulator/emulator")
        let adbBin = fakeHome.appendingPathComponent("Library/Android/sdk/platform-tools/adb")
        let scrcpyBin = root.appendingPathComponent("bin/scrcpy")
        let avdConfig = fakeHome.appendingPathComponent(".android/avd/faber-android.avd/config.ini")
        let foldConfig = fakeHome.appendingPathComponent(".android/avd/faber-android-fold.avd/config.ini")
        let sysImageProps = fakeHome.appendingPathComponent("Library/Android/sdk/system-images/android-36/google_apis_playstore/arm64-v8a/source.properties")
        let sysImageFile = sysImageProps.deletingLastPathComponent().appendingPathComponent("system.img")
        let devEcoEmu = fakeApps.appendingPathComponent("DevEco-Studio.app/Contents/tools/emulator/Emulator")
        let devEcoHDC = fakeApps.appendingPathComponent("DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc")
        let devEcoPkg = devEcoEmu.deletingLastPathComponent().appendingPathComponent("sdk-pkg.json")
        let harmonyCfg = fakeHome.appendingPathComponent(".Huawei/Emulator/deployed/faber_harmony/config.ini")

        for file in [emuBin, adbBin, scrcpyBin, devEcoEmu, devEcoHDC] {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        try fm.createDirectory(at: sysImageProps.deletingLastPathComponent(), withIntermediateDirectories: true)
        let validProps = """
        Pkg.Revision=1
        AndroidVersion.ApiLevel=36
        SystemImage.Abi=arm64-v8a
        SystemImage.TagId=google_apis_playstore
        """
        try Data(validProps.utf8).write(to: sysImageProps)
        try Data("android-image-bytes".utf8).write(to: sysImageFile)
        try fm.createDirectory(at: avdConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Include duplicate keys with surrounding whitespace to prove config parsing never traps.
        try Data("image.sysdir.1=system-images/android-35/old_tag/x86_64/\n image.sysdir.1 = system-images/android-36/google_apis_playstore/arm64-v8a/\n".utf8).write(to: avdConfig)
        try fm.createDirectory(at: foldConfig.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("image.sysdir.1=system-images/android-36/google_apis_playstore/arm64-v8a/\n".utf8).write(to: foldConfig)
        try Data(#"{"data":{"version":"6.1.1.200"}}"#.utf8).write(to: devEcoPkg)
        try fm.createDirectory(at: harmonyCfg.deletingLastPathComponent(), withIntermediateDirectories: true)
        let harmonyImageDir = fakeHome.appendingPathComponent("Library/Huawei/Sdk/system-image/HarmonyOS-5.0.5/phone", isDirectory: true)
        let harmonyImageFile = harmonyImageDir.appendingPathComponent("system.img")
        try fm.createDirectory(at: harmonyImageDir, withIntermediateDirectories: true)
        try Data("harmony-image-bytes".utf8).write(to: harmonyImageFile)
        try Data("osVersion=HarmonyOS 5.0.5(17)\ndeviceType=phone\nimageRoot=\(fakeHome.appendingPathComponent("Library/Huawei/Sdk").path)\n".utf8).write(to: harmonyCfg)

        let androidDetected = try #require(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .android,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            environment: [:],
            commandRunner: { _, _, _ in Data("Pixel_9_Pro\nfaber-android\nfaber-android-fold\n".utf8) }
        ))
        #expect(androidDetected.phone == "faber-android")
        #expect(androidDetected.foldable == "faber-android-fold")
        #expect(androidDetected.sdkVersion == "36")
        #expect(androidDetected.runtimeID == "system-images;android-36;google_apis_playstore;arm64-v8a")
        #expect(androidDetected.imageEvidence == sysImageFile.path)

        // Negative checks: mismatched source.properties, missing system.img, and symlink system.img return nil.
        try Data(validProps.replacingOccurrences(of: "AndroidVersion.ApiLevel=36", with: "AndroidVersion.ApiLevel=35").utf8).write(to: sysImageProps)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .android,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            environment: [:],
            commandRunner: { _, _, _ in Data("faber-android\n".utf8) }
        ) == nil)
        try Data(validProps.utf8).write(to: sysImageProps)
        try fm.removeItem(at: sysImageFile)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .android,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            environment: [:],
            commandRunner: { _, _, _ in Data("faber-android\n".utf8) }
        ) == nil)
        try fm.createSymbolicLink(at: sysImageFile, withDestinationURL: sysImageProps)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .android,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            environment: [:],
            commandRunner: { _, _, _ in Data("faber-android\n".utf8) }
        ) == nil)
        try fm.removeItem(at: sysImageFile)
        try Data("android-image-bytes".utf8).write(to: sysImageFile)

        // Extra path segment in image.sysdir.1 must fail detection instead of using parent system.img.
        try Data("image.sysdir.1=system-images/android-36/google_apis_playstore/arm64-v8a/missing/\n".utf8).write(to: avdConfig)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .android,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            environment: [:],
            commandRunner: { _, _, _ in Data("faber-android\n".utf8) }
        ) == nil)
        try Data("image.sysdir.1=system-images/android-36/google_apis_playstore/arm64-v8a/\n".utf8).write(to: avdConfig)

        // MobileRuntimeIdentity must: (1) exercise auto-detect fallback with no candidate/installation.json/driver,
        // (2) avoid calling inputsProvider on warm cache hits, (3) invalidate on symlinked verified-current,
        // and (4) invalidate when foldable disappears even if phone system.img & binaries are untouched.
        let scrcpyServer = root.appendingPathComponent("share/scrcpy/scrcpy-server")
        try fm.createDirectory(at: scrcpyServer.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("server".utf8).write(to: scrcpyServer)
        let paths = DaemonPaths(rootURL: root)
        let androidInstallDir = paths.mobileVMRoot.appending(path: "android")
        let rootPath = root.standardizedFileURL.path
        let androidPath = androidInstallDir.standardizedFileURL.path
        guard androidPath == rootPath || androidPath.hasPrefix(rootPath + "/") else {
            Issue.record("androidInstallDir \(androidPath) escaped fixture root \(rootPath)")
            return
        }
        try fm.createDirectory(at: androidInstallDir, withIntermediateDirectories: true)
        let pair = VerifiedRuntimePair(root: androidInstallDir)
        let detectorCount = Mutex(0)
        let fallbackCanary = LocalRuntimeCanary(paths: paths, mobileCandidate: nil) { platform in
            detectorCount.withLock { $0 += 1 }
            return LocalRuntimeCanary.detectExistingMobileInstallation(
                for: platform,
                homeDirectory: fakeHome,
                applicationsDirectory: fakeApps,
                scrcpyCandidates: [scrcpyBin.path],
                environment: [:],
                commandRunner: { _, _, _ in Data("Pixel_9_Pro\nfaber-android\nfaber-android-fold\n".utf8) }
            )
        }
        let initialInputs = try fallbackCanary.inputs(for: .android)
        #expect(detectorCount.withLock { $0 } == 1)
        let initialIdentity = try initialInputs.identity()
        try pair.publish(initialInputs, identity: initialIdentity)
        let initialFingerprint = try initialIdentity.fingerprint

        // Warm cache fast path calls inputsProvider ONCE across repeated matches and rejects symlink swap.
        let warmCalls = Mutex(0)
        let warmCache = MobileRuntimeIdentity(homeDirectory: fakeHome, useWarmCacheFastPath: true) { _, _ in
            warmCalls.withLock { $0 += 1 }
            return initialInputs
        }
        #expect(warmCache.matches(paths: paths, platform: .android, fingerprint: initialFingerprint))
        #expect(warmCache.matches(paths: paths, platform: .android, fingerprint: initialFingerprint))
        #expect(warmCalls.withLock { $0 } == 1)

        // Replace verified-current with a symlink to a renamed copy: cache MUST reject it!
        let currentDir = androidInstallDir.appending(path: "verified-current")
        let movedDir = androidInstallDir.appending(path: "verified-current-moved")
        try fm.moveItem(at: currentDir, to: movedDir)
        try fm.createSymbolicLink(at: currentDir, withDestinationURL: movedDir)
        #expect(!warmCache.matches(paths: paths, platform: .android, fingerprint: initialFingerprint))
        try fm.removeItem(at: currentDir)
        try fm.moveItem(at: movedDir, to: currentDir)

        let currentMobile = Mutex(androidDetected)
        let identityCache = MobileRuntimeIdentity(homeDirectory: fakeHome) { _, _ in
            try MobileRuntimeCanary(currentMobile.withLock { $0 }).inputs(hostBuild: ProcessInfo.processInfo.operatingSystemVersionString)
        }
        #expect(identityCache.matches(paths: paths, platform: .android, fingerprint: initialFingerprint))
        let withoutFold = MobileTargetInstallation(
            platform: androidDetected.platform,
            name: androidDetected.name,
            sdkVersion: androidDetected.sdkVersion,
            runtimeID: androidDetected.runtimeID,
            phone: androidDetected.phone,
            foldable: nil,
            sdkRoot: androidDetected.sdkRoot,
            emulator: androidDetected.emulator,
            hdc: androidDetected.hdc,
            imageEvidence: androidDetected.imageEvidence,
            toolchain: androidDetected.toolchain,
            agent: androidDetected.agent
        )
        currentMobile.withLock { $0 = withoutFold }
        #expect(!identityCache.matches(paths: paths, platform: .android, fingerprint: initialFingerprint))

        let unrelatedOnly = LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .android,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            environment: [:],
            commandRunner: { _, _, _ in Data("Pixel_9_Pro\n".utf8) }
        )
        #expect(unrelatedOnly == nil)

        let harmonyFoldCfg = fakeHome.appendingPathComponent(".Huawei/Emulator/deployed/faber_harmony_fold/config.ini")
        try fm.createDirectory(at: harmonyFoldCfg.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("osVersion=HarmonyOS 5.0.5(17)\ndeviceType=foldable\nimageRoot=\(fakeHome.appendingPathComponent("Library/Huawei/Sdk").path)\n".utf8).write(to: harmonyFoldCfg)

        // A shared sdkBase/system.img without device/OS matching must NOT satisfy foldable detection.
        let sharedHarmonyRootImg = fakeHome.appendingPathComponent("Library/Huawei/Sdk/system.img")
        try Data("shared-root-image".utf8).write(to: sharedHarmonyRootImg)
        let harmonyPhoneOnly = try #require(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .harmony,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            commandRunner: { _, _, _ in Data("Other_HVD\nfaber_harmony\nfaber_harmony_fold\n".utf8) }
        ))
        #expect(harmonyPhoneOnly.foldable == nil)
        try fm.removeItem(at: sharedHarmonyRootImg)

        try Data("osVersion=HarmonyOS 5.0.5(17)\ndeviceType=phone\nimageRoot=\(fakeHome.appendingPathComponent("Library/Huawei/Sdk").path)\n".utf8).write(to: harmonyFoldCfg)
        // A phone-typed emulator config must NOT pass foldable detection even if phone image exists.
        let harmonyBadFoldType = try #require(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .harmony,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            commandRunner: { _, _, _ in Data("Other_HVD\nfaber_harmony\nfaber_harmony_fold\n".utf8) }
        ))
        #expect(harmonyBadFoldType.foldable == nil)

        try Data("osVersion=HarmonyOS 5.0.5(17)\ndeviceType=foldable\nimageRoot=\(fakeHome.appendingPathComponent("Library/Huawei/Sdk").path)\n".utf8).write(to: harmonyFoldCfg)
        let harmonyFoldImageDir = fakeHome.appendingPathComponent("Library/Huawei/Sdk/system-image/HarmonyOS-5.0.5/foldable", isDirectory: true)
        try fm.createDirectory(at: harmonyFoldImageDir, withIntermediateDirectories: true)
        try Data("harmony-fold-image-bytes".utf8).write(to: harmonyFoldImageDir.appendingPathComponent("system.img"))

        let harmonyDetected = try #require(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .harmony,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            commandRunner: { _, _, _ in Data("Other_HVD\nfaber_harmony\nfaber_harmony_fold\n".utf8) }
        ))
        #expect(harmonyDetected.phone == "faber_harmony")
        #expect(harmonyDetected.foldable == "faber_harmony_fold")
        #expect(harmonyDetected.sdkVersion == "6.1.1.200")
        #expect(harmonyDetected.runtimeID == "HarmonyOS 5.0.5(17)")
        #expect(harmonyDetected.imageEvidence == harmonyImageFile.path)

        // Warm-cache fast path MUST invalidate when HarmonyOS sdk-pkg.json changes.
        let harmonyInstallDir = paths.mobileVMRoot.appending(path: "harmony")
        try fm.createDirectory(at: harmonyInstallDir, withIntermediateDirectories: true)
        let harmonyPair = VerifiedRuntimePair(root: harmonyInstallDir)
        let harmonySeedInputs = try LocalRuntimeCanary(paths: paths, mobileCandidate: harmonyDetected).inputs(for: .harmony)
        let harmonySeedIdentity = try harmonySeedInputs.identity()
        try harmonyPair.publish(harmonySeedInputs, identity: harmonySeedIdentity)
        let harmonyFP = try harmonySeedIdentity.fingerprint
        let harmonyWarmCalls = Mutex(0)
        let harmonyWarm = MobileRuntimeIdentity(homeDirectory: fakeHome, useWarmCacheFastPath: true) { paths, _ in
            harmonyWarmCalls.withLock { $0 += 1 }
            guard let detected = LocalRuntimeCanary.detectExistingMobileInstallation(
                for: .harmony,
                homeDirectory: fakeHome,
                applicationsDirectory: fakeApps,
                scrcpyCandidates: [scrcpyBin.path],
                commandRunner: { _, _, _ in Data("Other_HVD\nfaber_harmony\nfaber_harmony_fold\n".utf8) }
            ) else {
                throw DoctorFailure.unavailable("Harmony missing")
            }
            return try MobileRuntimeCanary(detected).inputs(hostBuild: ProcessInfo.processInfo.operatingSystemVersionString)
        }
        #expect(harmonyWarm.matches(paths: paths, platform: .harmony, fingerprint: harmonyFP))
        #expect(harmonyWarm.matches(paths: paths, platform: .harmony, fingerprint: harmonyFP))
        #expect(harmonyWarmCalls.withLock { $0 } == 1)
        try Data(#"{"data":{"version":"6.2.0.100"}}"#.utf8).write(to: devEcoPkg)
        #expect(!harmonyWarm.matches(paths: paths, platform: .harmony, fingerprint: harmonyFP))
        #expect(harmonyWarmCalls.withLock { $0 } == 2)
        try Data(#"{"data":{"version":"6.1.1.200"}}"#.utf8).write(to: devEcoPkg)

        // Exercise LocalRuntimeCanary.inputs(for: .harmony) fallback without candidate, installation.json, or driver.
        let harmonyDetectorCount = Mutex(0)
        let harmonyFallback = LocalRuntimeCanary(paths: paths, mobileCandidate: nil) { platform in
            harmonyDetectorCount.withLock { $0 += 1 }
            return LocalRuntimeCanary.detectExistingMobileInstallation(
                for: platform,
                homeDirectory: fakeHome,
                applicationsDirectory: fakeApps,
                scrcpyCandidates: [scrcpyBin.path],
                commandRunner: { _, _, _ in Data("Other_HVD\nfaber_harmony\nfaber_harmony_fold\n".utf8) }
            )
        }
        let harmonyInputs = try harmonyFallback.inputs(for: .harmony)
        #expect(harmonyDetectorCount.withLock { $0 } == 1)
        #expect(harmonyInputs.mobile?.phone == "faber_harmony")
        #expect(harmonyInputs.mobile?.foldable == "faber_harmony_fold")

        // Missing sdk-pkg.json must fail detection rather than fabricating version 6.1.
        try fm.removeItem(at: devEcoPkg)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .harmony,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            commandRunner: { _, _, _ in Data("faber_harmony\n".utf8) }
        ) == nil)
        try Data(#"{"data":{"version":"6.1.1.200"}}"#.utf8).write(to: devEcoPkg)

        // Negative checks: missing or symlink HarmonyOS system.img must return nil (never fall back to config.ini or Emulator).
        try fm.removeItem(at: harmonyImageFile)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .harmony,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            commandRunner: { _, _, _ in Data("faber_harmony\n".utf8) }
        ) == nil)
        let realTarget = root.appendingPathComponent("outside-harmony.img")
        try Data("harmony-image-bytes".utf8).write(to: realTarget)
        try fm.createSymbolicLink(at: harmonyImageFile, withDestinationURL: realTarget)
        #expect(LocalRuntimeCanary.detectExistingMobileInstallation(
            for: .harmony,
            homeDirectory: fakeHome,
            applicationsDirectory: fakeApps,
            scrcpyCandidates: [scrcpyBin.path],
            commandRunner: { _, _, _ in Data("faber_harmony\n".utf8) }
        ) == nil)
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
