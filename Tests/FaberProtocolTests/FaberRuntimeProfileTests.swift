import FaberProtocol
import Foundation
import Testing

@Suite("FaberRuntimeProfile — Stable vs Dev Isolation (Decision #279)")
struct FaberRuntimeProfileTests {
    @Test("Resolution precedence: compileTimeDev > argv0 -dev > bundleIdentifier > FABER_PROFILE > stable")
    func resolutionPrecedence() {
        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/usr/local/bin/faber"],
                environment: [:],
                bundleIdentifier: "review.faber.app",
                compileTimeDev: true
            ) == .dev
        )

        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/Users/tester/.local/bin/faber-dev"],
                environment: [:],
                bundleIdentifier: "review.faber.app",
                compileTimeDev: false
            ) == .dev
        )

        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/Applications/Faber Dev.app/Contents/Helpers/faberd-dev"],
                environment: [:],
                bundleIdentifier: nil,
                compileTimeDev: false
            ) == .dev
        )

        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/Applications/Faber Dev.app/Contents/MacOS/FaberApp"],
                environment: [:],
                bundleIdentifier: "review.faber.app.dev",
                compileTimeDev: false
            ) == .dev
        )

        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/usr/local/bin/faber"],
                environment: ["FABER_PROFILE": "  DEV \n"],
                bundleIdentifier: "review.faber.app",
                compileTimeDev: false
            ) == .dev
        )

        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/usr/local/bin/faber"],
                environment: ["FABER_PROFILE": "stable"],
                bundleIdentifier: "review.faber.app",
                compileTimeDev: false
            ) == .stable
        )

        #expect(
            FaberRuntimeProfile.resolve(
                arguments: ["/usr/local/bin/faber"],
                environment: [:],
                bundleIdentifier: nil,
                compileTimeDev: false
            ) == .stable
        )
    }

    @Test("Compile-time FABER_DEV flag matches FaberRuntimeProfile.compileTimeIsDev")
    func compileTimeFlagMatches() {
        #if FABER_DEV
        #expect(FaberRuntimeProfile.compileTimeIsDev == true)
        #else
        #expect(FaberRuntimeProfile.compileTimeIsDev == false)
        #endif
    }

    @Test("Stable derived properties match Decision #279 contract")
    func stableDerivedProperties() {
        let profile = FaberRuntimeProfile.stable
        let fakeHome = URL(fileURLWithPath: "/tmp/faber-test-home", isDirectory: true)

        #expect(profile.kind == .stable)
        #expect(profile.isDev == false)
        #expect(profile.appName == "Faber")
        #expect(profile.appBundleName == "Faber.app")
        #expect(profile.bundleIdentifier == "review.faber.app")
        #expect(profile.daemonLabel == "review.faber.daemon")
        #expect(profile.radarLabel == "review.faber.radar")
        #expect(profile.legacyDaemonLabels == ["com.lixiaolai.faber.daemon"])
        #expect(profile.dataDirName == ".faber")
        #expect(profile.dataDir(environment: [:], homeDirectory: fakeHome).path == "/tmp/faber-test-home/.faber")
        #expect(profile.sharedGoldenVMRootDir(environment: [:], homeDirectory: fakeHome).path == "/tmp/faber-test-home/.faber/vms")
        #expect(profile.sessionPrefix == "")
        #expect(profile.vmNamePrefix == "")
        #expect(profile.cliName == "faber")
        #expect(profile.daemonName == "faberd")
        #expect(profile.shareDirName == "faber")
        #expect(profile.userDefaultsSuiteName == nil)
        #expect(profile.selfUpdateEnabled == true)
    }

    @Test("Dev derived properties strictly isolate from Stable while sharing read-only golden VM root")
    func devDerivedProperties() {
        let profile = FaberRuntimeProfile.dev
        let fakeHome = URL(fileURLWithPath: "/tmp/faber-test-home", isDirectory: true)

        #expect(profile.kind == .dev)
        #expect(profile.isDev == true)
        #expect(profile.appName == "Faber Dev")
        #expect(profile.appBundleName == "Faber Dev.app")
        #expect(profile.bundleIdentifier == "review.faber.app.dev")
        #expect(profile.daemonLabel == "review.faber.dev.daemon")
        #expect(profile.radarLabel == nil)
        #expect(profile.legacyDaemonLabels.isEmpty)
        #expect(profile.dataDirName == ".faber-dev")
        #expect(profile.dataDir(environment: [:], homeDirectory: fakeHome).path == "/tmp/faber-test-home/.faber-dev")
        #expect(profile.sharedGoldenVMRootDir(environment: [:], homeDirectory: fakeHome).path == "/tmp/faber-test-home/.faber/vms")
        #expect(profile.sessionPrefix == "dev-")
        #expect(profile.vmNamePrefix == "dev-")
        #expect(profile.cliName == "faber-dev")
        #expect(profile.daemonName == "faberd-dev")
        #expect(profile.shareDirName == "faber-dev")
        #expect(profile.userDefaultsSuiteName == "review.faber.app.dev")
        #expect(profile.selfUpdateEnabled == false)
    }

    @Test("FABER_HOME and FABER_VM_ROOT environment overrides are respected")
    func environmentOverrides() {
        let fakeHome = URL(fileURLWithPath: "/tmp/faber-test-home", isDirectory: true)
        let customHome = "/tmp/custom-faber-home"
        let customVMRoot = "/tmp/custom-vm-root"

        #expect(
            FaberRuntimeProfile.dev.dataDir(
                environment: ["FABER_HOME": customHome],
                homeDirectory: fakeHome
            ).path == customHome
        )
        #expect(
            FaberRuntimeProfile.dev.sharedGoldenVMRootDir(
                environment: ["FABER_VM_ROOT": customVMRoot],
                homeDirectory: fakeHome
            ).path == customVMRoot
        )
    }
}
