import FaberConformance
import FaberProtocol
@testable import FaberRuntime
import Foundation
import Synchronization
import Testing

@Suite("Wave B: CaptureMatrixRunner parallel platforms & AppleNativeAuditDriver streaming")
struct WaveBRuntimePerfTests {
    private static let tinyPNG = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    )!

    private struct NoopExecutor: RuntimeCommandExecutor {
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            RuntimeCommandOutput(exitCode: 0, stdoutString: "ok\n")
        }
    }

    private final class StubAdapter: LiveSurfaceAdapter, @unchecked Sendable {
        let platform: LivePlatform
        let isImplemented: Bool = true
        private let delaySeconds: TimeInterval
        private let recorded = Mutex<[String]>([])
        private let globalTracker: ConcurrencyTracker
        private let platformInFlight = Mutex<(current: Int, max: Int)>((0, 0))

        init(platform: LivePlatform, delaySeconds: TimeInterval, globalTracker: ConcurrencyTracker) {
            self.platform = platform
            self.delaySeconds = delaySeconds
            self.globalTracker = globalTracker
        }

        var recordedPaths: [String] { recorded.withLock { $0 } }
        var maxPerPlatformConcurrency: Int { platformInFlight.withLock { $0.max } }

        func probe(host: String?) -> LiveCapabilityStatus {
            LiveCapabilityStatus(
                platform: platform,
                tier: 1,
                available: true,
                implemented: true,
                host: host ?? "local",
                tools: []
            )
        }

        func start(options: LiveStartOptions) throws -> LiveSession {
            LiveSession(
                sessionId: "stub-\(platform.rawValue)",
                platform: platform,
                device: "dev-\(platform.rawValue)",
                posture: nil,
                host: "local",
                status: "running",
                startedAt: "2026-12-29T00:00:00Z"
            )
        }

        func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: platform, sessionId: sessionId, action: "stop", detail: "ok")
        }

        func navigate(
            route: RouteDefinition,
            deepLink: String,
            fixture: String?,
            theme: LiveTheme?,
            session: LiveSession?
        ) throws -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: platform, sessionId: session?.sessionId, action: "navigate", detail: "ok")
        }

        func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: platform, sessionId: session?.sessionId, action: action.actionName, detail: "ok")
        }

        func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
            globalTracker.enter()
            platformInFlight.withLock {
                $0.current += 1
                if $0.current > $0.max { $0.max = $0.current }
            }
            defer {
                platformInFlight.withLock { $0.current -= 1 }
                globalTracker.leave()
            }
            if delaySeconds > 0 {
                Thread.sleep(forTimeInterval: delaySeconds)
            }
            recorded.withLock { $0.append(outputPath) }
            try WaveBRuntimePerfTests.tinyPNG.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
            return LiveCaptureReceipt(
                ok: true,
                platform: platform,
                outputPath: outputPath,
                bytes: WaveBRuntimePerfTests.tinyPNG.count
            )
        }
    }

    private final class ConcurrencyTracker: Sendable {
        private let state = Mutex<(current: Int, max: Int)>((0, 0))
        var maxConcurrent: Int { state.withLock { $0.max } }
        func enter() {
            state.withLock {
                $0.current += 1
                if $0.current > $0.max { $0.max = $0.current }
            }
        }
        func leave() {
            state.withLock { $0.current -= 1 }
        }
    }

    @Test("CaptureMatrixRunner parallelizes across platforms while preserving deterministic output order")
    func parallelPlatformsPreserveDeterministicOrder() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-matrix-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let tracker = ConcurrencyTracker()
        let webAdapter = StubAdapter(platform: .web, delaySeconds: 0.08, globalTracker: tracker)
        let androidAdapter = StubAdapter(platform: .android, delaySeconds: 0.08, globalTracker: tracker)
        let runnerRegistry = RunnerProfileRegistry(configURL: tmp.appendingPathComponent("runners.json"))
        let store = LiveSessionStore(sessionsFileURL: tmp.appendingPathComponent("sessions.json"), runnerRegistry: runnerRegistry)
        let wall = LiveWallStateStore(fileURL: tmp.appendingPathComponent("wall.json"))
        let registry = LiveRunnerRegistry(
            executor: NoopExecutor(),
            adapters: [.web: webAdapter, .android: androidAdapter],
            runnerRegistry: runnerRegistry,
            sessionStore: store,
            liveWallStateStore: wall
        )
        let runner = CaptureMatrixRunner(registry: registry, sessionStore: store, liveWallStateStore: wall, grader: GraderBridge())

        let manifest = RouteManifest(
            app: "WaveBDemo",
            deepLinkScheme: "waveb",
            routes: [
                RouteDefinition(id: "home", title: "Home", group: "main", deepLink: "waveb://home", fixtures: [], platforms: [.web, .android]),
                RouteDefinition(id: "settings", title: "Settings", group: "main", deepLink: "waveb://settings", fixtures: [], platforms: [.web, .android]),
            ]
        )

        let report = try runner.captureMatrix(
            manifest: manifest,
            routeSelector: "all",
            platforms: [.web, .android],
            themes: [.light, .dark],
            outputDirectory: tmp.appendingPathComponent("out", isDirectory: true),
            navigate: { _, routeId, platform, _, _, _, _, _, _, _, _, _, sessionId, _ in
                LiveActionReceipt(ok: true, platform: platform, sessionId: sessionId, action: "navigate:\(routeId)", detail: "ok")
            }
        )

        #expect(report.ok)
        #expect(report.captures.count == 8)
        // Deterministic ordering: all .web cells first (in route x theme order), then all .android cells.
        let orderedKeys = report.captures.map { "\($0.platform.rawValue)/\($0.routeId ?? "")/\($0.theme?.rawValue ?? "")" }
        #expect(orderedKeys == [
            "web/home/light",
            "web/home/dark",
            "web/settings/light",
            "web/settings/dark",
            "android/home/light",
            "android/home/dark",
            "android/settings/light",
            "android/settings/dark",
        ])
        // Each platform executed its own 4 cells serially while platforms overlapped concurrently.
        #expect(webAdapter.recordedPaths.count == 4)
        #expect(androidAdapter.recordedPaths.count == 4)
        #expect(tracker.maxConcurrent >= 2)
        #expect(webAdapter.maxPerPlatformConcurrency == 1)
        #expect(androidAdapter.maxPerPlatformConcurrency == 1)
    }

    @Test("AppleNativeAuditDriver excludes heavy build artifacts and streams tar to stdout")
    func appleRemoteSyncExcludesAndStreamingTar() {
        for expected in ["core/target", "runtime/target", ".pytest_cache", "*.xcresult"] {
            #expect(AppleNativeAuditDriver.remoteSyncExcludes.contains(expected))
        }
        let args = AppleNativeAuditDriver.tarSyncArguments(localRoot: URL(fileURLWithPath: "/tmp/demo"), archivePath: "-")
        #expect(args.contains("-czf"))
        #expect(args.contains("-"))
        #expect(args.contains("--exclude=core/target"))
        #expect(args.contains("--exclude=runtime/target"))
    }

    @Test("SafeSubprocess.runPipeline streams multi-chunk data, handles early consumer exit, and cleans up on timeout")
    func safeSubprocessRunPipelineBehavior() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wb-pipe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        // 1. Multi-chunk (>256 KiB) successful stream transfer.
        let src = tmp.appendingPathComponent("src.bin")
        let dst = tmp.appendingPathComponent("dst.bin")
        let payload = Data((0..<(300 * 1024)).map { UInt8(($0 * 31 + 7) & 0xFF) })
        try payload.write(to: src)
        let ok = try SafeSubprocess.runPipeline(
            producerExecutable: URL(fileURLWithPath: "/bin/cat"),
            producerArguments: [src.path],
            consumerExecutable: URL(fileURLWithPath: "/bin/sh"),
            consumerArguments: ["-c", "cat > \"$1\"", "--", dst.path],
            timeout: 10.0
        )
        #expect(!ok.timedOut)
        #expect(ok.producerExit == 0)
        #expect(ok.consumerExit == 0)
        #expect(try Data(contentsOf: dst) == payload)

        // 2. Early consumer exit closes pipe cleanly without hanging producer.
        let early = try SafeSubprocess.runPipeline(
            producerExecutable: URL(fileURLWithPath: "/bin/sh"),
            producerArguments: ["-c", "cat \"$1\"; exit 0", "--", src.path],
            consumerExecutable: URL(fileURLWithPath: "/bin/sh"),
            consumerArguments: ["-c", "head -c 16 >/dev/null; exit 0"],
            timeout: 10.0
        )
        #expect(!early.timedOut)
        #expect(early.consumerExit == 0)

        // 3. Timeout kills both stuck children deterministically.
        let start = Date()
        let timedOut = try SafeSubprocess.runPipeline(
            producerExecutable: URL(fileURLWithPath: "/bin/sleep"),
            producerArguments: ["30"],
            consumerExecutable: URL(fileURLWithPath: "/bin/sleep"),
            consumerArguments: ["30"],
            timeout: 0.25,
            gracePeriod: 0.1
        )
        #expect(timedOut.timedOut)
        #expect(Date().timeIntervalSince(start) < 5.0)
    }
}
