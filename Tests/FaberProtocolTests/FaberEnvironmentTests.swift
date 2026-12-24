import Foundation
import Testing
@testable import FaberProtocol

@Suite("FaberEnvironment Single Path Authority & Test Isolation")
struct FaberEnvironmentTests {
    @Test("Active test process is automatically detected and isolated from real user home")
    func testProcessIsIsolated() {
        #expect(FaberEnvironment.isTestProcess == true)

        let env = FaberEnvironment.resolve(
            profile: .stable,
            environment: [:],
            explicitHomeDirectory: nil,
            isTestProcess: true
        )
        let testRoot = FaberEnvironment.ephemeralTestRootDirectory.path
        #expect(env.isTestIsolated == true)
        #expect(env.dataDir.path.hasPrefix(testRoot))
        #expect(env.configDir.path.hasPrefix(testRoot))
        #expect(env.logsDir.path.hasPrefix(testRoot))
        #expect(env.stateDir.path.hasPrefix(testRoot))
        #expect(env.daemonDir.path.hasPrefix(testRoot))
        #expect(env.cacheDir.path.hasPrefix(testRoot))
        #expect(env.vmRootDir.path.hasPrefix(testRoot))
        #expect(env.sharedGoldenVMRootDir.path.hasPrefix(testRoot))
        #expect(env.webDaemonDir.path.hasPrefix(testRoot))
        #expect(env.liveSessionsURL.path.hasPrefix(testRoot))
        #expect(env.liveWallStateURL.path.hasPrefix(testRoot))
        #expect(env.workbenchStateURL.path.hasPrefix(testRoot))
        #expect(env.onboardingStateURL.path.hasPrefix(testRoot))
        #expect(env.iconCompareStateURL.path.hasPrefix(testRoot))
        #expect(env.studioSessionDir.path.hasPrefix(testRoot))
        #expect(env.appleIconCacheDir.path.hasPrefix(testRoot))
        #expect(env.runnersConfigURL.path.hasPrefix(testRoot))
        #expect(env.aiProvidersURL.path.hasPrefix(testRoot))
        #expect(env.bladesDir.path.hasPrefix(testRoot))
        #expect(env.trustedBladesURL.path.hasPrefix(testRoot))
        #expect(env.radarObjectsURL.path.hasPrefix(testRoot))
        #expect(env.sshControlDirectory.path.hasPrefix(testRoot))
        #expect(env.pinsURL.path.hasPrefix(testRoot))
        #expect(env.legacyRunnersConfigURL == nil)
        #expect(env.legacyIconCompareStateURL == nil)
        #expect(FaberEnvironment.userLaunchAgentsDirectory.path.hasPrefix(testRoot))
        #expect(FaberEnvironment.defaultUserDefaults !== UserDefaults.standard)
    }

    @Test("detectTestProcess recognizes XCTest, Swift Testing, and runner basenames")
    func detectTestProcessVariants() {
        #expect(FaberEnvironment.detectTestProcess(environment: ["XCTestConfigurationFilePath": "/tmp/a.xctestconfiguration"], arguments: ["/usr/bin/faber"]) == true)
        #expect(FaberEnvironment.detectTestProcess(environment: ["SWIFT_TESTING_ENABLED": "1"], arguments: ["/usr/bin/faber"]) == true)
        #expect(FaberEnvironment.detectTestProcess(environment: [:], arguments: ["/usr/libexec/swiftpm-testing-helper"]) == true)
        #expect(FaberEnvironment.detectTestProcess(environment: [:], arguments: ["/usr/bin/xctest"]) == true)
        #expect(FaberEnvironment.detectTestProcess(environment: [:], arguments: ["/tmp/FaberPackageTests.xctest/Contents/MacOS/FaberPackageTests"]) == true)
        #expect(FaberEnvironment.detectTestProcess(environment: [:], arguments: ["/usr/local/bin/faber"]) == false)
    }

    @Test("FABER_HOME contains config, cache, session, ai-providers, and runners without escaping")
    func faberHomeContainment() {
        let customHome = "/tmp/faber-wave1-root/profile"
        let env = FaberEnvironment.resolve(
            profile: .stable,
            environment: ["FABER_HOME": customHome],
            explicitHomeDirectory: nil,
            isTestProcess: false
        )
        #expect(env.hasExplicitHomeOverride == true)
        #expect(env.dataDir.path == customHome)
        #expect(env.configDir.path == "\(customHome)/config")
        #expect(env.runnersConfigURL.path == "\(customHome)/config/runners.json")
        #expect(env.aiProvidersURL.path == "\(customHome)/config/ai-providers.json")
        #expect(!env.aiProvidersURL.path.contains(".config/faber"))
        #expect(env.bladesDir.path == "\(customHome)/config/blades")
        #expect(env.trustedBladesURL.path == "\(customHome)/trusted-blades.json")
        #expect(env.studioSessionDir.path == "\(customHome)/session")
        #expect(env.appleIconCacheDir.path == "\(customHome)/cache/icon-cache")
        #expect(env.sharedGoldenVMRootDir.path == "\(customHome)/vms")
        #expect(env.sshControlDirectory.path == "\(customHome)/ssh")
        #expect(env.legacyRunnersConfigURL == nil)
        #expect(env.legacyIconCompareStateURL == nil)

        let otherRoot = URL(fileURLWithPath: "/tmp/faber-wave1-other/daemon", isDirectory: true)
        #expect(env.aiProvidersURL(forDataDir: otherRoot, environment: [:]).path == "/tmp/faber-wave1-other/daemon/config/ai-providers.json")
        #expect(env.runnersConfigURL(forDataDir: otherRoot, environment: [:]).path == "/tmp/faber-wave1-other/daemon/config/runners.json")
    }

    @Test("Dev and stable profiles isolate config, cache, session, blades, icon-compare, and ssh")
    func devStableProfileSeparation() {
        let fakeHome = URL(fileURLWithPath: "/tmp/faber-fake-home", isDirectory: true)
        let stable = FaberEnvironment.resolve(profile: .stable, environment: [:], explicitHomeDirectory: fakeHome, isTestProcess: false)
        let dev = FaberEnvironment.resolve(profile: .dev, environment: [:], explicitHomeDirectory: fakeHome, isTestProcess: false)

        #expect(stable.dataDir != dev.dataDir)
        #expect(stable.configDir != dev.configDir)
        #expect(stable.runnersConfigURL != dev.runnersConfigURL)
        #expect(stable.aiProvidersURL != dev.aiProvidersURL)
        #expect(stable.bladesDir != dev.bladesDir)
        #expect(stable.studioSessionDir != dev.studioSessionDir)
        #expect(stable.appleIconCacheDir != dev.appleIconCacheDir)
        #expect(!stable.appleIconCacheDir.path.contains("com.lixiaolai.faber"))
        #expect(stable.iconCompareStateURL != dev.iconCompareStateURL)
        #expect(stable.sshControlDirectory != dev.sshControlDirectory)
        #expect(dev.legacyRunnersConfigURL == nil)
        #expect(dev.legacyIconCompareStateURL == nil)
    }

    @Test("XDG_CONFIG_HOME and FABER_CONFIG_HOME enable stable legacy read fallback only on stable production")
    func xdgAndLegacyFallback() {
        let xdg = FaberEnvironment.resolve(
            profile: .stable,
            environment: ["XDG_CONFIG_HOME": "/tmp/faber-xdg"],
            explicitHomeDirectory: nil,
            isTestProcess: false
        )
        #expect(xdg.configDir.path == "/tmp/faber-xdg/faber")
        #expect(xdg.runnersConfigURL.path == "/tmp/faber-xdg/faber/runners.json")
        #expect(xdg.legacyRunnersConfigURL?.lastPathComponent == "runners.json")

        let cfgOverride = FaberEnvironment.resolve(
            profile: .stable,
            environment: ["FABER_CONFIG_HOME": "/tmp/faber-cfg", "XDG_CONFIG_HOME": "/tmp/faber-xdg"],
            explicitHomeDirectory: nil,
            isTestProcess: false
        )
        #expect(cfgOverride.configDir.path == "/tmp/faber-cfg")

        let devXdg = FaberEnvironment.resolve(
            profile: .dev,
            environment: ["XDG_CONFIG_HOME": "/tmp/faber-xdg"],
            explicitHomeDirectory: nil,
            isTestProcess: false
        )
        #expect(devXdg.configDir.path == "/tmp/faber-xdg/faber-dev")
        #expect(devXdg.legacyRunnersConfigURL == nil)
    }
}
