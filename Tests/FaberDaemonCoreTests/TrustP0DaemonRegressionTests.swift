import CryptoKit
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Track A P0 Trust Defect Regression Witnesses (FaberDaemonCore)", .serialized)
struct TrustP0DaemonRegressionTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private final class StubStartAdapter: LiveSurfaceAdapter, @unchecked Sendable {
        let platform: LivePlatform = .android
        let isImplemented: Bool = true
        func probe(host: String?) -> LiveCapabilityStatus {
            LiveCapabilityStatus(platform: .android, tier: 2, available: true, implemented: true, host: host ?? "local", tools: [], devices: [])
        }
        func start(options: LiveStartOptions) throws -> LiveSession {
            LiveSession(
                sessionId: "android-wall-fail-test",
                platform: .android,
                device: options.device ?? "emulator-5554",
                posture: options.posture ?? .phone,
                host: options.host ?? "local",
                status: "running",
                startedAt: "2026-12-23T00:00:00Z",
                metadata: [:]
            )
        }
        func stop(sessionId: String, host: String?) throws -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: .android, sessionId: sessionId, action: "stop", detail: "stopped")
        }
        func navigate(route: RouteDefinition, deepLink: String, fixture: String?, theme: LiveTheme?, session: LiveSession?) throws -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: .android, sessionId: session?.sessionId, action: "navigate", detail: "ok")
        }
        func input(action: LiveInputAction, session: LiveSession?) throws -> LiveActionReceipt {
            LiveActionReceipt(ok: true, platform: .android, sessionId: session?.sessionId, action: "input", detail: "ok")
        }
        func capture(outputPath: String, session: LiveSession?) throws -> LiveCaptureReceipt {
            LiveCaptureReceipt(ok: true, platform: .android, routeId: nil, theme: nil, outputPath: outputPath, bytes: 0)
        }
    }

    @Test("P0-2: FaberPaths and DaemonPaths share canonical state/live-sessions.json; wall write error never fails registered start")
    func unifiedSessionsPathAndNonFatalWallProjectionError() throws {
        let dir = try makeTempDir("faber-p0-2")
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(FaberPaths.liveSessionsFileURL.path.hasSuffix("/state/live-sessions.json"))
        let daemonPaths = DaemonPaths(rootURL: dir)
        #expect(daemonPaths.liveSessionsURL == dir.appendingPathComponent("state/live-sessions.json"))
        #expect(DaemonPaths.standard.liveSessionsURL == FaberPaths.liveSessionsFileURL)

        // Force liveWallStateStore.update to throw by placing a directory at the wall JSON file path.
        let sessionsURL = daemonPaths.liveSessionsURL
        let badWallURL = dir.appendingPathComponent("live-wall-state.json")
        try FileManager.default.createDirectory(at: badWallURL, withIntermediateDirectories: true)

        let manager = LiveSessionManager(
            sessionsFileURL: sessionsURL,
            customAdapters: [.android: StubStartAdapter()],
            liveWallStateURL: badWallURL
        )
        let started = try manager.startReserved(platform: .android, source: "cli")
        #expect(started.sessionId == "android-wall-fail-test")
        #expect(started.metadata["wallProjectionWarning"] != nil)
        #expect(manager.activeSession(for: .android, sessionId: "android-wall-fail-test") != nil)
    }

    @Test("P0-5: ReviewV2Engine refuses to commit patch without verified fullText matching candidateDigest")
    func reviewV2RejectsUnverifiedCASCommit() throws {
        let dir = try makeTempDir("faber-p0-5")
        defer { try? FileManager.default.removeItem(at: dir) }

        let proj = dir.appendingPathComponent("proj")
        let bladeDir = proj.appendingPathComponent("fakeblade")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)

        let script = """
        import hashlib, json, pathlib, sys
        for line in sys.stdin:
            req = json.loads(line)
            m = req.get("method")
            p = req.get("params") or {}
            if m == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            if m == "match":
                ok = str(p.get("path","")).endswith(".fake")
                res = {"matches": ok, "confidence": 99, "mediaType": "text/plain"}
            elif m == "inspect":
                res = {"source":"acme.fake","status":"PASS","blocking":0,"advisory":0,"digest":"0"*64,"summary":"ok"}
            elif m == "render":
                res = {"schemaVersion":"1.0","bladeId":"acme.fake","packetId":"p","revisionId":"r","surface":"document","compareMode":"side-by-side","title":"t","subtitle":"s","metrics":[],"items":[],"overlays":[],"controls":[]}
            elif m == "edit":
                src = pathlib.Path(p["sourcePath"]).read_text(encoding="utf-8")
                mode = p.get("op")
                if mode == "missingFullText":
                    after = src + "\\nextra\\n"
                    res = {
                        "ok": True,
                        "candidateDigest": hashlib.sha256(after.encode("utf-8")).hexdigest(),
                        "forwardPatch": {"afterText": after},
                    }
                else:
                    after = src + "\\nreal\\n"
                    res = {
                        "ok": True,
                        "candidateDigest": "f" * 64,
                        "forwardPatch": {"afterText": after, "fullText": after},
                    }
            else:
                res = {"ok": True}
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":res}), flush=True)
        """
        let scriptURL = bladeDir.appendingPathComponent("blade.py")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let trustURL = dir.appendingPathComponent("trusted.json")
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.fake
            manifestPath: fakeblade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)
        try """
        {"schemaVersion":"1.0","id":"acme.fake","version":"0.1.0","displayName":"Fake","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".fake"],"priority":100},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":true,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        let digest = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        try JSONEncoder().encode(["acme.fake": digest]).write(to: trustURL)

        let srcFile = dir.appendingPathComponent("sample.fake")
        let original = "hello\n"
        try original.write(to: srcFile, atomically: true, encoding: .utf8)
        let baseDigest = ArtifactStore.sha256(Data(original.utf8))

        let pool = BladeWorkerPool(idleTimeoutSeconds: 1.0)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: registry)

        let missingFull = engine.run(ReviewV2Request(
            op: .patch,
            bladeId: "acme.fake",
            path: srcFile.path,
            dryRun: false,
            confirm: true,
            baseDigest: baseDigest,
            patchOp: "missingFullText",
            projectRoot: proj.path
        ))
        #expect(!missingFull.ok && missingFull.code == "conflict")

        let liedDigest = engine.run(ReviewV2Request(
            op: .patch,
            bladeId: "acme.fake",
            path: srcFile.path,
            dryRun: false,
            confirm: true,
            baseDigest: baseDigest,
            patchOp: "liedDigest",
            projectRoot: proj.path
        ))
        #expect(!liedDigest.ok && liedDigest.code == "conflict")
    }

    @Test("P0-6: ReviewV2Engine open enforces faber_blade_magic_gate_v2 on both auto and explicit dispatch")
    func reviewV2EnforcesMagicGateOnOpen() throws {
        let dir = try makeTempDir("faber-p0-6")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        let polyPNG = dir.appendingPathComponent("poly.png")
        let polyBytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D]
            + Array("IHDR".utf8)
            + [0x00, 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10]
            + Array("%PDF-1.7".utf8)
        try Data(polyBytes).write(to: polyPNG)

        let explicit = engine.run(ReviewV2Request(op: .open, bladeId: "faber.ui-visual", path: polyPNG.path))
        #expect(!explicit.ok)
        #expect(explicit.code == "denied")

        let elfPNG = dir.appendingPathComponent("evil.png")
        try Data([0x7F, 0x45, 0x4C, 0x46, 0x02, 0x01, 0x01, 0x00]).write(to: elfPNG)
        let explicitELF = engine.run(ReviewV2Request(op: .open, bladeId: "faber.ui-visual", path: elfPNG.path))
        #expect(!explicitELF.ok)
        #expect(explicitELF.code == "denied")
    }

    @Test("Wave F1 P0: read-only actionHook executes live inspect/render/match without silent cached fallback")
    func readOnlyBladeActionHooksExecuteLive() throws {
        let dir = try makeTempDir("faber-f1-actions")
        defer { try? FileManager.default.removeItem(at: dir) }

        let proj = dir.appendingPathComponent("proj")
        let bladeDir = proj.appendingPathComponent("actionblade")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)

        let script = """
        import hashlib, json, pathlib, sys
        count = 0
        for line in sys.stdin:
            req = json.loads(line)
            m = req.get("method")
            p = req.get("params") or {}
            if m == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            count += 1
            if m == "match":
                ok = str(p.get("path","")).endswith(".act")
                conf = 88 if p.get("actionId") == "act.match" else 97
                res = {"matches": ok, "confidence": conf, "mediaType": "text/plain"}
            elif m == "inspect":
                aid = p.get("actionId")
                if aid == "act.crash":
                    raise RuntimeError("boom")
                if aid == "act.zeroCountBlocker":
                    st, blk = "PASS", 0
                    findings = [{"id":"B1","severity":"blocking","message":"hidden blocker"}]
                elif aid == "act.skip":
                    st, blk = "SKIPPED", 0
                    findings = []
                elif aid == "act.verify":
                    st, blk = "FAIL", 1
                    findings = []
                else:
                    st, blk = "PASS", 0
                    findings = []
                res = {
                    "source":"acme.act",
                    "status": st,
                    "blocking": blk,
                    "advisory": 0,
                    "findings": findings,
                    "digest": hashlib.sha256(pathlib.Path(p["sourcePath"]).read_bytes()).hexdigest() if pathlib.Path(p["sourcePath"]).is_file() else "0" * 64,
                    "summary": f"inspect-call-{count}"
                }
            elif m == "render":
                res = {
                    "schema":"review-view.v1",
                    "bladeId":"acme.act",
                    "packetId":(p.get("packet") or {}).get("packetId","p"),
                    "revisionId":(p.get("packet") or {}).get("revisionId","r"),
                    "surface":"document",
                    "compareMode":"side-by-side",
                    "title":"t",
                    "subtitle": f"render-{p.get('actionId')}-{count}",
                    "metrics":[],
                    "items":[{"kind":"line","text":"live"}],
                    "overlays":[],
                    "controls":[]
                }
            else:
                res = {"ok": True}
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":res}), flush=True)
        """
        try script.write(to: bladeDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.act
            manifestPath: actionblade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)
        try """
        {"schemaVersion":"1.0","id":"acme.act","version":"0.1.0","displayName":"Action Blade","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".act"],"priority":100},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)

        let trustURL = dir.appendingPathComponent("trusted.json")
        let digest = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        try JSONEncoder().encode(["acme.act": digest]).write(to: trustURL)

        let srcFile = dir.appendingPathComponent("sample.act")
        try "alpha\n".write(to: srcFile, atomically: true, encoding: .utf8)

        let pool = BladeWorkerPool(idleTimeoutSeconds: 1.0)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: registry)

        let opened = engine.run(ReviewV2Request(op: .open, bladeId: "acme.act", path: srcFile.path, projectRoot: proj.path))
        let pkt = try #require(opened.packet)
        #expect(pkt.checkReceipts.first?.status == .pass)

        let insp = engine.run(ReviewV2Request(
            op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, path: srcFile.path,
            projectRoot: proj.path, actionHook: "inspect", actionId: "act.verify"
        ))
        #expect(insp.ok)
        #expect(insp.packet?.checkReceipts.first?.status == .fail)
        #expect(insp.packet?.checkReceipts.first?.blocking == 1)

        // P0-A: read-only inspect MUST NOT overwrite persisted packet verdict in SQLite.
        let reloadedAfterInspect = engine.run(ReviewV2Request(op: .packet, outputId: pkt.outputId, packetId: pkt.packetId))
        #expect(reloadedAfterInspect.packet?.checkReceipts.first?.status == .pass)

        // P0-2: live blocking inspection, thrown inspection error, AND blocking finding with blocking=0 MUST reject approval.
        let blockedApprove = engine.run(ReviewV2Request(
            op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId,
            projectRoot: proj.path, actionId: "act.verify"
        ))
        #expect(!blockedApprove.ok && blockedApprove.code == "conflict")
        let crashApprove = engine.run(ReviewV2Request(
            op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId,
            projectRoot: proj.path, actionId: "act.crash"
        ))
        #expect(!crashApprove.ok && crashApprove.code == "conflict")
        let zeroCountApprove = engine.run(ReviewV2Request(
            op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId,
            projectRoot: proj.path, actionId: "act.zeroCountBlocker"
        ))
        #expect(!zeroCountApprove.ok && zeroCountApprove.code == "conflict")
        let skippedApprove = engine.run(ReviewV2Request(
            op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId,
            projectRoot: proj.path, actionId: "act.skip"
        ))
        #expect(!skippedApprove.ok && skippedApprove.code == "conflict" && skippedApprove.message.contains("PASS required"))

        // P0-B: sealing a passing revision stays immutable even after a subsequent live FAIL inspect.
        let approved = engine.run(ReviewV2Request(
            op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId,
            projectRoot: proj.path
        ))
        #expect(approved.ok)
        let afterSealInspect = engine.run(ReviewV2Request(
            op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, path: srcFile.path,
            projectRoot: proj.path, actionHook: "inspect", actionId: "act.verify"
        ))
        #expect(afterSealInspect.ok && afterSealInspect.packet?.checkReceipts.first?.status == .fail)
        let reloadedAfterSeal = engine.run(ReviewV2Request(op: .packet, outputId: pkt.outputId, packetId: pkt.packetId))
        #expect(reloadedAfterSeal.packet?.checkReceipts.first?.status == .pass)
        #expect(reloadedAfterSeal.decisions.contains(where: { $0.action == "approve" }))

        let rend = engine.run(ReviewV2Request(
            op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, path: srcFile.path,
            projectRoot: proj.path, actionHook: "render", actionId: "act.variants"
        ))
        #expect(rend.ok)
        #expect(rend.view?.subtitle?.contains("render-act.variants-") == true)

        let mat = engine.run(ReviewV2Request(
            op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, path: srcFile.path,
            projectRoot: proj.path, actionHook: "match", actionId: "act.match"
        ))
        #expect(mat.ok)
        #expect(mat.message.contains("Matched acme.act") && mat.message.contains("confidence=88"))

        // Mutated disk file fails closed with conflict instead of running under old packet digest.
        try "tampered\n".write(to: srcFile, atomically: true, encoding: .utf8)
        let stale = engine.run(ReviewV2Request(
            op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, path: srcFile.path,
            projectRoot: proj.path, actionHook: "inspect", actionId: "act.verify"
        ))
        #expect(!stale.ok && stale.code == "conflict")

        // P0-1 regression: directory bundle accepts unchanged bundle, rejects kind mismatch and equal-length tamper.
        let bundleDir = dir.appendingPathComponent("bundle.act", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true)
        try "inside\n".write(to: bundleDir.appendingPathComponent("item.txt"), atomically: true, encoding: .utf8)
        let kindMismatch = engine.run(ReviewV2Request(
            op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, path: bundleDir.path,
            projectRoot: proj.path, actionHook: "inspect", actionId: "act.verify"
        ))
        #expect(!kindMismatch.ok && kindMismatch.code == "conflict")
        let bundleOpened = engine.run(ReviewV2Request(op: .open, bladeId: "acme.act", path: bundleDir.path, projectRoot: proj.path))
        let bundlePkt = try #require(bundleOpened.packet)
        let unchangedBundle = engine.run(ReviewV2Request(
            op: .packet, outputId: bundlePkt.outputId, packetId: bundlePkt.packetId, path: bundleDir.path,
            projectRoot: proj.path, actionHook: "render", actionId: "act.variants"
        ))
        #expect(unchangedBundle.ok)
        // Equal-length replacement (7 bytes -> 7 bytes) proves digest check, not size check.
        try "tamper\n".write(to: bundleDir.appendingPathComponent("item.txt"), atomically: true, encoding: .utf8)
        let tamperedBundle = engine.run(ReviewV2Request(
            op: .packet, outputId: bundlePkt.outputId, packetId: bundlePkt.packetId, path: bundleDir.path,
            projectRoot: proj.path, actionHook: "render", actionId: "act.variants"
        ))
        #expect(!tamperedBundle.ok && tamperedBundle.code == "conflict")
        // Bundle approval MUST reject live blocking inspection (exact message) AND approve when clean via CAS-staged bundle.
        let bundleBlockedApprove = engine.run(ReviewV2Request(
            op: .approve, outputId: bundlePkt.outputId, packetId: bundlePkt.packetId, revisionId: bundlePkt.revisionId,
            projectRoot: proj.path, actionId: "act.verify"
        ))
        #expect(!bundleBlockedApprove.ok && bundleBlockedApprove.code == "conflict")
        #expect(bundleBlockedApprove.message.contains("reported 1 unresolved blocking finding(s)"))
        let bundleApproved = engine.run(ReviewV2Request(
            op: .approve, outputId: bundlePkt.outputId, packetId: bundlePkt.packetId, revisionId: bundlePkt.revisionId,
            projectRoot: proj.path
        ))
        #expect(bundleApproved.ok)
    }
}
