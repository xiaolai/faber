import FaberRuntime
import Foundation
import Testing
@testable import FaberCLI

private struct MockWindowsISOTransport: WindowsISOHTTPTransport {
    let onGet: @Sendable (URL, [String: String]) throws -> WindowsISOHTTPResponse
    let onHead: @Sendable (URL, [String: String]) throws -> WindowsISOHTTPResponse
    let onDownload: @Sendable (URL, [String: String], URL) throws -> Void

    init(
        onGet: @escaping @Sendable (URL, [String: String]) throws -> WindowsISOHTTPResponse,
        onHead: @escaping @Sendable (URL, [String: String]) throws -> WindowsISOHTTPResponse,
        onDownload: @escaping @Sendable (URL, [String: String], URL) throws -> Void = { _, _, dst in
            try Data("FAKE-WIN11-ARM64-ISO".utf8).write(to: dst)
        }
    ) {
        self.onGet = onGet
        self.onHead = onHead
        self.onDownload = onDownload
    }

    func get(url: URL, headers: [String: String]) throws -> WindowsISOHTTPResponse {
        try onGet(url, headers)
    }

    func head(url: URL, headers: [String: String]) throws -> WindowsISOHTTPResponse {
        try onHead(url, headers)
    }

    func download(url: URL, headers: [String: String], to destinationURL: URL) throws {
        try onDownload(url, headers, destinationURL)
    }
}

@Suite("Task #1949: Official Microsoft Win11 ARM64 ISO Auto-Fetch & HarmonyOS GUI-Only Guard")
struct WindowsISOAndHarmonyGuardTests {
    // MARK: - WindowsISOResolver Unit Tests

    @Test("WindowsISOResolver parses official Eval Center ARM64 fwlink and pins trusted Microsoft CDN hosts")
    func evalCenterParsingAndHostPinning() throws {
        let sampleHTML = """
        <a aria-label="x64 or AMD64 edition - Download ISO" href="https://go.microsoft.com/fwlink/?linkid=2270353&amp;clcid=0x409">x64</a>
        <a aria-label="ARM64 edition - Download ISO – IoT Enterprise LTSC ARM64 edition" href="https://go.microsoft.com/fwlink/?linkid=2269595&amp;clcid=0x409&amp;culture=en-us&amp;country=us">ARM64</a>
        """
        let parsed = WindowsISOResolver.parseARM64FwlinkFromEvalCenterHTML(sampleHTML)
        #expect(parsed?.absoluteString == "https://go.microsoft.com/fwlink/?linkid=2269595&clcid=0x409&culture=en-us&country=us")

        // Trusted official Microsoft hosts
        #expect(WindowsISOResolver.isTrustedMicrosoftDownloadHost("software-static.download.prss.microsoft.com"))
        #expect(WindowsISOResolver.isTrustedMicrosoftDownloadHost("software.download.prss.microsoft.com"))
        #expect(WindowsISOResolver.isTrustedMicrosoftDownloadHost("download.microsoft.com"))

        // Untrusted third-party / spoofed hosts strictly rejected
        #expect(!WindowsISOResolver.isTrustedMicrosoftDownloadHost("evil.example.com"))
        #expect(!WindowsISOResolver.isTrustedMicrosoftDownloadHost("software.download.prss.microsoft.com.evil.org"))
        #expect(!WindowsISOResolver.isTrustedMicrosoftDownloadHost("mirror-iso.example.net"))
    }

    @Test("WindowsISOResolver resolves official Microsoft prss CDN URL, rejects untrusted redirects, and caches downloads")
    func resolveRejectUntrustedAndCacheDownload() throws {
        let cdnURL = URL(string: "https://software-static.download.prss.microsoft.com/dbazure/998969d5/26100.1742.240906-0331.ge_release_svc_refresh_CLIENT_IOT_LTSC_EVAL_A64FRE_en-us.iso")!
        final class Counter: @unchecked Sendable {
            var downloads = 0
        }
        let counter = Counter()

        let mockTransport = MockWindowsISOTransport(
            onGet: { url, _ in
                WindowsISOHTTPResponse(
                    statusCode: 200,
                    finalURL: url,
                    body: Data(#"<a aria-label="ARM64 edition - Download ISO" href="https://go.microsoft.com/fwlink/?linkid=2269595&amp;clcid=0x409">ARM64</a>"#.utf8)
                )
            },
            onHead: { _, _ in
                WindowsISOHTTPResponse(
                    statusCode: 200,
                    finalURL: cdnURL,
                    headers: [
                        "Content-Length": "20",
                        "Content-Type": "application/octet-stream",
                        "ETag": "\"0xABC123\"",
                        "Last-Modified": "Wed, 12 Feb 2025 15:52:26 GMT",
                    ]
                )
            },
            onDownload: { _, _, dst in
                counter.downloads += 1
                try Data(repeating: 0x57, count: 20).write(to: dst)
            }
        )

        let resolver = WindowsISOResolver(transport: mockTransport)
        let resolution = try resolver.resolveOfficialARM64ISO()
        #expect(resolution.httpStatus == 200)
        #expect(resolution.verifiedOfficialMicrosoftHost == true)
        #expect(resolution.downloadURL == cdnURL.absoluteString)
        #expect(resolution.fileName == "26100.1742.240906-0331.ge_release_svc_refresh_CLIENT_IOT_LTSC_EVAL_A64FRE_en-us.iso")
        #expect(resolution.contentLength == 20)
        #expect(resolution.etag == "\"0xABC123\"")

        // First download fetches; second reuses cached file with matching Content-Length
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-winiso-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let firstPath = try resolver.downloadISO(resolution, into: tmpDir)
        #expect(FileManager.default.fileExists(atPath: firstPath.path))
        #expect(counter.downloads == 1)

        let secondPath = try resolver.downloadISO(resolution, into: tmpDir)
        #expect(secondPath == firstPath)
        #expect(counter.downloads == 1)

        // Untrusted redirect host is strictly rejected
        let evilTransport = MockWindowsISOTransport(
            onGet: { url, _ in WindowsISOHTTPResponse(statusCode: 404, finalURL: url) },
            onHead: { _, _ in
                WindowsISOHTTPResponse(
                    statusCode: 200,
                    finalURL: URL(string: "https://untrusted-mirror.example.com/win11.iso")!
                )
            }
        )
        let evilResolver = WindowsISOResolver(transport: evilTransport)
        #expect(throws: LiveRuntimeError.self) {
            _ = try evilResolver.resolveOfficialARM64ISO()
        }
    }

    @Test("LocalVMManager wires --resolve-only, auto-fetch ISO, --iso override, and CLIParser flags")
    func localVMManagerWindowsISOFlowAndCLIParser() throws {
        // 1. CLIParser parses --resolve-only, --dry-run, --no-fetch, and --iso
        let resolveCmd = try CLIParser.parse(["vm", "setup", "windows", "--resolve-only", "--json"])
        if case .vm(.setup(let p, _, let img, _, _, _, let resolveOnly, let noFetch, _, let json)) = resolveCmd {
            #expect(p == .windows && img == nil && resolveOnly == true && noFetch == false && json == true)
        } else {
            Issue.record("Expected .vm(.setup) with resolveOnly=true")
        }

        let dryRunCmd = try CLIParser.parse(["vm", "setup", "windows", "--dry-run", "--iso", "/tmp/local.iso", "--no-fetch"])
        if case .vm(.setup(let p, _, let img, _, _, _, let resolveOnly, let noFetch, _, let json)) = dryRunCmd {
            #expect(p == .windows && img == "/tmp/local.iso" && resolveOnly == true && noFetch == true && json == false)
        } else {
            Issue.record("Expected .vm(.setup) with dry-run + --iso + --no-fetch")
        }

        // 2. LocalVMManager --resolve-only & auto-fetch end-to-end in isolated temp vmRoot
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-winvm-fetch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let cdnURL = URL(string: "https://software-static.download.prss.microsoft.com/dbazure/test/Win11_24H2_A64FRE_en-us.iso")!
        let mockTransport = MockWindowsISOTransport(
            onGet: { url, _ in WindowsISOHTTPResponse(statusCode: 503, finalURL: url) }, // triggers fallback fwlink cleanly
            onHead: { _, _ in
                WindowsISOHTTPResponse(
                    statusCode: 200,
                    finalURL: cdnURL,
                    headers: ["Content-Length": "32", "Content-Type": "application/octet-stream"]
                )
            },
            onDownload: { _, _, dst in
                try Data(repeating: 0x41, count: 32).write(to: dst)
            }
        )
        let mockExec = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" {
                let tool = spec.arguments.first ?? ""
                if ["qemu-system-aarch64", "qemu-img"].contains(tool) {
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/\(tool)\n")
                }
                return RuntimeCommandOutput(exitCode: 127)
            }
            if bin == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if bin == "qemu-img", spec.arguments.first == "create", spec.arguments.count >= 4 {
                try? Data(repeating: 0, count: 512).write(to: URL(fileURLWithPath: spec.arguments[3]))
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let manager = LocalVMManager(
            executor: mockExec,
            vmRootDirectory: tmpRoot,
            windowsISOResolver: WindowsISOResolver(transport: mockTransport)
        )

        // Resolve-only does not create disk or download ISO
        let resolvedReceipt = try manager.setup(platform: .windows, resolveOnly: true)
        #expect(resolvedReceipt.ok)
        #expect(resolvedReceipt.state == "resolved")
        #expect(resolvedReceipt.isoResolution?.downloadURL == cdnURL.absoluteString)
        #expect(!FileManager.default.fileExists(atPath: tmpRoot.appendingPathComponent("windows/faber-windows.qcow2").path))

        // Auto-fetch downloads ISO, creates qcow2 disk, writes config with isoPath, and status reports provisioned=true
        let fetchReceipt = try manager.setup(platform: .windows, fetchISO: true)
        #expect(fetchReceipt.ok)
        #expect(fetchReceipt.state == "provisioned")
        #expect(fetchReceipt.isoResolution?.fileName == "Win11_24H2_A64FRE_en-us.iso")
        let isoFile = tmpRoot.appendingPathComponent("windows/Win11_24H2_A64FRE_en-us.iso")
        #expect(FileManager.default.fileExists(atPath: isoFile.path))

        let status = manager.status()
        let winStatus = status.vms.first(where: { $0.platform == .windows })
        #expect(winStatus?.provisioned == true)
        #expect(winStatus?.details?.contains("Win11_24H2_A64FRE_en-us.iso") == true)
    }

    // MARK: - HarmonyOS Pre-6.1 GUI-Only Emulator Guard Tests

    @Test("HarmonyOSLiveAdapter parses sdk-pkg.json and refuses GUI-only pre-6.1 Emulator launch with actionable remediation")
    func harmonyGUIOnlyEmulatorGuard() throws {
        let sampleSDKPkg = Data("""
        {
          "meta": { "version": "1.0.0" },
          "data": { "displayName": "Emulator", "version": "5.0.3.405" }
        }
        """.utf8)
        #expect(HarmonyOSLiveAdapter.parseEmulatorSDKPackageVersion(sampleSDKPkg) == "5.0.3.405")
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "Emulator: Unknown option 'version'.", sdkPackageVersion: nil))
        #expect(!HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: nil, sdkPackageVersion: "5.0.3.405"))
        #expect(HarmonyOSLiveAdapter.isHeadlessCLISupported(versionOutput: "6.1.0", sdkPackageVersion: "6.1.0.100"))

        // Mock DevEco 5.0.3.405 environment: hdc present ([Empty]), Emulator rejects -version/-list
        final class LaunchSpy: @unchecked Sendable {
            var attemptedStart = false
        }
        let spy = LaunchSpy()
        let mock = MockCommandExecutor { spec in
            let bin = URL(fileURLWithPath: spec.executable).lastPathComponent
            if bin == "which" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/deveco/bin/\(spec.arguments.first ?? "hdc")\n")
            }
            if bin == "hdc" && spec.arguments == ["-v"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "Ver: 3.0.0b\n")
            }
            if bin == "hdc" && spec.arguments == ["list", "targets"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "[Empty]\n")
            }
            if bin == "Emulator" && spec.arguments == ["-version"] {
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "Emulator: Unknown option 'version'.\n")
            }
            if bin == "Emulator" && (spec.arguments.contains("-start") || spec.arguments.contains("-hvd")) {
                spy.attemptedStart = true
                return RuntimeCommandOutput(exitCode: 1, stdoutString: "", stderrString: "GUI dialog")
            }
            return RuntimeCommandOutput(exitCode: 0)
        }

        let adapter = HarmonyOSLiveAdapter(executor: mock, emulatorBootWaitMilliseconds: 0)
        let cap = adapter.probe(host: nil)
        #expect(cap.platform == LivePlatform.harmony)
        #expect(cap.available == false)
        #expect(cap.notes?.contains("GUI-only") == true)
        #expect(cap.notes?.contains("6.1+") == true)
        #expect(cap.tools.first(where: { $0.tool == "Emulator" })?.version?.contains("GUI-only") == true)

        // start() and capture() refuse to spawn GUI-only Emulator
        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.start(options: LiveStartOptions())
        }
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-harmony-guard-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tmpOut) }
        #expect(throws: LiveRuntimeError.self) {
            _ = try adapter.capture(outputPath: tmpOut.path, session: nil)
        }
        #expect(spy.attemptedStart == false)
    }
}
