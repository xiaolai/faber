import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Wave C P0/P1 regression proofs", .serialized)
struct WaveCRegressionTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Approval seal holds even when >50 newer decision rows exist on the same output")
    func approvalSealSurvivesOver50Decisions() throws {
        let dir = try makeTempDir("faber-wavec-seal50")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        let mdURL = dir.appendingPathComponent("seal50.md")
        try "# Seal 50\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let opened = engine.run(ReviewV2Request(op: .open, path: mdURL.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)

        // Seed 1 historical approve row (older timestamp) followed by 55 newer prefer rows (>50 cap!).
        try ledger.reviewTransaction {
            let approveRec = ReviewDecisionRecord(
                decisionId: "dec_old_approve",
                outputId: pkt.outputId,
                packetId: pkt.packetId,
                revisionId: pkt.revisionId,
                action: ReviewV2Op.approve.rawValue,
                actor: "human",
                note: "original seal",
                round: 1,
                createdAtMs: 1_000
            )
            let approveJSON = String(data: try JSONEncoder().encode(approveRec), encoding: .utf8) ?? "{}"
            try ledger.query(
                "INSERT INTO review_v2_decisions (decision_id, output_id, packet_id, revision_id, action, actor, note, round, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                [approveRec.decisionId, pkt.outputId, pkt.packetId, pkt.revisionId, "approve", "human", "original seal", "1", approveJSON, "1000"]
            )
            for idx in 1...55 {
                let ts = Int64(2_000 + idx)
                let pref = ReviewDecisionRecord(
                    decisionId: "dec_pref_\(idx)",
                    outputId: pkt.outputId,
                    packetId: pkt.packetId,
                    revisionId: pkt.revisionId,
                    action: ReviewV2Op.prefer.rawValue,
                    actor: "human",
                    note: "noise \(idx)",
                    round: 1,
                    createdAtMs: ts
                )
                let prefJSON = String(data: try JSONEncoder().encode(pref), encoding: .utf8) ?? "{}"
                try ledger.query(
                    "INSERT INTO review_v2_decisions (decision_id, output_id, packet_id, revision_id, action, actor, note, round, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                    [pref.decisionId, pkt.outputId, pkt.packetId, pkt.revisionId, "prefer", "human", "noise \(idx)", "1", prefJSON, String(ts)]
                )
            }
        }

        let afterReqChg = engine.run(ReviewV2Request(op: .requestChanges, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId, note: "must fail"))
        #expect(!afterReqChg.ok && afterReqChg.code == "conflict")
        let afterApprove = engine.run(ReviewV2Request(op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId))
        #expect(!afterApprove.ok && afterApprove.code == "conflict")
    }

    @Test("Concurrent approve decisions allow exactly one winner inside BEGIN IMMEDIATE")
    func concurrentDecisionAtomicity() async throws {
        let dir = try makeTempDir("faber-wavec-conc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool(maxInFlightPerBlade: 8)
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        let mdURL = dir.appendingPathComponent("race.md")
        try "# Race\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let opened = engine.run(ReviewV2Request(op: .open, path: mdURL.path))
        let pkt = try #require(opened.packet)

        let results: [ReviewV2Receipt] = await withTaskGroup(of: ReviewV2Receipt.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    engine.run(ReviewV2Request(op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId))
                }
            }
            var out: [ReviewV2Receipt] = []
            for await rec in group { out.append(rec) }
            return out
        }

        #expect(results.filter(\.ok).count == 1)
        #expect(results.filter { !$0.ok && $0.code == "conflict" }.count == 7)
    }

    @Test("patchPreview is strictly read-only and duplicate operationId replays idempotently")
    func patchPreviewReadOnlyAndOperationIdIdempotency() throws {
        let dir = try makeTempDir("faber-wavec-patch")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("ledger.sqlite")
        let ledger = try SQLiteLedger(url: dbURL)
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(pool: pool)
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: registry)

        let mdURL = dir.appendingPathComponent("todo.md")
        try "# Title\n\n- [ ] Check preview\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let opened = engine.run(ReviewV2Request(op: .open, path: mdURL.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)

        // 1. patchPreview & dryRun=true insert ZERO rows into review_v2_patches / review_v2_patch_ops.
        let preview = engine.run(ReviewV2Request(
            op: .patchPreview,
            operationId: "op-preview-ignored",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            bladeId: "faber.doc-v1",
            path: mdURL.path,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask",
            patchParams: ["nodeId": .string("p-3")]
        ))
        #expect(preview.ok, "\(preview.message)")
        let dryRunPatch = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op-dry-ignored",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            bladeId: "faber.doc-v1",
            path: mdURL.path,
            dryRun: true,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask",
            patchParams: ["nodeId": .string("p-3")]
        ))
        #expect(dryRunPatch.ok, "\(dryRunPatch.message)")

        let patchRowsAfterPreview = try ledger.readOnlyQuery {
            try ledger.query("SELECT COUNT(*) FROM review_v2_patches")
        }
        let opRowsAfterPreview = try ledger.readOnlyQuery {
            try ledger.query("SELECT COUNT(*) FROM review_v2_patch_ops")
        }
        #expect(patchRowsAfterPreview.first?.first == "0")
        #expect(opRowsAfterPreview.first?.first == "0")

        // Also verify read-only SQLite handle executes patchPreview cleanly.
        let roLedger = try SQLiteLedger(url: dbURL, readOnly: true)
        let roEngine = ReviewV2Engine(ledger: roLedger, artifacts: artifacts, registry: registry)
        let roPreview = roEngine.run(ReviewV2Request(
            op: .patchPreview,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            bladeId: "faber.doc-v1",
            path: mdURL.path,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask",
            patchParams: ["nodeId": .string("p-3")]
        ))
        #expect(roPreview.ok, "\(roPreview.message)")

        // 2. Commit with operationId -> persists 1 row; replay with identical inputs returns same patchId with zero duplicate rows.
        let commit1 = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op-commit-idem-1",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            bladeId: "faber.doc-v1",
            path: mdURL.path,
            dryRun: false,
            confirm: true,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask",
            patchParams: ["nodeId": .string("p-3")]
        ))
        #expect(commit1.ok, "\(commit1.message)")
        let patchId1 = try #require(commit1.patch?.patchId)

        let replay = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op-commit-idem-1",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            bladeId: "faber.doc-v1",
            path: mdURL.path,
            dryRun: false,
            confirm: true,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask",
            patchParams: ["nodeId": .string("p-3")]
        ))
        #expect(replay.ok, "\(replay.message)")
        #expect(replay.patch?.patchId == patchId1)

        let patchRowsAfterReplay = try ledger.readOnlyQuery {
            try ledger.query("SELECT COUNT(*) FROM review_v2_patches")
        }
        #expect(patchRowsAfterReplay.first?.first == "1")

        // 3. Reusing the same operationId with different patch inputs MUST fail closed with conflict!
        let conflict = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op-commit-idem-1",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            bladeId: "faber.doc-v1",
            path: mdURL.path,
            dryRun: false,
            confirm: true,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "replaceNodeText",
            patchParams: ["nodeId": .string("p-1"), "text": .string("Different")]
        ))
        #expect(!conflict.ok && conflict.code == "conflict")
    }

    @Test("CAS live rerender preserves original .md extension when source file is absent")
    func casRerenderPreservesMarkdownExtension() throws {
        let dir = try makeTempDir("faber-wavec-casmd")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        let mdURL = dir.appendingPathComponent("guide.md")
        try "# Heading\n\nBody paragraph.\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let opened = engine.run(ReviewV2Request(op: .open, path: mdURL.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)

        // Delete original source file and force live CAS rerender via viewMode override.
        try FileManager.default.removeItem(at: mdURL)
        let rerendered = engine.run(ReviewV2Request(
            op: .packet,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            viewMode: "structural"
        ))
        #expect(rerendered.ok, "\(rerendered.message)")
        #expect(rerendered.view?.surface == "document")
        #expect(rerendered.view?.title == "guide.md")
        #expect((rerendered.view?.items.isEmpty ?? true) == false)
    }

    @Test("MediaHub increments shmFramesSent and socketFallbackFrames only after successful enqueue")
    func mediaHubCountsOnlyEnqueuedFrames() throws {
        let dir = try makeTempDir("faber-wavec-media")
        defer { try? FileManager.default.removeItem(at: dir) }

        let channel = try ReviewShmChannel(rootURL: dir.appendingPathComponent("review-shm"))
        let hub = MediaHub(allowsListeners: false, shmChannel: channel)
        let payload = Data(repeating: 0xAB, count: 4096)

        _ = try hub.subscribe(session: "s1", generation: 2, maxFps: 15, shmCapable: true)
        _ = try hub.subscribe(session: "s1", generation: 2, maxFps: 15, shmCapable: false)

        // Publish stale generation 1 frame -> dropped before ring append (wait: MediaHub publish checks stream plan; publish gen 2 then stale? Better test subscribe gen 2 with frame gen 1!).
        let staleHeader = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: .keyframe,
            sessionHash: MediaFrameHeader.sessionHash("s1"),
            generation: 1,
            seq: 1,
            ptsNs: 100,
            width: 64,
            height: 64,
            payloadLen: UInt32(payload.count)
        )
        try hub.publish(MediaFrame(header: staleHeader, payload: payload), preferShm: true)
        let afterStale = hub.shmTelemetry
        #expect(afterStale.shmFramesSent == 0)
        #expect(afterStale.socketFallbackFrames == 0)

        let freshHeader = try MediaFrameHeader(
            codec: .png,
            captureKind: .sampledPreview,
            flags: .keyframe,
            sessionHash: MediaFrameHeader.sessionHash("s1"),
            generation: 2,
            seq: 2,
            ptsNs: 200,
            width: 64,
            height: 64,
            payloadLen: UInt32(payload.count)
        )
        try hub.publish(MediaFrame(header: freshHeader, payload: payload), preferShm: true)
        let afterFresh = hub.shmTelemetry
        #expect(afterFresh.shmFramesSent == 1)
        #expect(afterFresh.socketFallbackFrames == 1)
    }

    @Test("SeatbeltSandboxRunner allows read-only Xcode usr/lib strictly when present")
    func seatbeltXcodeUsrLibGrant() throws {
        let dir = try makeTempDir("faber-wavec-sb")
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = BladeSandboxConfig(
            bladeId: "test.sb",
            bladeDirectory: dir,
            command: ["python3", "blade.py"],
            permissions: .init(fs: "read-packet-only", network: false, exec: false),
            mailboxDirectory: dir,
            trustedBladesURL: dir.appendingPathComponent("trusted-blades.json"),
            allowedExecPaths: nil
        )
        let profile = try SeatbeltSandboxRunner.buildProfile(config: config, resolvedExe: "/usr/bin/python3")
        let xcodeLib = "/Applications/Xcode.app/Contents/Developer/usr/lib"
        if FileManager.default.fileExists(atPath: xcodeLib) {
            #expect(profile.contains("(allow file-read* (subpath \"\(xcodeLib)\"))"))
        } else {
            #expect(!profile.contains(xcodeLib))
        }
        #expect(!profile.contains("(allow file-write* (subpath \"\(xcodeLib)\"))"))
    }

    @Test("SeatbeltSandboxRunner prefers non-shim python3 ahead of Apple /usr/bin/python3 under bare launchd PATH")
    func seatbeltPrefersRealPythonOverAppleShim() throws {
        let dir = try makeTempDir("faber-python-shim")
        defer { try? FileManager.default.removeItem(at: dir) }

        let shimDir = dir.appendingPathComponent("shim-bin", isDirectory: true)
        let brewDir = dir.appendingPathComponent("brew-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: shimDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: brewDir, withIntermediateDirectories: true)

        let shimPython = shimDir.appendingPathComponent("python3")
        let brewPython = brewDir.appendingPathComponent("python3")
        try "#!/bin/sh\nexit 1\n".write(to: shimPython, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nexit 0\n".write(to: brewPython, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shimPython.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brewPython.path)

        let shimReal = BladeMerkleDigest.realPath(of: shimPython.path) ?? shimPython.path
        let brewReal = BladeMerkleDigest.realPath(of: brewPython.path) ?? brewPython.path

        // Bare launchd PATH hits shim first; resolver must skip shim and pick real candidate from fallback search path.
        let resolved = try SeatbeltSandboxRunner.resolveExecutable(
            "python3",
            searchPath: nil,
            environmentPath: shimDir.path,
            fallbackSearchPath: "\(brewDir.path):\(shimDir.path)",
            shimPaths: [shimPython.path, shimReal]
        )
        #expect(resolved == brewReal)

        // When only the shim exists, resolver still falls back to it instead of throwing executableNotFound.
        let shimOnly = try SeatbeltSandboxRunner.resolveExecutable(
            "python3",
            searchPath: nil,
            environmentPath: shimDir.path,
            fallbackSearchPath: shimDir.path,
            shimPaths: [shimPython.path, shimReal]
        )
        #expect(shimOnly == shimReal)

        // Explicit path containing '/' is never rewritten.
        let explicit = try SeatbeltSandboxRunner.resolveExecutable(
            shimPython.path,
            searchPath: nil,
            environmentPath: shimDir.path,
            fallbackSearchPath: brewDir.path,
            shimPaths: [shimPython.path, shimReal]
        )
        #expect(explicit == shimReal)

        // Live bare launchd PATH check: when Homebrew or /usr/local python3 exists, never return /usr/bin/python3.
        let liveHasNonShim = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/python3")
            || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/python3")
        if liveHasNonShim {
            let liveResolved = try SeatbeltSandboxRunner.resolveExecutable(
                "python3",
                searchPath: nil,
                environmentPath: "/usr/bin:/bin:/usr/sbin:/sbin"
            )
            #expect(liveResolved != "/usr/bin/python3")
        }
    }

    @Test("SeatbeltSandboxRunner live sandbox-exec runs /usr/bin/python3 and resolved python3 cleanly under generated profile")
    func seatbeltLiveSandboxExecRunsPython() throws {
        let runner = SeatbeltSandboxRunner()
        try #require(runner.isAvailable)

        let dir = try makeTempDir("faber-wavec-sb-live")
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("probe.py")
        let script = """
        import json, sys
        passwd_blocked = False
        try:
            with open("/etc/passwd", "r"):
                pass
        except PermissionError:
            passwd_blocked = True
        print(json.dumps({"ok": True, "exe": sys.executable, "passwdBlocked": passwd_blocked}))
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)

        let commands: [[String]] = FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")
            ? [["/usr/bin/python3", scriptURL.path], ["python3", scriptURL.path]]
            : [["python3", scriptURL.path]]

        for command in commands {
            let config = BladeSandboxConfig(
                bladeId: "test.sb.live",
                bladeDirectory: dir,
                command: command,
                permissions: .init(fs: "read-packet-only", network: false, exec: false),
                mailboxDirectory: dir,
                trustedBladesURL: dir.appendingPathComponent("trusted-blades.json"),
                allowedExecPaths: nil,
                additionalReadDataLiterals: [FileManager.default.currentDirectoryPath]
            )
            let wrapped = try runner.wrap(config: config)
            if command.first == "/usr/bin/python3" {
                let expectedReal = SeatbeltSandboxRunner.unwrapApplePythonShim("/usr/bin/python3")
                #expect(wrapped.resolvedCommandExecutable == expectedReal)
                if expectedReal != "/usr/bin/python3" {
                    #expect(wrapped.resolvedCommandExecutable.contains("Python"))
                }
            }
            let result = try SafeSubprocess.run(
                executableURL: wrapped.executableURL,
                arguments: wrapped.arguments,
                timeout: 15
            )
            #expect(!result.timedOut)
            #expect(result.exitCode == 0, "sandbox-exec (\(command[0])) stderr: \(result.stderrString)")
            let payload = try #require(JSONSerialization.jsonObject(with: result.stdout) as? [String: Any])
            #expect(payload["ok"] as? Bool == true)
            #expect(payload["passwdBlocked"] as? Bool == true)
        }
    }
}
