import FaberProtocol
@testable import FaberRuntime
import Foundation
import Testing

@Suite("PlatformCapabilityMetadata & FaberPaths")
struct PlatformCapabilityAndPathsTests {
    @Test("Metadata table covers all 7 platforms uniquely")
    func allSevenPlatformsCovered() {
        #expect(PlatformCapabilityMetadata.all.count == 7)
        let liveSet = Set(PlatformCapabilityMetadata.all.map(\.platform))
        let faberSet = Set(PlatformCapabilityMetadata.all.map(\.faberPlatform))
        #expect(liveSet == Set(LivePlatform.allCases))
        #expect(faberSet == Set(FaberPlatform.allCases))
        #expect(PlatformCapabilityMetadata.localVMPlatforms == [.macos, .linux, .windows])
    }

    @Test("Back key resolution and log header filtering follow canonical table")
    func backKeyAndLogHeaders() {
        let linux = PlatformCapabilityMetadata.descriptor(for: LivePlatform.linux)
        let windows = PlatformCapabilityMetadata.descriptor(for: LivePlatform.windows)
        let android = PlatformCapabilityMetadata.descriptor(for: LivePlatform.android)
        let harmony = PlatformCapabilityMetadata.descriptor(for: LivePlatform.harmony)
        let ios = PlatformCapabilityMetadata.descriptor(for: LivePlatform.ios)

        #expect(linux.resolvedBackKey(for: .key(name: "back")) == .key(name: "XF86Back"))
        #expect(windows.resolvedBackKey(for: .key(name: "back")) == .key(name: "BrowserBack"))
        #expect(android.resolvedBackKey(for: .key(name: "back")) == .key(name: "KEYCODE_BACK"))
        #expect(harmony.resolvedBackKey(for: .key(name: "back")) == .key(name: "Back"))
        #expect(linux.resolvedBackKey(for: .key(name: "Enter")) == .key(name: "Enter"))

        #expect(android.isLogHeaderLine("--------- beginning of main"))
        #expect(!android.isLogHeaderLine("12345.678 I/App: ready"))
        #expect(ios.isLogHeaderLine("Filtering the log data using predicate"))
        #expect(ios.isLogHeaderLine("--------"))
        #expect(!ios.isLogHeaderLine("2026-01-01 00:00:00.000 Df app[123:456] ok"))
    }

    @Test("FaberPaths derives consistent subpaths under a custom vmRoot")
    func faberPathsSubpaths() {
        let customRoot = URL(fileURLWithPath: "/tmp/faber-test-vms", isDirectory: true)
        #expect(FaberPaths.vmPlatformDirectory(.macos, vmRoot: customRoot).path == "/tmp/faber-test-vms/macos")
        #expect(FaberPaths.mailboxDirectory(vmName: "faber-macos", vmRoot: customRoot).path == "/tmp/faber-test-vms/mailboxes/faber-macos")
        #expect(FaberPaths.liveSessionsFileURL.lastPathComponent == "live-sessions.json")
        #expect(FaberPaths.liveWallStateFileURL.lastPathComponent == "live-wall-state.json")
        #expect(FaberPaths.webDaemonDirectory.lastPathComponent == "web-daemon")
    }
}
