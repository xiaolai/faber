import Darwin
import FaberProtocol
@testable import FaberRuntime
import Foundation
import Testing

@Suite("Wave 4+5 Reliability & Single-Writer Lock Stress Tests", .serialized)
struct Wave45ReliabilityAndLockStressTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave45-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func fileMode(_ url: URL) throws -> mode_t {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return st.st_mode & 0o777
    }

    @Test("SafeSubprocess drains >128KB stdout and stderr concurrently without deadlock")
    func safeSubprocessLargePipeOutput() throws {
        let script = "import sys; sys.stdout.write('A'*160000); sys.stderr.write('B'*160000); sys.stdout.flush(); sys.stderr.flush()"
        let result = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3", "-c", script],
            timeout: 15,
            stderrRedactor: SafeSubprocess.defaultStderrRedactor
        )
        #expect(result.succeeded)
        #expect(!result.timedOut)
        #expect(result.stdout.count == 160_000)
        #expect(result.stderr.count == 160_000)
        #expect(!result.stdoutTruncated)
        #expect(!result.stderrTruncated)
        #expect(result.stderrTail != nil)
    }

    @Test("SafeSubprocess enforces timeout, escalates SIGTERM->SIGKILL, and reaps zombie")
    func safeSubprocessTimeoutAndSIGKILL() throws {
        let dir = try makeTempDir("timeout")
        defer { try? FileManager.default.removeItem(at: dir) }
        let pidFile = dir.appendingPathComponent("child.pid")
        let script = """
        import os, signal, time
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open(\(String(reflecting: pidFile.path)), 'w') as f:
            f.write(str(os.getpid()))
        time.sleep(30)
        """
        let result = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3", "-c", script],
            timeout: 0.6,
            gracePeriod: 0.2,
            stderrRedactor: SafeSubprocess.defaultStderrRedactor
        )
        #expect(result.timedOut)
        #expect(!result.succeeded)
        let rawPID = try String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(rawPID))
        // Process must be fully reaped after SafeSubprocess returns.
        #expect(kill(pid, 0) == -1 && errno == ESRCH)

        #expect(throws: SafeSubprocessError.self) {
            _ = try SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["python3", "-c", "import time; time.sleep(10)"],
                timeout: 0.25,
                gracePeriod: 0.15,
                throwOnTimeout: true
            )
        }
    }

    @Test("SafeSubprocess redacts secret tokens in stderrTail and caps stdout cleanly")
    func safeSubprocessRedactsStderrAndCapsStdout() throws {
        let fakeSecret = ["sk", "supersecretkey", "99999999"].joined(separator: "-")
        let result = try SafeSubprocess.run(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            arguments: ["python3", "-c", "import sys; sys.stdout.write('X'*5000); sys.stderr.write('boom err ' + '\(fakeSecret)')"],
            maxStdoutBytes: 1024,
            timeout: 10,
            stderrRedactor: SafeSubprocess.defaultStderrRedactor
        )
        #expect(result.succeeded)
        #expect(result.stdout.count == 1024)
        #expect(result.stdoutTruncated)
        let tail = try #require(result.stderrTail)
        #expect(!tail.contains(fakeSecret))
    }

    @Test("SafeSubprocess throws launchFailed for missing executable")
    func safeSubprocessMissingExecutable() throws {
        #expect(throws: SafeSubprocessError.self) {
            _ = try SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: "/nonexistent/faber-missing-bin"),
                arguments: [],
                timeout: 2
            )
        }
    }

    @Test("SSHCommandBuilder uses 2m ControlPersist and scoped control directory")
    func sshControlPersistIs2Minutes() throws {
        #expect(SSHCommandBuilder.controlPersistDuration == "2m")
        #expect(SSHCommandBuilder.controlPathTemplate.hasPrefix(FaberEnvironment.current.sshControlDirectory.path))
    }

    @Test("PlaywrightBridge.sweepStaleScripts deletes stale scripts and keeps fresh ones")
    func playwrightSweepStaleScripts() throws {
        let dir = try makeTempDir("pw-sweep")
        defer { try? FileManager.default.removeItem(at: dir) }
        let stale = dir.appendingPathComponent("faber-webdriver-stale.cjs")
        let fresh = dir.appendingPathComponent("faber-webdriver-fresh.cjs")
        let unrelated = dir.appendingPathComponent("other-file.cjs")
        try Data("stale".utf8).write(to: stale)
        try Data("fresh".utf8).write(to: fresh)
        try Data("keep".utf8).write(to: unrelated)
        let oldDate = Date().addingTimeInterval(-600)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: stale.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: unrelated.path)

        let removed = PlaywrightBridge.sweepStaleScripts(in: dir, olderThan: 300)
        #expect(removed == 1)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test("SafeSubprocess.terminateAndReap and rapid PlaywrightBridge deinit never hang")
    func terminateAndReapAndPlaywrightDeinitBounded() throws {
        // 1. Unlaunched Process returns 0 immediately.
        let unlaunched = Process()
        #expect(SafeSubprocess.terminateAndReap(unlaunched, gracePeriod: 0.1) == 0)

        // 2. Already-exited Process returns exit code without calling waitUntilExit().
        let exited = Process()
        exited.executableURL = URL(fileURLWithPath: "/bin/sh")
        exited.arguments = ["-c", "exit 7"]
        try exited.run()
        let exitedDeadline = ContinuousClock.now + .seconds(2)
        while exited.isRunning && ContinuousClock.now < exitedDeadline {
            Thread.sleep(forTimeInterval: 0.005)
        }
        #expect(SafeSubprocess.terminateAndReap(exited, gracePeriod: 0.1) == 7)

        // 3. Externally reaped Process (no remaining OS child) finishes strictly bounded without hanging.
        let external = Process()
        external.executableURL = URL(fileURLWithPath: "/bin/sh")
        external.arguments = ["-c", "exit 42"]
        try external.run()
        let externalPID = external.processIdentifier
        var waitStatus: Int32 = 0
        let waited = waitpid(externalPID, &waitStatus, 0)
        #expect(waited == externalPID || (waited == -1 && errno == ECHILD))
        let extStart = ContinuousClock.now
        let extCode = SafeSubprocess.terminateAndReap(external, gracePeriod: 0.1)
        #expect(extStart.duration(to: .now) < .seconds(2))
        #expect(kill(externalPID, 0) == -1 && errno == ESRCH)
        #expect([0, 42, -1].contains(extCode))

        // 4. Rapid repeated PlaywrightBridge init/deinit with exiting & sleeping helpers never hangs.
        let start = ContinuousClock.now
        for idx in 0..<12 {
            let cmd = idx.isMultiple(of: 2) ? "exit 0" : "sleep 30"
            let bridge = try PlaywrightBridge(
                launch: PlaywrightBridge.Launch(
                    executable: "/bin/sh",
                    arguments: ["-c", cmd],
                    environment: [:]
                )
            )
            withExtendedLifetime(bridge) {}
        }
        #expect(start.duration(to: .now) < .seconds(8))
    }

    @Test("Gate #7: Concurrent RunnerProfileRegistry.setProfile preserves all updates with mode 0600")
    func runnerProfileConcurrentStress() async throws {
        let dir = try makeTempDir("runner-stress")
        defer { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appendingPathComponent("runners.json")
        let platforms = LivePlatform.allCases

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (idx, platform) in platforms.enumerated() {
                group.addTask {
                    for round in 0..<4 {
                        _ = try RunnerProfileRegistry.setProfile(
                            platform: platform,
                            notes: "worker-\(idx)-round-\(round)",
                            at: configURL
                        )
                    }
                }
            }
            try await group.waitForAll()
        }

        let loaded = try RunnerProfileRegistry.load(from: configURL)
        for (idx, platform) in platforms.enumerated() {
            let notes = loaded.profile(for: platform).notes
            #expect(notes == "worker-\(idx)-round-3", "Lost update for \(platform.rawValue): \(String(describing: notes))")
        }
        #expect(try fileMode(configURL) == 0o600)
    }

    @Test("Gate #7: Concurrent RunnerProfileRegistry waits on cross-process flock")
    func runnerProfileCrossProcessLock() async throws {
        let dir = try makeTempDir("runner-xproc")
        defer { try? FileManager.default.removeItem(at: dir) }
        let configURL = dir.appendingPathComponent("runners.json")
        let lockURL = configURL.appendingPathExtension("lock")
        let heldMarker = dir.appendingPathComponent("held")
        try Data().write(to: lockURL)

        let holdScript = """
        import fcntl, time
        with open(\(String(reflecting: lockURL.path)), 'r+') as f:
            fcntl.flock(f.fileno(), fcntl.LOCK_EX)
            with open(\(String(reflecting: heldMarker.path)), 'w') as m:
                m.write('ok')
            time.sleep(0.35)
            fcntl.flock(f.fileno(), fcntl.LOCK_UN)
        """
        let holderTask = Task.detached {
            try SafeSubprocess.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                arguments: ["python3", "-c", holdScript],
                timeout: 5
            )
        }
        while !FileManager.default.fileExists(atPath: heldMarker.path) {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let start = ContinuousClock.now
        _ = try RunnerProfileRegistry.setProfile(platform: .web, notes: "after-lock", at: configURL)
        let elapsed = start.duration(to: .now)
        let elapsedMs = Int(elapsed.components.seconds) * 1000 + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        let res = try await holderTask.value
        #expect(res.succeeded)
        #expect(elapsedMs >= 200)
        #expect(try fileMode(configURL) == 0o600)
    }

    @Test("Gate #7: Concurrent AIProviderStore.update preserves all providers with mode 0600")
    func aiProviderConcurrentStress() async throws {
        let dir = try makeTempDir("ai-stress")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("ai-providers.json")
        let store = AIProviderStore(fileURL: fileURL)

        let total = 24
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<total {
                group.addTask {
                    try store.update { doc in
                        doc.providers.append(AIProviderConfig(
                            id: "prov-\(i)",
                            kind: .ollama,
                            baseURL: "http://127.0.0.1:\(11400 + i)",
                            execution: .localSelfHosted,
                            transport: .loopbackHTTP,
                            retention: .localOnly,
                            billing: .freeLocal
                        ))
                    }
                }
            }
            try await group.waitForAll()
        }

        let loaded = try store.load()
        let ids = Set(loaded.providers.map(\.id))
        #expect(ids.count == total)
        #expect(try fileMode(fileURL) == 0o600)
    }

    @Test("Gate #7: Concurrent LiveWallStateStore.update preserves all pinned issues with mode 0600")
    func liveWallStateConcurrentStress() async throws {
        let dir = try makeTempDir("wall-stress")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("live-wall-state.json")
        let store = LiveWallStateStore(fileURL: fileURL)

        let total = 20
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<total {
                group.addTask {
                    try store.update { state in
                        state.addPinnedIssue(LivePinnedIssue(
                            routeId: "route-\(i)",
                            platform: .web,
                            fixture: "default",
                            theme: .light,
                            posture: .desktop,
                            normalizedPoint: LiveNormalizedPoint(x: 0.5, y: 0.5),
                            note: "note-\(i)"
                        ))
                    }
                }
            }
            try await group.waitForAll()
        }

        let loaded = try #require(try store.readIfPresent())
        let routes = Set(loaded.normalizedPinnedIssues().map(\.routeId))
        #expect(routes.count == total)
        #expect(try fileMode(fileURL) == 0o600)
    }

    @Test("LiveSessionStore enforces 0600 mode and rejects target symlink")
    func liveSessionStoreModeAndSymlink() throws {
        let dir = try makeTempDir("sessions-safe")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("live-sessions.json")
        let registry = RunnerProfileRegistry.loadOrDefault(from: dir.appendingPathComponent("runners.json"))
        let store = LiveSessionStore(sessionsFileURL: fileURL, runnerRegistry: registry)
        let session = LiveSession(
            sessionId: "s-1",
            platform: .web,
            device: nil,
            posture: .desktop,
            host: "local",
            status: "running",
            startedAt: "2026-12-24T00:00:00Z",
            metadata: [:]
        )
        try store.mutateSessions { _ in [session] }
        #expect(try fileMode(fileURL) == 0o600)

        let symDir = try makeTempDir("sessions-sym")
        defer { try? FileManager.default.removeItem(at: symDir) }
        let target = symDir.appendingPathComponent("real.json")
        try Data("[]".utf8).write(to: target)
        let link = symDir.appendingPathComponent("live-sessions.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let symStore = LiveSessionStore(sessionsFileURL: link, runnerRegistry: registry)
        #expect(throws: LiveRuntimeError.self) {
            try symStore.mutateSessions { _ in [session] }
        }
    }
}
