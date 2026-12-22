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
}
