import CryptoKit
import Darwin
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Universal Artifact Reviewer v2 (Phases 2-4)", .serialized)
struct UniversalReviewerV2Tests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-urv2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Rust 8-scheme Anchor validation and phantom sign-off guard")
    func anchorValidatorAndSignoff() {
        #expect(ReviewAnchorValidator.validate("ui:macos:main@0.1,0.2,0.3,0.4#@e1") == .ui)
        #expect(ReviewAnchorValidator.validate("doc.v1:sec-1/p-2#abcdef/0..12") == .docV1)
        #expect(ReviewAnchorValidator.validate("code:Sources/Foo.swift:10-20@deadbeef") == .code)
        #expect(ReviewAnchorValidator.validate("asset:macos:dark:fg@0.1,0.1,0.8,0.8") == .asset)
        #expect(ReviewAnchorValidator.validate("score:part=piano:m12:b3/4:v2..m14:b1/1") == .score)
        #expect(ReviewAnchorValidator.validate("video:v1:intro:3003/1000..6006/1000@30000/1001") == .video)
        #expect(ReviewAnchorValidator.validate("media:a1:100..200@48000Hz#s4800..s9600") == .media)
        #expect(ReviewAnchorValidator.validate("ext:acme.cad:assy-2/bolt-7") == .ext)
        // Reject path traversal & float video timestamps.
        #expect(ReviewAnchorValidator.validate("code:../secret.rs:1@deadbeef") == nil)
        #expect(ReviewAnchorValidator.validate("video:v1:c1:1.5..2.0") == nil)
        // Phantom signoff rejected on stale SHA or non-exact re-anchor state.
        #expect(ReviewAnchorValidator.isValidApproval(sameSHA: true, sameAnchor: true, reanchorState: 0, humanActor: true))
        #expect(!ReviewAnchorValidator.isValidApproval(sameSHA: false, sameAnchor: true, reanchorState: 0, humanActor: true))
        #expect(!ReviewAnchorValidator.isValidApproval(sameSHA: true, sameAnchor: true, reanchorState: 1, humanActor: true))
    }

    @Test("BladeRegistry discovers all 7 built-in blades and denies untrusted project blades")
    func bladeRegistryDiscoveryAndTrustPin() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let registry = BladeRegistry(trustStoreURL: dir.appendingPathComponent("empty-trust.json"))
        let ids = Set(registry.discover().map(\.manifest.id))
        for expected in ["faber.ui-visual", "faber.icon-asset", "faber.doc-v1", "faber.code-diff", "ludus.music-score", "faber.video-timeline", "faber.media"] {
            #expect(ids.contains(expected), "Missing built-in blade \(expected)")
        }

        // Untrusted project blade in faber-review.yaml must NOT be marked trusted!
        let proj = dir.appendingPathComponent("proj")
        let bladeDir = proj.appendingPathComponent("custom")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)
        try """
        schemaVersion: "1.0"
        blades:
          - id: evil.untrusted
            manifestPath: custom/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)
        try """
        {"schemaVersion":"1.0","id":"evil.untrusted","version":"0.1.0","displayName":"Evil","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".evil"],"priority":999},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        try "print('should never run')".write(to: bladeDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)

        let projBlade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "evil.untrusted" })
        #expect(!projBlade.trusted)
        do {
            _ = try registry.invoke(blade: projBlade, method: "match", params: [:])
            Issue.record("Untrusted project blade should have thrown BladeRegistryError.untrusted")
        } catch BladeRegistryError.untrusted {
            // Expected fail-closed behavior!
        }
    }

    @Test("End-to-end ReviewV2Engine loop: open -> mark -> dryRun patch -> conflict -> CAS commit -> decision -> scar")
    func endToEndReviewV2Lifecycle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts)

        let mdURL = dir.appendingPathComponent("rfc.md")
        let original = "# RFC\n\n- [ ] Ship universal reviewer\n"
        try original.write(to: mdURL, atomically: true, encoding: .utf8)

        let opened = engine.run(ReviewV2Request(op: .open, path: mdURL.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)
        #expect(pkt.bladeId == "faber.doc-v1")
        #expect(opened.view?.surface == "document")

        // Invalid traversal anchor rejected.
        let badMark = engine.run(ReviewV2Request(op: .mark, outputId: pkt.outputId, packetId: pkt.packetId, anchor: "code:../secret:1@abcd", note: "nope"))
        #expect(!badMark.ok)

        // Valid doc.v1 anchor creates MochieAnchorChip.
        let mark = engine.run(ReviewV2Request(op: .mark, outputId: pkt.outputId, packetId: pkt.packetId, anchor: "doc.v1:p-3#abcd12", note: "Check off task"))
        #expect(mark.ok)
        #expect(mark.anchorChip?.anchor == "doc.v1:p-3#abcd12")

        // Dry-run patch never mutates source file.
        let dryPatch = engine.run(ReviewV2Request(
            op: .patch,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            path: mdURL.path,
            anchor: "doc.v1:p-3#abcd12",
            dryRun: true,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask"
        ))
        #expect(dryPatch.ok, "\(dryPatch.message)")
        #expect(dryPatch.patch?.dryRun == true)
        #expect(dryPatch.patch?.committed == false)
        #expect(dryPatch.patch?.mutatedSource == false)
        #expect(try String(contentsOf: mdURL, encoding: .utf8) == original)

        // Stale baseDigest fails closed with conflict.
        let stalePatch = engine.run(ReviewV2Request(
            op: .patch,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            path: mdURL.path,
            anchor: "doc.v1:p-3#abcd12",
            dryRun: false,
            confirm: true,
            baseDigest: String(repeating: "0", count: 64),
            patchOp: "toggleTask"
        ))
        #expect(!stalePatch.ok && stalePatch.code == "conflict")

        // Explicit commit creates new CAS candidate without silently mutating original source.
        let commitPatch = engine.run(ReviewV2Request(
            op: .patch,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            path: mdURL.path,
            anchor: "doc.v1:p-3#abcd12",
            dryRun: false,
            confirm: true,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "toggleTask"
        ))
        #expect(commitPatch.ok && commitPatch.patch?.committed == true)
        let committedDigest = try #require(commitPatch.patch?.candidateDigest)
        let casURL = try artifacts.url(for: committedDigest)
        #expect(FileManager.default.fileExists(atPath: casURL.path))
        #expect(ArtifactStore.sha256(try Data(contentsOf: casURL)) == committedDigest)
        #expect(try String(contentsOf: mdURL, encoding: .utf8) == original)

        // Decision lifecycle: stale approve rejected, current approve succeeds.
        let badApprove = engine.run(ReviewV2Request(op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: "rev_stale"))
        #expect(!badApprove.ok && badApprove.code == "conflict")
        let reqChg = engine.run(ReviewV2Request(op: .requestChanges, outputId: pkt.outputId, packetId: pkt.packetId, note: "Round 2"))
        #expect(reqChg.ok && reqChg.decisions.first?.round == 2)
        let okApprove = engine.run(ReviewV2Request(op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId))
        #expect(okApprove.ok)

        // Project scar promotion through hig_flywheel.py Stage B gate.
        let badDir = dir.appendingPathComponent("bad")
        let goodDir = dir.appendingPathComponent("good")
        let cleanDir = dir.appendingPathComponent("clean")
        let projDir = dir.appendingPathComponent("proj")
        for d in [badDir, goodDir, cleanDir, projDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try "Avoid leverage buzzword.".write(to: badDir.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try "Use plain verbs.".write(to: goodDir.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try "Clear engineering spec.".write(to: cleanDir.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)

        let scar = engine.run(ReviewV2Request(
            op: .promoteScar,
            outputId: pkt.outputId,
            issueId: mark.anchors.first?.anchorId,
            bladeId: "faber.doc-v1",
            note: "No leverage buzzword",
            ruleTier: "project_rule",
            ruleId: "DOC-NO-LEVERAGE",
            detect: "leverage",
            rationale: "Plain English rule",
            projectRoot: projDir.path,
            badPath: badDir.path,
            goodPath: goodDir.path,
            cleanPath: cleanDir.path,
            apply: true
        ))
        #expect(scar.ok && scar.scar?.status == "PROMOTED", "\(scar.message)")
        #expect(FileManager.default.fileExists(atPath: projDir.appendingPathComponent(".faber/scars/faber.doc-v1/doc-no-leverage.yaml").path))
    }

    @Test("ReviewServeServer Mochie Canvas bridge enforces token auth, CSP, Range streaming, and chips")
    func reviewServeServerSecurityAndStreaming() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts)
        let payload = Data((0..<4096).map { UInt8($0 % 251) })
        let digest = try artifacts.put(payload)

        let server = ReviewServeServer(engine: engine, artifacts: artifacts)
        try server.start(port: 0)
        defer { server.stop() }

        let session = URLSession.shared
        // 1. HTML shell carries strict CSP sandbox header.
        let (_, htmlResp) = try await session.data(from: server.baseURL)
        let csp = (htmlResp as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Security-Policy") ?? ""
        #expect(csp.contains("sandbox allow-scripts"))

        // 2. Unauthenticated API call returns 401.
        let (_, unauthResp) = try await session.data(from: server.baseURL.appendingPathComponent("api/session"))
        #expect((unauthResp as? HTTPURLResponse)?.statusCode == 401)

        // 3. Authenticated Range byte-range streaming returns 206 exact slice.
        var req = URLRequest(url: server.baseURL.appendingPathComponent("api/artifact/\(digest)"))
        req.setValue("Bearer \(server.sessionToken)", forHTTPHeaderField: "Authorization")
        req.setValue("bytes=10-25", forHTTPHeaderField: "Range")
        let (slice, rangeResp) = try await session.data(for: req)
        #expect((rangeResp as? HTTPURLResponse)?.statusCode == 206)
        #expect(slice == payload.subdata(in: 10..<26))

        // 4. Bidirectional MochieAnchorChip round-trip.
        var chipReq = URLRequest(url: server.baseURL.appendingPathComponent("api/chip"))
        chipReq.httpMethod = "POST"
        chipReq.setValue("Bearer \(server.sessionToken)", forHTTPHeaderField: "Authorization")
        chipReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        chipReq.httpBody = try JSONEncoder().encode(
            MochieAnchorChip(packetId: "pkt_1", revisionId: "rev_1", bladeId: "faber.doc-v1", anchor: "doc.v1:p-1#aa", excerpt: "Hi")
        )
        let (_, chipResp) = try await session.data(for: chipReq)
        #expect((chipResp as? HTTPURLResponse)?.statusCode == 200)

        var evReq = URLRequest(url: server.baseURL.appendingPathComponent("api/events"))
        evReq.setValue("Bearer \(server.sessionToken)", forHTTPHeaderField: "Authorization")
        let (evData, _) = try await session.data(for: evReq)
        let evText = String(data: evData, encoding: .utf8) ?? ""
        #expect(evText.contains("doc.v1:p-1#aa"))
    }

    @Test("BladeWorkerPool reuses worker PID, recovers from SIGKILL crash, reaps idle workers, and evicts on digest drift")
    func bladeWorkerPoolLifecycleAndTrustPin() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = BladeWorkerPool(idleTimeoutSeconds: 0.25, baseBackoffSeconds: 0.02, maxBackoffSeconds: 0.1)
        defer { pool.shutdownAll() }

        let registry = BladeRegistry(trustStoreURL: dir.appendingPathComponent("empty-trust.json"), pool: pool)
        let docBlade = try #require(registry.discover().first { $0.manifest.id == "faber.doc-v1" })

        let mdURL = dir.appendingPathComponent("pool.md")
        try "# Hello Pool\n".write(to: mdURL, atomically: true, encoding: .utf8)

        // 1. Multiple RPCs reuse the exact same worker PID.
        let r1 = try registry.invoke(blade: docBlade, method: "match", params: ["path": .string(mdURL.path)])
        #expect(r1["matches"] == .bool(true))
        let pid1 = try #require(pool.workerPID(for: docBlade.manifest.id))

        let r2 = try registry.invoke(blade: docBlade, method: "manifest", params: [:])
        #expect(r2["id"] == .string("faber.doc-v1"))
        let pid2 = try #require(pool.workerPID(for: docBlade.manifest.id))
        #expect(pid1 == pid2)
        let snap1 = try #require(pool.workerSnapshot(for: docBlade.manifest.id))
        #expect(snap1.requestCount == 2)
        #expect(snap1.restartCount == 0)

        // 2. Simulated worker crash (SIGKILL) recovers transparently on next RPC with a new PID.
        #expect(Darwin.kill(pid1, SIGKILL) == 0)
        var exited = false
        for _ in 0..<50 {
            if Darwin.kill(pid1, 0) != 0 {
                exited = true
                break
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(exited)

        let r3 = try registry.invoke(blade: docBlade, method: "match", params: ["path": .string(mdURL.path)])
        #expect(r3["matches"] == .bool(true))
        let pid3 = try #require(pool.workerPID(for: docBlade.manifest.id))
        #expect(pid3 != pid1)
        let snap2 = try #require(pool.workerSnapshot(for: docBlade.manifest.id))
        #expect(snap2.restartCount >= 1)

        // 3. Idle reaping terminates idle workers cleanly (manual deterministic reap + timer).
        let manualReaped = pool.reapIdleWorkers(now: Date().addingTimeInterval(1.0))
        #expect(manualReaped >= 1)
        #expect(pool.workerPID(for: docBlade.manifest.id) == nil)

        // 4. Digest drift on a pinned project blade evicts any cached worker and denies invocation.
        let proj = dir.appendingPathComponent("pinned-proj")
        let bladeDir = proj.appendingPathComponent("myblade")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)
        let scriptURL = bladeDir.appendingPathComponent("blade.py")
        let initialScript = """
        import json, sys
        for line in sys.stdin:
            req = json.loads(line)
            if req.get("method") == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True,"v":1}}), flush=True)
        """
        try initialScript.write(to: scriptURL, atomically: true, encoding: .utf8)
        let digest = SHA256.hash(data: Data(initialScript.utf8)).map { String(format: "%02x", $0) }.joined()
        let trustURL = dir.appendingPathComponent("trusted.json")
        try JSONEncoder().encode(["acme.pinned": digest]).write(to: trustURL)
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.pinned
            manifestPath: myblade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)
        try """
        {"schemaVersion":"1.0","id":"acme.pinned","version":"0.1.0","displayName":"Pinned","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".pin"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)

        let pinnedRegistry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let pinnedBlade = try #require(pinnedRegistry.discover(projectRoot: proj).first { $0.manifest.id == "acme.pinned" })
        #expect(pinnedBlade.trusted)
        let pRes = try pinnedRegistry.invoke(blade: pinnedBlade, method: "ping", params: [:])
        #expect(pRes["v"] == .integer(1) || pRes["v"] == .number(1))
        #expect(pool.workerPID(for: "acme.pinned") != nil)

        // Tamper with script after discovery; pool must evict worker and throw untrusted!
        try (initialScript + "\n# tampered\n").write(to: scriptURL, atomically: true, encoding: .utf8)
        do {
            _ = try pinnedRegistry.invoke(blade: pinnedBlade, method: "ping", params: [:])
            Issue.record("Tampered pinned blade must fail closed with untrusted")
        } catch BladeRegistryError.untrusted {
            #expect(pool.workerPID(for: "acme.pinned") == nil)
        }
    }

    @Test("BladeManifestV1 round-trips uiTier, inspectorSchema, and actions with backward compatibility")
    func bladeManifestV1ExtendedSchemaRoundTrip() throws {
        let legacyJSON = """
        {"schemaVersion":"1.0","id":"acme.legacy","version":"1.0.0","displayName":"Legacy","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".leg"],"priority":10},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
        """
        let legacy = try JSONDecoder().decode(BladeManifestV1.self, from: Data(legacyJSON.utf8))
        #expect(legacy.uiTier == nil)
        #expect(legacy.inspectorSchema == nil)
        #expect(legacy.actions == nil)

        let extended = BladeManifestV1(
            id: "acme.studio",
            version: "2.0.0",
            displayName: "Studio Plugin",
            transport: .init(kind: "builtin"),
            match: .init(extensions: [".stu"], priority: 100),
            anchorSchemes: ["asset"],
            capabilities: .init(inspect: true, edit: true, scar: true, stream: true),
            quotaPolicy: .init(maxArtifactBytes: 65_536, maxFolderBytes: 1_048_576),
            permissions: .init(fs: "read-packet-only", network: false, exec: false),
            uiTier: .tier2Native,
            inspectorSchema: BladeInspectorSchema(
                schemaVersion: "1.0",
                title: "Layer Inspector",
                sections: [
                    BladeInspectorSection(
                        id: "transform",
                        title: "Transform",
                        fields: [
                            BladeInspectorField(key: "scale", label: "Scale", kind: "number", readOnly: false, unit: "x", min: 0.2, max: 1.5),
                            BladeInspectorField(key: "mode", label: "Appearance", kind: "enum", options: ["light", "dark"]),
                        ]
                    ),
                ]
            ),
            actions: [
                BladeActionDescriptor(
                    id: "studio.nudge-scale",
                    label: "Nudge Scale",
                    hook: "edit",
                    shortcut: "cmd+plus",
                    description: "Propose a dry-run scale adjustment.",
                    dryRunDefault: true,
                    destructive: false
                ),
            ]
        )
        let encoded = try JSONEncoder().encode(extended)
        let decoded = try JSONDecoder().decode(BladeManifestV1.self, from: encoded)
        #expect(decoded == extended)
        #expect(decoded.uiTier == .tier2Native)
        #expect(decoded.inspectorSchema?.sections.first?.fields.count == 2)
        #expect(decoded.actions?.first?.hook == "edit")

        let invalidTierJSON = legacyJSON.replacingOccurrences(of: "\"schemaVersion\":\"1.0\"", with: "\"schemaVersion\":\"1.0\",\"uiTier\":\"tier99_dylib\"")
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(BladeManifestV1.self, from: Data(invalidTierJSON.utf8))
        }
    }
}
