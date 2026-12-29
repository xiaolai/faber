import CryptoKit
import Darwin
import FaberProtocol
import FaberRust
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
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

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
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))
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
        let trustURL = dir.appendingPathComponent("trusted.json")
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.pinned
            manifestPath: myblade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)
        try """
        {"schemaVersion":"1.0","id":"acme.pinned","version":"0.1.0","displayName":"Pinned","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".pin"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        let digest = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        try JSONEncoder().encode(["acme.pinned": digest]).write(to: trustURL)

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

    @Test("Legacy ReviewCheckReceiptV2 decodes missing findings as [], handles out-of-range lines, disambiguates duplicate IDs, and caps >500 findings")
    func legacyFindingsDecodeAndTruncation() throws {
        let legacyJSON = """
        {"source":"faber.doc-v1","status":"PASS","blocking":0,"advisory":1,"digest":"\(String(repeating: "a", count: 64))","summary":"legacy row"}
        """
        let decoded = try JSONDecoder().decode(ReviewCheckReceiptV2.self, from: Data(legacyJSON.utf8))
        #expect(decoded.findings.isEmpty)
        #expect(decoded.truncated == nil)
        #expect(decoded.advisory == 1)

        // Blade payload emitting `detail`, `id`, and numeric `metric` decodes canonically.
        let bladeFindingJSON = """
        {"id":"DOC-MERMAID-BALANCE","anchor":"doc.v1:mmd#0","severity":"blocking","detail":"Unbalanced Mermaid.","metric":0.42}
        """
        let bladeFinding = try JSONDecoder().decode(ReviewFindingV2.self, from: Data(bladeFindingJSON.utf8))
        #expect(bladeFinding.id == "DOC-MERMAID-BALANCE")
        #expect(bladeFinding.ruleId == "DOC-MERMAID-BALANCE")
        #expect(bladeFinding.message == "Unbalanced Mermaid.")
        #expect(bladeFinding.severity == "blocking")
        #expect(bladeFinding.anchor == "doc.v1:mmd#0")
        #expect(bladeFinding.metric == .number(0.42))

        // Out-of-range line values must yield nil safely (never trap on Int conversion).
        let unsafeLines = ReviewV2Engine.parseFindings(.array([
            .object(["id": .string("L-U64"), "severity": .string("advisory"), "detail": .string("overflow"), "line": .unsigned(9_223_372_036_854_775_808)]),
            .object(["id": .string("L-FRAC"), "severity": .string("advisory"), "detail": .string("frac"), "line": .number(1.5)]),
            .object(["id": .string("L-HUGE"), "severity": .string("advisory"), "detail": .string("huge"), "line": .number(1e30)]),
            .object(["id": .string("L-OK"), "severity": .string("advisory"), "detail": .string("ok"), "line": .unsigned(42)]),
        ]))
        try #require(unsafeLines.all.count == 4)
        #expect(unsafeLines.all[0].line == nil)
        #expect(unsafeLines.all[1].line == nil)
        #expect(unsafeLines.all[2].line == nil)
        #expect(unsafeLines.all[3].line == 42)

        // Repeated rule IDs across different anchors get unique Identifiable IDs while preserving ruleId
        // in both direct ReviewCheckReceiptV2 decoding and ReviewV2Engine.parseFindings.
        let dupReceiptJSON = """
        {
          "source":"faber.code-diff","status":"FAIL","blocking":0,"advisory":2,"digest":"\(String(repeating: "f", count: 64))",
          "findings":[
            {"id":"CODE-UNWRAP","anchor":"code:a.swift:10","severity":"advisory","detail":"first"},
            {"id":"CODE-UNWRAP","anchor":"code:a.swift:20","severity":"advisory","detail":"second"}
          ]
        }
        """
        let dupReceipt = try JSONDecoder().decode(ReviewCheckReceiptV2.self, from: Data(dupReceiptJSON.utf8))
        try #require(dupReceipt.findings.count == 2)
        #expect(dupReceipt.findings[0].ruleId == "CODE-UNWRAP")
        #expect(dupReceipt.findings[1].ruleId == "CODE-UNWRAP")
        #expect(dupReceipt.findings[0].id != dupReceipt.findings[1].id)

        let dupIDs = ReviewV2Engine.parseFindings(.array([
            .object(["id": .string("CODE-UNWRAP"), "anchor": .string("code:a.swift:10"), "severity": .string("advisory"), "detail": .string("first")]),
            .object(["id": .string("CODE-UNWRAP"), "anchor": .string("code:a.swift:20"), "severity": .string("advisory"), "detail": .string("second")]),
        ]))
        try #require(dupIDs.all.count == 2)
        #expect(dupIDs.all[0].ruleId == "CODE-UNWRAP")
        #expect(dupIDs.all[1].ruleId == "CODE-UNWRAP")
        #expect(dupIDs.all[0].id != dupIDs.all[1].id)
    }

    @Test("ReviewV2Engine preserves findings[]/metric, truncates >500 with exact counts, replays view_ir without re-render, evicts >256 rows, and propagates projectRoot")
    func findingsPersistenceImmutableViewIRAndProjectRoot() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let proj = dir.appendingPathComponent("proj")
        let bladeDir = proj.appendingPathComponent("findings_blade")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)
        let scriptURL = bladeDir.appendingPathComponent("blade.py")
        let script = """
        import json, os, sys
        render_seq = 0
        for line in sys.stdin:
            req = json.loads(line)
            m = req.get("method")
            p = req.get("params") or {}
            if m == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            elif m == "match":
                path = str(p.get("path") or "")
                ok = path.endswith(".wv2") or path.endswith(".big")
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"matches":ok,"confidence":100 if ok else 0,"mediaType":"text/plain"}}), flush=True)
            elif m == "inspect":
                src = str(p.get("sourcePath") or "")
                if src.endswith(".big"):
                    findings = [
                        {"id":f"B-{i}","severity":"blocking" if i in (0, 510) else "advisory","detail":f"Item {i}"}
                        for i in range(520)
                    ]
                    print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"source":"acme.wv2","status":"FAIL","blocking":2,"advisory":518,"digest":"\(String(repeating: "d", count: 64))","summary":"520 findings","findings":findings}}), flush=True)
                else:
                    findings = [
                        {"id":"WV2-1","ruleId":"WV2-RULE-A","severity":"blocking","anchor":"ext:wv2:line-1","message":"First finding","line":1,"file":"sample.wv2","remediation":"Fix A","metric":0.75},
                        {"id":"WV2-2","severity":"advisory","anchor":"ext:wv2:line-2","detail":"Second blade detail","line":9223372036854775808},
                    ]
                    print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"source":"acme.wv2","status":"FAIL","blocking":1,"advisory":1,"digest":"\(String(repeating: "c", count: 64))","summary":"2 findings","findings":findings}}), flush=True)
            elif m == "render":
                render_seq += 1
                pkt = p.get("packet") or {}
                vm = p.get("viewMode") or "default"
                src_path = str(p.get("sourcePath") or "")
                content = open(src_path, "r", encoding="utf-8").read() if os.path.exists(src_path) else ""
                assert content in ("hello world", "big"), f"unexpected CAS source content: {content!r} at {src_path}"
                view = {
                    "schema":"review-view.v1",
                    "bladeId":"acme.wv2",
                    "packetId":pkt.get("packetId",""),
                    "revisionId":pkt.get("revisionId",""),
                    "surface":"document",
                    "compareMode":"none",
                    "title":"Rendered",
                    "subtitle":f"seq={render_seq},mode={vm},src={content}",
                    "metrics":[],
                    "items":[],
                    "overlays":[],
                    "controls":[],
                }
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":view}), flush=True)
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        let trustURL = dir.appendingPathComponent("trusted.json")
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.wv2
            manifestPath: findings_blade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)
        try """
        {"schemaVersion":"1.0","id":"acme.wv2","version":"0.1.0","displayName":"WV2","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".wv2",".big"],"priority":90},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":65536,"maxFolderBytes":1024},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        let digest = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        try JSONEncoder().encode(["acme.wv2": digest]).write(to: trustURL)

        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let ledgerURL = dir.appendingPathComponent("ledger.sqlite")
        let artifactsRoot = dir.appendingPathComponent("artifacts")
        let ledger = try SQLiteLedger(url: ledgerURL)
        let artifacts = ArtifactStore(root: artifactsRoot)
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: registry)

        let artifactURL = dir.appendingPathComponent("sample.wv2")
        try "hello world".write(to: artifactURL, atomically: true, encoding: .utf8)

        let opened = engine.run(ReviewV2Request(op: .open, path: artifactURL.path, projectRoot: proj.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)
        let receipt = try #require(pkt.checkReceipts.first)
        #expect(receipt.blocking == 1)
        #expect(receipt.advisory == 1)
        try #require(receipt.findings.count == 2)
        #expect(receipt.findings[0].ruleId == "WV2-RULE-A")
        #expect(receipt.findings[0].message == "First finding")
        #expect(receipt.findings[0].remediation == "Fix A")
        #expect(receipt.findings[0].metric == .number(0.75))
        #expect(receipt.findings[1].ruleId == "WV2-2")
        #expect(receipt.findings[1].message == "Second blade detail")
        #expect(receipt.findings[1].line == nil)

        let viewRef = try #require(pkt.derivedArtifacts.first { $0.role == "view_ir" })
        #expect(viewRef.mediaType == "application/vnd.faber.review-view.v1+json")
        #expect(artifacts.exists(viewRef.digest))
        #expect(opened.view?.subtitle == "seq=1,mode=default,src=hello world")

        // Delete original source AND open a brand-new engine/registry/pool: CAS view_ir replays with ZERO worker spawn!
        try FileManager.default.removeItem(at: artifactURL)
        let freshPool = BladeWorkerPool()
        defer { freshPool.shutdownAll() }
        let freshEngine = ReviewV2Engine(
            ledger: try SQLiteLedger(url: ledgerURL),
            artifacts: ArtifactStore(root: artifactsRoot),
            registry: BladeRegistry(trustStoreURL: trustURL, pool: freshPool)
        )
        let reloaded = freshEngine.run(ReviewV2Request(op: .packet, outputId: pkt.outputId, packetId: pkt.packetId))
        #expect(reloaded.ok)
        #expect(reloaded.packet?.checkReceipts.first?.findings.first?.metric == .number(0.75))
        #expect(reloaded.view?.subtitle == "seq=1,mode=default,src=hello world")
        #expect(freshPool.workerPID(for: "acme.wv2") == nil)

        // Calling with viewMode override + projectRoot spawns worker on freshPool and renders from CAS source!
        let rerendered = freshEngine.run(ReviewV2Request(op: .packet, outputId: pkt.outputId, packetId: pkt.packetId, projectRoot: proj.path, viewMode: "compact"))
        #expect(rerendered.ok)
        #expect(rerendered.view?.subtitle == "seq=1,mode=compact,src=hello world")
        #expect(freshPool.workerPID(for: "acme.wv2") != nil)
        #expect(freshPool.workerSnapshot(for: "acme.wv2")?.requestCount == 1)

        // End-to-end >500 findings truncation keeps exact blocking/advisory counts including blocking past cutoff.
        let bigURL = dir.appendingPathComponent("many.big")
        try "big".write(to: bigURL, atomically: true, encoding: .utf8)
        let bigOpened = engine.run(ReviewV2Request(op: .open, path: bigURL.path, projectRoot: proj.path))
        #expect(bigOpened.ok, "\(bigOpened.message)")
        let bigPkt = try #require(bigOpened.packet)
        let bigReloaded = freshEngine.run(ReviewV2Request(op: .packet, outputId: bigPkt.outputId, packetId: bigPkt.packetId))
        let bigReceipt = try #require(bigReloaded.packet?.checkReceipts.first)
        #expect(bigReceipt.blocking == 2)
        #expect(bigReceipt.advisory == 518)
        #expect(bigReceipt.truncated == true)
        #expect(bigReceipt.findings.count == 500)

        // LRU quota eviction must drain >256 evictable rows while protecting latest packet's source + view_ir.
        try ledger.reviewTransaction {
            let insertSQL = String(cString: faber_review_v2_sql(23)!)
            for i in 0..<300 {
                let d = String(format: "%064x", i + 1)
                try ledger.query(insertSQL, [d, pkt.outputId, "pkt_old_\(i)", "bundle_leaf", "application/octet-stream", "100", String(i + 1)])
            }
            try engine.enforceDerivedQuotaLocked(outputId: pkt.outputId, maxFolderBytes: 1)
            let remaining = try ledger.query(String(cString: faber_review_v2_sql(25)!), [pkt.outputId, "400"])
            let remainingPairs = Set(remaining.compactMap { row -> String? in
                guard let d = row[0], let p = row[1] else { return nil }
                return "\(p):\(d)"
            })
            #expect(remainingPairs == Set(["\(pkt.packetId):\(pkt.sourceRef.digest)", "\(pkt.packetId):\(viewRef.digest)"]))
        }
    }

    @Test("storeBundleDirectory emits deterministic faber-bundle-manifest.v1, rejects escaping symlinks/Mach-O, and enforces cumulative quota")
    func storeBundleDirectorySecurityAndQuota() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))
        let quota = BladeManifestV1.QuotaPolicy(maxArtifactBytes: 4096, maxFolderBytes: 16384)

        // 1. Two identical non-.icon bundles created in opposite file order yield identical manifest bytes & digest.
        let bundle = dir.appendingPathComponent("AppIcon.appiconset")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try "{\"images\":[]}".write(to: bundle.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        try "hello".write(to: bundle.appendingPathComponent("nested/meta.txt"), atomically: true, encoding: .utf8)
        try Data().write(to: bundle.appendingPathComponent(".keep")) // 0-byte file must succeed when quota fits.

        let mirror = dir.appendingPathComponent("Mirror.appiconset")
        try FileManager.default.createDirectory(at: mirror.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data().write(to: mirror.appendingPathComponent(".keep"))
        try "hello".write(to: mirror.appendingPathComponent("nested/meta.txt"), atomically: true, encoding: .utf8)
        try "{\"images\":[]}".write(to: mirror.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)

        let first = try engine.storeBundleDirectory(url: bundle, mediaType: "application/octet-stream", quota: quota)
        let firstMirror = try engine.storeBundleDirectory(url: mirror, mediaType: "application/octet-stream", quota: quota)
        let manifestData = try artifacts.read(first.digest)
        let mirrorData = try artifacts.read(firstMirror.digest)
        #expect(firstMirror.digest == first.digest)
        #expect(mirrorData == manifestData)

        let manifest = try JSONDecoder().decode(ReviewV2Engine.BundleManifestV1.self, from: manifestData)
        #expect(manifest.schema == "faber-bundle-manifest.v1")
        #expect(manifest.files.map(\.path) == [".keep", "Contents.json", "nested/meta.txt"])
        #expect(first.primaryDerivedRole == "bundle_manifest")
        #expect(first.derivedArtifacts.contains { $0.role == "bundle_manifest" && $0.digest == first.digest })
        for f in manifest.files {
            #expect(artifacts.exists(f.sha256))
        }

        // Modifying a non-icon.json file changes manifest digest.
        try "hello-v2".write(to: bundle.appendingPathComponent("nested/meta.txt"), atomically: true, encoding: .utf8)
        let second = try engine.storeBundleDirectory(url: bundle, mediaType: "application/octet-stream", quota: quota)
        #expect(second.digest != first.digest)

        // 2. Cumulative quota exceeded across multiple files fails closed.
        let tightQuota = BladeManifestV1.QuotaPolicy(maxArtifactBytes: 15, maxFolderBytes: 1024)
        #expect(throws: Error.self) {
            _ = try engine.storeBundleDirectory(url: bundle, quota: tightQuota)
        }

        // 3. Mach-O executable dropped inside bundle is rejected fail-closed.
        let badExecBundle = dir.appendingPathComponent("Exec.appiconset")
        try FileManager.default.createDirectory(at: badExecBundle, withIntermediateDirectories: true)
        try "{}".write(to: badExecBundle.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
        try Data([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]).write(to: badExecBundle.appendingPathComponent("disguised.bin"))
        do {
            _ = try engine.storeBundleDirectory(url: badExecBundle, quota: quota)
            Issue.record("Bundle containing Mach-O header must be rejected fail-closed")
        } catch {
            #expect(error.localizedDescription.contains("executable"))
        }

        // 4. Symlink escaping bundle root is rejected fail-closed.
        let outside = dir.appendingPathComponent("outside.txt")
        try "secret".write(to: outside, atomically: true, encoding: .utf8)
        let symlinkBundle = dir.appendingPathComponent("Sym.appiconset")
        try FileManager.default.createDirectory(at: symlinkBundle, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: symlinkBundle.appendingPathComponent("escape.txt"), withDestinationURL: outside)
        do {
            _ = try engine.storeBundleDirectory(url: symlinkBundle, quota: quota)
            Issue.record("Bundle containing escaping symlink must be rejected fail-closed")
        } catch {
            #expect(error.localizedDescription.contains("escapes bundle root"))
        }
    }

    @Test("ReviewV2Engine runPatch handles .icon directory bundles cleanly with dry-run preview, manifest checks, and CAS commit")
    func iconDirectoryBundlePatchPreviewAndCommit() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        // Build a valid minimal .icon directory bundle with 1x1 PNG asset.
        let iconBundle = dir.appendingPathComponent("Claviger.icon", isDirectory: true)
        let assetsDir = iconBundle.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        let pngURL = assetsDir.appendingPathComponent("fg.png")
        try pngData.write(to: pngURL)

        let iconJSONURL = iconBundle.appendingPathComponent("icon.json")
        let iconJSON = """
        {
          "fill": { "solid": "extended-srgb:0.10000,0.20000,0.30000,1.00000" },
          "groups": [
            {
              "name": "foreground",
              "specular": false,
              "shadow": { "kind": "none", "opacity": 0.0 },
              "translucency": { "enabled": false, "value": 0.0 },
              "layers": [
                {
                  "image-name": "fg.png",
                  "name": "fg",
                  "glass": false,
                  "position": { "scale": 0.90, "translation-in-points": [0, 0] }
                }
              ]
            }
          ],
          "supported-platforms": {
            "circles": ["watchOS"],
            "squares": "shared"
          }
        }
        """
        try iconJSON.write(to: iconJSONURL, atomically: true, encoding: .utf8)
        let iconJSONBytes = try Data(contentsOf: iconJSONURL)
        let iconJSONDigest = ArtifactStore.sha256(iconJSONBytes)

        // 1. Open .icon directory bundle packet.
        let opened = engine.run(ReviewV2Request(op: .open, path: iconBundle.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)
        #expect(pkt.bladeId == "faber.icon-asset")
        #expect(pkt.derivedArtifacts.contains { $0.role == "bundle_manifest" })

        // 2. Dry-run Patch Preview passing the packet's bundle manifest digest succeeds and targets icon.json!
        let dryPatch = engine.run(ReviewV2Request(
            op: .patchPreview,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            bladeId: pkt.bladeId,
            path: iconBundle.path,
            dryRun: true,
            confirm: false,
            baseDigest: pkt.sourceRef.digest,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.82)]
        ))
        #expect(dryPatch.ok, "\(dryPatch.message)")
        let preview = try #require(dryPatch.patch)
        #expect(preview.dryRun == true)
        #expect(preview.committed == false)
        #expect(preview.mutatedSource == false)
        #expect(preview.baseDigest == iconJSONDigest)
        #expect(try Data(contentsOf: iconJSONURL) == iconJSONBytes)

        // 3. Stale baseDigest fails closed with conflict.
        let stale = engine.run(ReviewV2Request(
            op: .patch,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            bladeId: pkt.bladeId,
            path: iconBundle.path,
            dryRun: false,
            confirm: true,
            baseDigest: String(repeating: "0", count: 64),
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.82)]
        ))
        #expect(!stale.ok && stale.code == "conflict")

        // 4. Explicit commit stores verified candidate icon.json bytes in CAS without mutating source bundle.
        let commit = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op_icon_bundle_1",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            bladeId: pkt.bladeId,
            path: iconBundle.path,
            dryRun: false,
            confirm: true,
            baseDigest: preview.baseDigest,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.82)]
        ))
        #expect(commit.ok, "\(commit.message)")
        #expect(commit.patch?.committed == true)
        #expect(commit.patch?.mutatedSource == false)
        let candidateDigest = try #require(commit.patch?.candidateDigest)
        let casData = try artifacts.read(candidateDigest)
        let casText = String(decoding: casData, as: UTF8.self)
        #expect(casText.contains("0.82"))
        #expect(try Data(contentsOf: iconJSONURL) == iconJSONBytes)

        // 5. Mutating a sibling asset inside the .icon bundle invalidates manifest integrity
        // even when a fresh commit supplies the unchanged icon.json baseDigest from preview!
        var tamperedPNG = pngData
        tamperedPNG.append(0x00)
        try tamperedPNG.write(to: pngURL)
        let tamperedFreshCommit = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op_icon_bundle_after_tamper",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            bladeId: pkt.bladeId,
            path: iconBundle.path,
            dryRun: false,
            confirm: true,
            baseDigest: preview.baseDigest,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.80)]
        ))
        #expect(!tamperedFreshCommit.ok && tamperedFreshCommit.code == "conflict")

        // 5b. Retrying the already-committed operationId still replays its stored receipt after sibling change
        // across preview.baseDigest, packet.sourceRef.digest, and omitted baseDigest.
        for replayBase: String? in [preview.baseDigest, pkt.sourceRef.digest, nil] {
            let replayedCommit = engine.run(ReviewV2Request(
                op: .patch,
                operationId: "op_icon_bundle_1",
                outputId: pkt.outputId,
                packetId: pkt.packetId,
                revisionId: pkt.revisionId,
                bladeId: pkt.bladeId,
                path: iconBundle.path,
                dryRun: false,
                confirm: true,
                baseDigest: replayBase,
                patchOp: "icon.set-scale",
                patchParams: ["layerName": .string("fg"), "scale": .number(0.82)]
            ))
            #expect(replayedCommit.ok && replayedCommit.patch?.committed == true)
            #expect(replayedCommit.patch?.patchId == commit.patch?.patchId)
            #expect(replayedCommit.patch?.candidateDigest == candidateDigest)
        }

        // 5b-2. Pointing path directly at icon.json for a bundle packet cannot bypass bundle manifest checks.
        let fileBypass = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op_icon_file_bypass",
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId,
            bladeId: pkt.bladeId,
            path: iconJSONURL.path,
            dryRun: false,
            confirm: true,
            baseDigest: preview.baseDigest,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.80)]
        ))
        #expect(!fileBypass.ok && fileBypass.code == "conflict")

        // 5b-3. Mismatched packetId + outputId fails closed with denied.
        let mismatchedOutput = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op_icon_mismatch_output",
            outputId: "out_wrong_output",
            packetId: pkt.packetId,
            bladeId: pkt.bladeId,
            path: iconBundle.path,
            dryRun: false,
            confirm: true,
            baseDigest: preview.baseDigest,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.80)]
        ))
        #expect(!mismatchedOutput.ok && mismatchedOutput.code == "denied")

        // 5c. Unknown packetId fails closed with denied instead of bypassing bundle manifest verification.
        let unknownPacket = engine.run(ReviewV2Request(
            op: .patch,
            operationId: "op_icon_unknown_pkt",
            packetId: "pkt_does_not_exist",
            bladeId: pkt.bladeId,
            path: iconBundle.path,
            dryRun: false,
            confirm: true,
            baseDigest: preview.baseDigest,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.80)]
        ))
        #expect(!unknownPacket.ok && unknownPacket.code == "denied")

        // 6. Symlinked icon.json inside a .icon bundle is rejected fail-closed with denied.
        let symBundle = dir.appendingPathComponent("Symlink.icon", isDirectory: true)
        try FileManager.default.createDirectory(at: symBundle, withIntermediateDirectories: true)
        let outsideJSON = dir.appendingPathComponent("outside-icon.json")
        try iconJSON.write(to: outsideJSON, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: symBundle.appendingPathComponent("icon.json"), withDestinationURL: outsideJSON)
        let symPatch = engine.run(ReviewV2Request(
            op: .patchPreview,
            bladeId: "faber.icon-asset",
            path: symBundle.path,
            dryRun: true,
            confirm: false,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("fg"), "scale": .number(0.80)]
        ))
        #expect(!symPatch.ok && symPatch.code == "denied")
    }

    @Test("ReviewV2SourcePathsStore and verifyLocalSourcePath enforce bounds, symlink/FIFO rejection, and safe legacy migration")
    func sourcePathsAndVerifySourceHardening() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-sp-hard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Negative sourceBytes must never match an empty file.
        let emptyFile = dir.appendingPathComponent("empty.txt")
        try Data().write(to: emptyFile)
        let emptyDigest = ArtifactStore.sha256(Data())
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_empty",
            sourceDigest: emptyDigest,
            sourceBytes: 0,
            isBundle: false,
            candidatePath: emptyFile.path
        ) == emptyFile.path)
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_empty",
            sourceDigest: emptyDigest,
            sourceBytes: -1,
            isBundle: false,
            candidatePath: emptyFile.path
        ) == nil)
        let oversizeFile = dir.appendingPathComponent("too-big.bin")
        let overLimitSize = ReviewV2Engine.maxVerifyFileBytes + 1
        #expect(FileManager.default.createFile(atPath: oversizeFile.path, contents: nil))
        let overHandle = try FileHandle(forWritingTo: oversizeFile)
        try overHandle.truncate(atOffset: UInt64(overLimitSize))
        try overHandle.close()
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_oversize_file",
            sourceDigest: emptyDigest,
            sourceBytes: overLimitSize,
            isBundle: false,
            candidatePath: oversizeFile.path
        ) == nil)

        // 2. Path traversal, relative path, NUL byte, and symlink/FIFO are rejected fail-closed.
        let realFile = dir.appendingPathComponent("real.txt")
        let payload = Data("hello".utf8)
        try payload.write(to: realFile)
        let realDigest = ArtifactStore.sha256(payload)
        let symFile = dir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: symFile, withDestinationURL: realFile)
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_sym",
            sourceDigest: realDigest,
            sourceBytes: payload.count,
            isBundle: false,
            candidatePath: symFile.path
        ) == nil)
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_rel",
            sourceDigest: realDigest,
            sourceBytes: payload.count,
            isBundle: false,
            candidatePath: "relative/real.txt"
        ) == nil)
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_dotdot",
            sourceDigest: realDigest,
            sourceBytes: payload.count,
            isBundle: false,
            candidatePath: "\(dir.path)/../\(dir.lastPathComponent)/real.txt"
        ) == nil)
        let fifoPath = dir.appendingPathComponent("pipe.fifo").path
        #expect(mkfifo(fifoPath, 0o600) == 0)
        #expect(ReviewV2Engine.verifyLocalSourcePath(
            outputId: "out_fifo",
            sourceDigest: emptyDigest,
            sourceBytes: 0,
            isBundle: false,
            candidatePath: fifoPath
        ) == nil)

        // 3. Direct ReviewV2SourcePathsStore.persist rejects invalid inputs and enforces entry/byte caps.
        let storeURL = dir.appendingPathComponent("review-source-paths.json")
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: "", path: "/tmp/a.txt", at: storeURL)
        }
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: String(repeating: "a", count: 257), path: "/tmp/a.txt", at: storeURL)
        }
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: "ok", path: "relative/path.txt", at: storeURL)
        }
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: "ok", path: "/tmp/../escape.txt", at: storeURL)
        }
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: "ok", path: "/" + String(repeating: "p", count: 4096), at: storeURL)
        }

        let cappedStoreURL = dir.appendingPathComponent("capped-source-paths.json")
        var fullDict: [String: String] = [:]
        for i in 0..<ReviewV2SourcePathsStore.maxEntries {
            fullDict["out_\(i)"] = "/tmp/item_\(i).png"
        }
        let fullData = try JSONEncoder().encode(fullDict)
        try fullData.write(to: cappedStoreURL)
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: "out_overflow", path: "/tmp/overflow.png", at: cappedStoreURL)
        }
        // Updating an existing entry at the cap succeeds.
        let updated = try ReviewV2SourcePathsStore.persist(outputId: "out_0", path: "/tmp/updated.png", at: cappedStoreURL)
        #expect(updated["out_0"] == "/tmp/updated.png")

        let oversizeStoreURL = dir.appendingPathComponent("oversize-source-paths.json")
        let bigValidEntry = "/" + String(repeating: "x", count: 3000)
        var oversizeDict: [String: String] = [:]
        for i in 0..<720 { oversizeDict["k_\(i)"] = bigValidEntry }
        let oversizeJSON = try JSONEncoder().encode(oversizeDict)
        #expect(oversizeJSON.count > ReviewV2SourcePathsStore.maxStoreBytes)
        try oversizeJSON.write(to: oversizeStoreURL)
        #expect(ReviewV2SourcePathsStore.load(from: oversizeStoreURL).isEmpty)
        #expect(throws: (any Error).self) {
            try ReviewV2SourcePathsStore.persist(outputId: "out_big", path: "/tmp/a.png", at: oversizeStoreURL)
        }

        // 4. Isolated custom DaemonPaths does not inherit profile legacy file; explicit legacy migration seeds entries cleanly.
        let customRoot = dir.appendingPathComponent("custom-daemon", isDirectory: true)
        let customPaths = DaemonPaths(rootURL: customRoot)
        #expect(ReviewV2SourcePathsStore.legacyStoreURLIfSameProfile(paths: customPaths) == nil)
        #expect(ReviewV2SourcePathsStore.load(paths: customPaths).isEmpty)

        let legacyFile = dir.appendingPathComponent("legacy-source-paths.json")
        let migratedFile = dir.appendingPathComponent("migrated-source-paths.json")
        try ReviewV2SourcePathsStore.persist(outputId: "legacy_1", path: "/tmp/legacy.png", at: legacyFile)
        let migrated = try ReviewV2SourcePathsStore.persist(
            outputId: "new_2",
            path: "/tmp/new.png",
            at: migratedFile,
            legacyFallbackURL: legacyFile
        )
        #expect(migrated["legacy_1"] == "/tmp/legacy.png")
        #expect(migrated["new_2"] == "/tmp/new.png")
    }
}
