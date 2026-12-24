import CryptoKit
import FaberProtocol
import FaberRuntime
import Foundation
import Synchronization
import Testing

@Suite("P2a Environment Scanner, Resumable Downloads & LAN Golden Pull (#3001)")
struct P2aProvisioningAndScannerTests {
    private final class StubExecutor: RuntimeCommandExecutor, @unchecked Sendable {
        let handler: @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput
        private let recorded = Mutex<[RuntimeCommandSpec]>([])

        init(_ handler: @escaping @Sendable (RuntimeCommandSpec) -> RuntimeCommandOutput) {
            self.handler = handler
        }

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            recorded.withLock { $0.append(spec) }
            return handler(spec)
        }

        var calls: [RuntimeCommandSpec] {
            recorded.withLock { $0 }
        }
    }

    private final class StubDownloadTransport: DownloadTransport, @unchecked Sendable {
        let handler: @Sendable (URL, UInt64, DownloadCancellationToken, @Sendable (HTTPDownloadResponse) throws -> Void, @Sendable (Data) throws -> Void) throws -> Void
        private let callCount = Mutex(0)
        private let offsets = Mutex<[UInt64]>([])

        init(_ handler: @escaping @Sendable (URL, UInt64, DownloadCancellationToken, @Sendable (HTTPDownloadResponse) throws -> Void, @Sendable (Data) throws -> Void) throws -> Void) {
            self.handler = handler
        }

        func stream(
            url: URL,
            rangeStart: UInt64,
            cancellation: DownloadCancellationToken,
            onResponse: @escaping @Sendable (HTTPDownloadResponse) throws -> Void,
            onChunk: @escaping @Sendable (Data) throws -> Void
        ) throws {
            callCount.withLock { $0 += 1 }
            offsets.withLock { $0.append(rangeStart) }
            try handler(url, rangeStart, cancellation, onResponse, onChunk)
        }

        var invocations: Int { callCount.withLock { $0 } }
        var requestedOffsets: [UInt64] { offsets.withLock { $0 } }
    }

    private func tempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-p2a-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - EnvironmentScanner

    @Test("Detect-before-download marks cached runtimes ready with zero download bytes")
    func scannerDetectsExistingToolsAndCaches() throws {
        let root = try tempDir("scanner")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let home = root.appendingPathComponent("home", isDirectory: true)
        let vmRoot = root.appendingPathComponent("vms", isDirectory: true)
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let apps = root.appendingPathComponent("Applications", isDirectory: true)
        let pwCache = home.appendingPathComponent("Library/Caches/ms-playwright", isDirectory: true)
        let androidSDK = home.appendingPathComponent("Library/Android/sdk", isDirectory: true)
        let avdHome = home.appendingPathComponent(".android/avd", isDirectory: true)
        let winDir = vmRoot.appendingPathComponent("windows", isDirectory: true)

        for dir in [
            pwCache.appendingPathComponent("chromium-1140"),
            pwCache.appendingPathComponent("webkit-2080"),
            androidSDK.appendingPathComponent("platform-tools"),
            avdHome,
            winDir,
            downloads,
            apps.appendingPathComponent("DevEco-Studio.app"),
        ] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try Data("ini".utf8).write(to: avdHome.appendingPathComponent("Pixel_Test.ini"))
        let golden = winDir.appendingPathComponent(QualifiedDesktopDrivers.goldenImageName)
        try Data("golden-placeholder".utf8).write(to: golden)
        try Data("\(sha256Hex(Data("golden-placeholder".utf8)))  \(golden.lastPathComponent)\n".utf8)
            .write(to: URL(fileURLWithPath: golden.path + ".sha256"))

        let executor = StubExecutor { spec in
            if spec.executable == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            if spec.executable == "which", let tool = spec.arguments.first {
                switch tool {
                case "node", "tart", "limactl", "qemu-system-aarch64", "adb", "hdc":
                    return RuntimeCommandOutput(exitCode: 0, stdoutString: "/opt/homebrew/bin/\(tool)\n")
                default:
                    return RuntimeCommandOutput(exitCode: 1)
                }
            }
            if spec.executable == "xcode-select" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/Applications/Xcode.app/Contents/Developer\n")
            }
            if spec.executable == "xcrun" && spec.arguments == ["simctl", "list", "-j"] {
                let json = """
                {
                  "runtimes": [{"identifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-0", "version": "26.0", "isAvailable": true}],
                  "devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [{"name": "iPhone Test", "isAvailable": true}]}
                }
                """
                return RuntimeCommandOutput(exitCode: 0, stdoutString: json)
            }
            if spec.executable == "tart" && spec.arguments == ["list", "--format", "json"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "[{\"Name\": \"faber-macos\"}]")
            }
            if spec.executable == "limactl" && spec.arguments == ["list", "--json"] {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "{\"name\":\"faber-linux-gnome\"}\n")
            }
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "1.0.0\n")
        }

        let scanner = EnvironmentScanner(config: EnvironmentScannerConfig(
            executor: executor,
            homeDirectory: home,
            vmRoot: vmRoot,
            downloadsDirectory: downloads,
            applicationsDirectory: apps,
            playwrightCacheDirectories: [pwCache],
            androidSDKRoot: androidSDK,
            androidAVDHome: avdHome,
            availableDiskBytes: { 80 * (1 << 30) },
            physicalMemoryBytes: { 32 * (1 << 30) },
            isExecutable: { $0.hasSuffix("/adb") },
            clock: { "2026-12-24T06:00:00Z" }
        ))
        let report = scanner.scan()

        #expect(report.virtualizationSupported == true)
        #expect(report.totalEstimatedDownloadBytes == 0)
        for platform in ["web", "ios", "macos", "linux", "windows", "android", "harmony"] {
            #expect(report.shouldSkipDownload(for: platform), "Expected cache hit to skip download for \(platform)")
            #expect(report.estimatedDownloadBytes(for: platform) == 0)
        }
        #expect(report.missingPlatforms.isEmpty)
    }

    @Test("Scanner flags missing .sha256 sidecar as stale_cache and partial Playwright cache accurately")
    func scannerStaleAndPartialStates() throws {
        let root = try tempDir("scanner-partial")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let pwCache = root.appendingPathComponent("pw", isDirectory: true)
        let winDir = root.appendingPathComponent("vms/windows", isDirectory: true)
        try fm.createDirectory(at: pwCache.appendingPathComponent("chromium-1140"), withIntermediateDirectories: true)
        try fm.createDirectory(at: winDir, withIntermediateDirectories: true)
        try Data("unsigned-golden".utf8).write(to: winDir.appendingPathComponent(QualifiedDesktopDrivers.goldenImageName))

        let executor = StubExecutor { spec in
            if spec.executable == "which", spec.arguments.first == "node" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "/usr/local/bin/node\n")
            }
            if spec.executable == "sysctl" {
                return RuntimeCommandOutput(exitCode: 0, stdoutString: "1\n")
            }
            return RuntimeCommandOutput(exitCode: 1)
        }
        let scanner = EnvironmentScanner(config: EnvironmentScannerConfig(
            executor: executor,
            homeDirectory: root.appendingPathComponent("home"),
            vmRoot: root.appendingPathComponent("vms"),
            downloadsDirectory: root.appendingPathComponent("Downloads"),
            applicationsDirectory: root.appendingPathComponent("Applications"),
            playwrightCacheDirectories: [pwCache],
            androidSDKRoot: root.appendingPathComponent("no-sdk"),
            androidAVDHome: root.appendingPathComponent("no-avd"),
            availableDiskBytes: { 40 * (1 << 30) },
            physicalMemoryBytes: { 16 * (1 << 30) }
        ))
        let report = scanner.scan(platforms: ["web", "windows"])

        #expect(report.partialPlatforms.contains("web"))
        #expect(!report.shouldSkipDownload(for: "web"))
        #expect(report.estimatedDownloadBytes(for: "web") > 0)

        let winArtifact = try #require(report.artifacts.first { $0.id == "windows.image" })
        #expect(winArtifact.state == .staleCache)
        #expect(winArtifact.reusable == false)
    }

    // MARK: - ResumableDownloadManager

    @Test("Zero network call on verified cache hit")
    func downloadCacheHitSkipsTransport() throws {
        let root = try tempDir("dl-hit")
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("verified-image-bytes".utf8)
        let digest = sha256Hex(payload)
        let dest = root.appendingPathComponent("image.bin")
        try payload.write(to: dest)

        let transport = StubDownloadTransport { _, _, _, _, _ in
            Issue.record("Transport must not be called on verified cache hit")
        }
        let manager = ResumableDownloadManager(transport: transport, availableBytes: { _ in 50 * (1 << 30) })
        let progress = try manager.download(DownloadRequest(
            id: "img-hit",
            platform: "windows",
            url: URL(string: "https://downloads.example.test/image.bin")!,
            destinationURL: dest,
            expectedSHA256: digest,
            expectedTotalBytes: UInt64(payload.count),
            minimumFreeBytes: 1024
        ))

        #expect(progress.state == .completed)
        #expect(progress.cacheHit == true)
        #expect(progress.sha256 == digest)
        #expect(transport.invocations == 0)
    }

    @Test("Cancellation keeps .part file and resume completes via HTTP 206 Range + SHA-256 verification")
    func downloadCancelAndResume() throws {
        let root = try tempDir("dl-resume")
        defer { try? FileManager.default.removeItem(at: root) }
        let fullPayload = Data("0123456789ABCDEF-rest-of-verified-image".utf8)
        let digest = sha256Hex(fullPayload)
        let dest = root.appendingPathComponent("win11.bin")
        let partDir = root.appendingPathComponent(".downloads", isDirectory: true)
        let url = URL(string: "https://downloads.example.test/win11.bin")!
        let req = DownloadRequest(
            id: "win11-test",
            platform: "windows",
            url: url,
            destinationURL: dest,
            partDirectory: partDir,
            expectedSHA256: digest,
            expectedTotalBytes: UInt64(fullPayload.count),
            minimumFreeBytes: 1024,
            resume: true
        )

        // First attempt: delivers first 10 bytes, then cancels cleanly.
        let token = DownloadCancellationToken()
        let firstTransport = StubDownloadTransport { _, rangeStart, cancel, onResponse, onChunk in
            #expect(rangeStart == 0)
            try onResponse(HTTPDownloadResponse(statusCode: 200, contentLength: UInt64(fullPayload.count)))
            try onChunk(fullPayload.prefix(10))
            cancel.cancel()
            try onChunk(fullPayload.dropFirst(10))
        }
        let firstManager = ResumableDownloadManager(transport: firstTransport, availableBytes: { _ in 50 * (1 << 30) })
        #expect(throws: DownloadError.cancelled) {
            _ = try firstManager.download(req, cancellation: token)
        }
        let partURL = ResumableDownloadManager.partURL(for: req)
        #expect(FileManager.default.fileExists(atPath: partURL.path))
        #expect((try Data(contentsOf: partURL)).count == 10)
        #expect(!FileManager.default.fileExists(atPath: dest.path))

        // Second attempt: resumes from byte 10 via 206 Partial Content.
        let secondTransport = StubDownloadTransport { _, rangeStart, _, onResponse, onChunk in
            #expect(rangeStart == 10)
            let remainder = fullPayload.dropFirst(Int(rangeStart))
            try onResponse(HTTPDownloadResponse(
                statusCode: 206,
                contentLength: UInt64(remainder.count),
                contentRangeStart: rangeStart,
                contentRangeTotal: UInt64(fullPayload.count)
            ))
            try onChunk(Data(remainder))
        }
        let secondManager = ResumableDownloadManager(transport: secondTransport, availableBytes: { _ in 50 * (1 << 30) })
        let done = try secondManager.download(req)

        #expect(done.state == .completed)
        #expect(done.resumedFromOffset == 10)
        #expect(done.sha256 == digest)
        #expect(secondTransport.requestedOffsets == [10])
        #expect(try Data(contentsOf: dest) == fullPayload)
        #expect(FileManager.default.fileExists(atPath: dest.path + ".sha256"))
    }

    @Test("Bad SHA-256 fails closed, deletes .part file, and never promotes destination")
    func downloadRejectsBadSHAFailClosed() throws {
        let root = try tempDir("dl-bad-sha")
        defer { try? FileManager.default.removeItem(at: root) }
        let dest = root.appendingPathComponent("bad.bin")
        let partDir = root.appendingPathComponent(".downloads", isDirectory: true)
        let expected = String(repeating: "a", count: 64)
        let req = DownloadRequest(
            id: "bad-sha",
            platform: "windows",
            url: URL(string: "https://downloads.example.test/bad.bin")!,
            destinationURL: dest,
            partDirectory: partDir,
            expectedSHA256: expected,
            minimumFreeBytes: 1024
        )
        let transport = StubDownloadTransport { _, _, _, onResponse, onChunk in
            try onResponse(HTTPDownloadResponse(statusCode: 200, contentLength: 9))
            try onChunk(Data("corrupted".utf8))
        }
        let manager = ResumableDownloadManager(transport: transport, availableBytes: { _ in 50 * (1 << 30) })
        let expectedActual = sha256Hex(Data("corrupted".utf8))
        #expect(throws: DownloadError.checksumMismatch(expected: expected, actual: expectedActual)) {
            _ = try manager.download(req)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))
        #expect(!FileManager.default.fileExists(atPath: ResumableDownloadManager.partURL(for: req).path))
    }

    @Test("Download preflight enforces SHA format, HTTPS, disk headroom, and dry-run")
    func downloadPreflightGuards() throws {
        let root = try tempDir("dl-guards")
        defer { try? FileManager.default.removeItem(at: root) }
        let dest = root.appendingPathComponent("guard.bin")
        let validSHA = sha256Hex(Data("ok".utf8))
        let transport = StubDownloadTransport { _, _, _, _, _ in
            Issue.record("Transport must not run during preflight failures or dry-run")
        }

        let manager = ResumableDownloadManager(transport: transport, availableBytes: { _ in 512 })
        #expect(throws: DownloadError.invalidSHA256("not-a-sha")) {
            _ = try manager.download(DownloadRequest(
                id: "g1", platform: "windows",
                url: URL(string: "https://downloads.example.test/g")!,
                destinationURL: dest, expectedSHA256: "not-a-sha"
            ))
        }
        #expect(throws: DownloadError.insecureURL("http://downloads.example.test/g")) {
            _ = try manager.download(DownloadRequest(
                id: "g2", platform: "windows",
                url: URL(string: "http://downloads.example.test/g")!,
                destinationURL: dest, expectedSHA256: validSHA
            ))
        }
        #expect(throws: DownloadError.insufficientDiskSpace(available: 512, required: 2048)) {
            _ = try manager.download(DownloadRequest(
                id: "g3", platform: "windows",
                url: URL(string: "https://downloads.example.test/g")!,
                destinationURL: dest, expectedSHA256: validSHA,
                expectedTotalBytes: 1024, minimumFreeBytes: 1024
            ))
        }

        let richManager = ResumableDownloadManager(transport: transport, availableBytes: { _ in 50 * (1 << 30) })
        let planned = try richManager.download(DownloadRequest(
            id: "g4", platform: "windows",
            url: URL(string: "https://downloads.example.test/g")!,
            destinationURL: dest, expectedSHA256: validSHA,
            expectedTotalBytes: 1024, minimumFreeBytes: 1024, dryRun: true
        ))
        #expect(planned.state == .planned)
        #expect(transport.invocations == 0)
    }

    // MARK: - LANGoldenCachePuller

    @Test("LAN golden pull short-circuits on cache hit, verifies SHA-256, and rejects tampered pulls")
    func lanGoldenCachePuller() throws {
        let root = try tempDir("lan-pull")
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("lan-verified-qcow2-zst".utf8)
        let digest = sha256Hex(payload)
        let dest = root.appendingPathComponent("vms/windows/win11-arm64.qcow2.zst")
        let source = LANGoldenCacheSource(
            host: "peer-a.example.test",
            remotePath: "/srv/faber/win11-arm64.qcow2.zst",
            expectedSHA256: digest
        )

        // Dry-run executes zero SSH/SCP commands.
        let dryExec = StubExecutor { _ in RuntimeCommandOutput(exitCode: 0) }
        let dryReceipt = try LANGoldenCachePuller(executor: dryExec).pull(source: source, to: dest, dryRun: true)
        #expect(dryReceipt.ok && dryReceipt.dryRun)
        #expect(dryReceipt.command?.contains("BatchMode=yes") == true)
        #expect(dryExec.calls.isEmpty)

        // Tampered payload rejected fail-closed and .part removed.
        let badExec = StubExecutor { spec in
            if let localPart = spec.arguments.last {
                try? Data("tampered".utf8).write(to: URL(fileURLWithPath: localPart))
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        #expect(throws: DownloadError.checksumMismatch(expected: digest, actual: sha256Hex(Data("tampered".utf8)))) {
            _ = try LANGoldenCachePuller(executor: badExec).pull(source: source, to: dest)
        }
        #expect(!FileManager.default.fileExists(atPath: dest.path))

        // Valid payload succeeds and writes .sha256 sidecar.
        let goodExec = StubExecutor { spec in
            if let localPart = spec.arguments.last {
                try? payload.write(to: URL(fileURLWithPath: localPart))
            }
            return RuntimeCommandOutput(exitCode: 0)
        }
        let okReceipt = try LANGoldenCachePuller(executor: goodExec).pull(source: source, to: dest)
        #expect(okReceipt.ok && !okReceipt.cacheHit && okReceipt.sha256 == digest)
        #expect(FileManager.default.fileExists(atPath: dest.path + ".sha256"))

        // Second pull hits local cache with zero SSH/SCP calls.
        let hitExec = StubExecutor { _ in
            Issue.record("Must not invoke scp on verified local golden cache hit")
            return RuntimeCommandOutput(exitCode: 1)
        }
        let hitReceipt = try LANGoldenCachePuller(executor: hitExec).pull(source: source, to: dest)
        #expect(hitReceipt.ok && hitReceipt.cacheHit)
        #expect(hitExec.calls.isEmpty)
    }

    @Test("TargetProvisioner plans lan-ssh-golden pull for SSH runners without breaking local cache")
    func targetProvisionerPlansSSHGoldenPull() throws {
        let root = try tempDir("tp-ssh-golden")
        defer { try? FileManager.default.removeItem(at: root) }
        let runners = root.appendingPathComponent("runners.json")
        let digest = sha256Hex(Data("remote-golden".utf8))
        let doc: [String: Any] = [
            "schemaVersion": "1.0",
            "runners": [
                "windows": [
                    "transport": "ssh",
                    "host": "peer-win.example.test",
                    "goldenCache": "/srv/faber/win11-arm64.qcow2.zst",
                    "goldenSHA256": digest,
                ],
            ],
        ]
        try JSONSerialization.data(withJSONObject: doc).write(to: runners)
        let executor = StubExecutor { _ in
            Issue.record("Dry-run TargetProvisioner must not invoke SSH/SCP")
            return RuntimeCommandOutput(exitCode: 1)
        }
        let provisioner = TargetProvisioner(
            executor: executor,
            vmRoot: root.appendingPathComponent("vms"),
            downloadsDirectory: root.appendingPathComponent("Downloads"),
            runnersConfigURL: runners,
            availableBytes: { 80 * (1 << 30) }
        )
        let receipt = provisioner.provision(platform: "windows", execute: false)
        #expect(receipt.source == "lan-ssh-golden")
        #expect(receipt.status == "planned")
        #expect(receipt.sha256 == digest)
        #expect(receipt.steps.contains { $0.id == "lan-ssh-pull" })
    }
}
