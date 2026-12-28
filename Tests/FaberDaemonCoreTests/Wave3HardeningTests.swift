import Darwin
import FaberProtocol
import FaberRuntime
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Wave 3 hardening: ReviewServeServer, ArtifactStore, ReviewV2Engine, BladePacketMailbox", .serialized)
struct Wave3HardeningTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func connectLoopback(port: UInt16) throws -> Int32 {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard rc == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED)
        }
        return fd
    }

    private func sendAll(_ fd: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EPIPE) }
                sent += n
            }
        }
    }

    private func readAllHTTP(_ fd: Int32) throws -> String {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return String(decoding: out, as: UTF8.self)
    }

    @Test("ReviewServeServer returns 413 on oversized body, rejects uppercase hex, and stays responsive during slow client")
    func reviewServeServerHardening() throws {
        let dir = try makeTempDir("faber-wave3-serve")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let blob = Data("hello-review-serve".utf8)
        let digest = try artifacts.put(blob)

        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))
        let server = ReviewServeServer(engine: engine, artifacts: artifacts)
        try server.start()
        defer { server.stop() }

        // 1. Hold a slow client open mid-request headers without sending \r\n\r\n.
        let slowFD = try connectLoopback(port: server.port)
        defer { Darwin.close(slowFD) }
        try sendAll(slowFD, Data("GET /api/session HTTP/1.1\r\n".utf8))

        // 2. Concurrent client must complete immediately (not blocked by slow client on accept queue).
        let fastFD = try connectLoopback(port: server.port)
        defer { Darwin.close(fastFD) }
        let fastReq = "GET /api/session HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nConnection: close\r\n\r\n"
        try sendAll(fastFD, Data(fastReq.utf8))
        let fastResp = try readAllHTTP(fastFD)
        #expect(fastResp.hasPrefix("HTTP/1.1 200 OK\r\n"))

        // 3. Content-Length > 1_048_576 returns HTTP 413 Payload Too Large.
        let bigFD = try connectLoopback(port: server.port)
        defer { Darwin.close(bigFD) }
        let bigReq = "POST /api/action HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nContent-Length: 1048577\r\nConnection: close\r\n\r\n"
        try sendAll(bigFD, Data(bigReq.utf8))
        let bigResp = try readAllHTTP(bigFD)
        #expect(bigResp.hasPrefix("HTTP/1.1 413 Payload Too Large\r\n"))

        // 4. Lowercase hex digest serves 200; uppercase hex digest is rejected with 404.
        let lowerFD = try connectLoopback(port: server.port)
        defer { Darwin.close(lowerFD) }
        let lowerReq = "GET /api/artifact/\(digest) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nConnection: close\r\n\r\n"
        try sendAll(lowerFD, Data(lowerReq.utf8))
        let lowerResp = try readAllHTTP(lowerFD)
        #expect(lowerResp.hasPrefix("HTTP/1.1 200 OK\r\n"))
        #expect(lowerResp.hasSuffix("hello-review-serve"))

        let upperFD = try connectLoopback(port: server.port)
        defer { Darwin.close(upperFD) }
        let upperReq = "GET /api/artifact/\(digest.uppercased()) HTTP/1.1\r\nHost: 127.0.0.1\r\nAuthorization: Bearer \(server.sessionToken)\r\nConnection: close\r\n\r\n"
        try sendAll(upperFD, Data(upperReq.utf8))
        let upperResp = try readAllHTTP(upperFD)
        #expect(upperResp.hasPrefix("HTTP/1.1 404 Not Found\r\n"))
    }

    @Test("ArtifactStore.read(maxBytes:) enforces bound directly on openat fd and rejects uppercase digests")
    func artifactStoreBoundedRead() throws {
        let dir = try makeTempDir("faber-wave3-cas")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ArtifactStore(root: dir.appendingPathComponent("artifacts/sha256"))
        let payload = Data(repeating: 0x5A, count: 64)
        let digest = try store.put(payload)

        #expect(try store.read(digest, maxBytes: 64) == payload)
        #expect(throws: ArtifactStore.Failure.self) {
            _ = try store.read(digest, maxBytes: 63)
        }
        #expect(throws: ArtifactStore.Failure.self) {
            _ = try store.read(digest.uppercased(), maxBytes: 128)
        }

        let paths = DaemonPaths(rootURL: dir)
        #expect(ReviewV2Engine.readArtifactBlob(digest: digest, paths: paths, maxBytes: 64) == payload)
        #expect(ReviewV2Engine.readArtifactBlob(digest: digest, paths: paths, maxBytes: 63) == nil)
        #expect(ReviewV2Engine.readArtifactBlob(digest: digest.uppercased(), paths: paths, maxBytes: 128) == nil)
    }

    @Test("ReviewCheckReceiptV2 and tallyCheckCounts clamp negative counts and match blocking case-insensitively")
    func negativeBlockingClampAndCaseInsensitiveTally() throws {
        let sha = String(repeating: "a", count: 64)
        let finding = ReviewFindingV2(id: "F1", severity: "BLOCKING", message: "Real blocker")
        let constructed = ReviewCheckReceiptV2(
            source: "faber.doc-v1",
            status: .pass,
            blocking: -4,
            advisory: -2,
            digest: sha,
            findings: [finding]
        )
        #expect(constructed.blocking == 0)
        #expect(constructed.advisory == 0)

        let rawJSON = """
        {"source":"faber.doc-v1","status":"PASS","blocking":-5,"advisory":-3,"digest":"\(sha)","findings":[{"id":"F1","severity":"Blocking","message":"Tampered count"}]}
        """
        let decoded = try JSONDecoder().decode(ReviewCheckReceiptV2.self, from: Data(rawJSON.utf8))
        #expect(decoded.blocking == 0)
        #expect(decoded.advisory == 0)

        let tallied = ReviewV2Engine.tallyCheckCounts(
            findings: decoded.findings,
            claimedBlocking: -5,
            claimedAdvisory: -3
        )
        #expect(tallied.blocking == 1)
        #expect(tallied.advisory == 0)

        let advTallied = ReviewV2Engine.tallyCheckCounts(
            findings: [ReviewFindingV2(id: "A1", severity: "advisory", message: "Real advisory")],
            claimedBlocking: 0,
            claimedAdvisory: 0
        )
        #expect(advTallied.blocking == 0)
        #expect(advTallied.advisory == 1)

        let dir = try makeTempDir("faber-wave3-tally")
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))
        try engine.ensureSchema()

        let mdURL = dir.appendingPathComponent("neg.md")
        try "# Clean doc\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let srcBytes = try Data(contentsOf: mdURL)
        let srcDigest = try artifacts.put(srcBytes)
        let pkt = ReviewPacketV2(
            packetId: "pkt_neg_block",
            outputId: "out_neg_block",
            revisionId: "rev_1_neg",
            sequence: 1,
            bladeId: "faber.doc-v1",
            sourceRef: ReviewArtifactRef(digest: srcDigest, mediaType: "text/markdown", bytes: srcBytes.count),
            sourceTitle: "neg.md",
            checkReceipts: [decoded]
        )
        let pktJSON = String(data: try JSONEncoder().encode(pkt), encoding: .utf8) ?? "{}"
        _ = try ledger.reviewTransaction {
            try ledger.query(
                "INSERT INTO review_v2_packets (packet_id, output_id, revision_id, sequence, blade_id, slot, round, source_sha256, media_type, payload_json, created_at_ms) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)",
                [pkt.packetId, pkt.outputId, pkt.revisionId, "1", pkt.bladeId, "main", "1", srcDigest, "text/markdown", pktJSON, "1000"]
            )
        }

        let attention = engine.run(ReviewV2Request(op: .attention))
        #expect(attention.ok, "\(attention.message)")
        #expect(attention.attention?.blockingTotal == 1)
        #expect(attention.attention?.items.first?.reasons.contains("blocking") == true)

        let approve = engine.run(ReviewV2Request(
            op: .approve,
            outputId: pkt.outputId,
            packetId: pkt.packetId,
            revisionId: pkt.revisionId
        ))
        #expect(!approve.ok && approve.code == "conflict")
    }

    @Test("Packetless .icon runPatch derives outputId from bundle manifest digest matching openArtifact")
    func packetlessIconOutputIdParity() throws {
        let dir = try makeTempDir("faber-wave3-iconid")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        let iconBundle = dir.appendingPathComponent("Parity.icon", isDirectory: true)
        let assetsDir = iconBundle.appendingPathComponent("Assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)
        let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let pngData = try #require(Data(base64Encoded: pngBase64))
        try pngData.write(to: assetsDir.appendingPathComponent("glyph.png"))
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
                  "image-name": "glyph.png",
                  "name": "Glyph",
                  "glass": false,
                  "position": { "scale": 0.90, "translation-in-points": [0, 0] }
                }
              ]
            }
          ],
          "supported-platforms": { "circles": ["watchOS"], "squares": "shared" }
        }
        """
        try iconJSON.write(to: iconBundle.appendingPathComponent("icon.json"), atomically: true, encoding: .utf8)

        let manifest = try #require(ReviewBundleManifestDigest.compute(directoryURL: iconBundle))
        let expectedOutputId = "out_\(manifest.digest.prefix(12))"

        let preview = engine.run(ReviewV2Request(
            op: .patchPreview,
            bladeId: "faber.icon-asset",
            path: iconBundle.path,
            patchOp: "icon.set-scale",
            patchParams: ["layerName": .string("Glyph"), "scale": .number(0.85)]
        ))
        #expect(preview.ok, "\(preview.message)")
        #expect(preview.patch?.outputId == expectedOutputId)

        let opened = engine.run(ReviewV2Request(op: .open, path: iconBundle.path))
        #expect(opened.ok, "\(opened.message)")
        #expect(opened.packet?.outputId == expectedOutputId)
    }

    @Test("BladePacketMailbox fails closed on missing paths, top-level symlinks, and nested symlinks")
    func bladePacketMailboxFailClosed() throws {
        let dir = try makeTempDir("faber-wave3-mailbox")
        defer { try? FileManager.default.removeItem(at: dir) }

        let mailboxDir = try BladePacketMailbox.createWorkerMailbox(bladeId: "test.mailbox", dataDir: dir)
        defer { BladePacketMailbox.removeDirectory(mailboxDir) }

        // 1. Missing absolute path must throw stagingFailed (never pass through raw host path).
        let missing = dir.appendingPathComponent("does-not-exist.txt")
        #expect(throws: BladeSandboxError.self) {
            _ = try BladePacketMailbox.stageRequestParams(["path": .string(missing.path)], mailboxDir: mailboxDir, requestId: 1)
        }

        // 2. Top-level symlink must throw stagingFailed.
        let target = dir.appendingPathComponent("real.txt")
        try Data("secret".utf8).write(to: target)
        let topLink = dir.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: topLink, withDestinationURL: target)
        #expect(throws: BladeSandboxError.self) {
            _ = try BladePacketMailbox.stageRequestParams(["path": .string(topLink.path)], mailboxDir: mailboxDir, requestId: 2)
        }

        // 3. Nested symlink inside a directory (even pointing within the same directory) must throw stagingFailed.
        let bundle = dir.appendingPathComponent("bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let innerFile = bundle.appendingPathComponent("inner.txt")
        try Data("hello".utf8).write(to: innerFile)
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("nested-link.txt"), withDestinationURL: innerFile)
        #expect(throws: BladeSandboxError.self) {
            _ = try BladePacketMailbox.stageRequestParams(["path": .string(bundle.path)], mailboxDir: mailboxDir, requestId: 3)
        }

        // 4. Clean regular file stages inside mailbox with mode 0o400.
        let clean = try BladePacketMailbox.stageRequestParams(["path": .string(target.path)], mailboxDir: mailboxDir, requestId: 4)
        defer { if let c = clean.cleanupDir { BladePacketMailbox.removeDirectory(c) } }
        guard case .string(let stagedPath) = clean.params["path"] else {
            Issue.record("Expected rewritten string path")
            return
        }
        #expect(stagedPath != target.path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: stagedPath)) == Data("secret".utf8))
        var st = stat()
        #expect(lstat(stagedPath, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o400)
    }

    @Test("UnixSocketPool evicts pooled socket when server restarts on a new socket inode")
    func unixSocketPoolEvictsStaleInode() throws {
        let dir = URL(fileURLWithPath: "/tmp/faber-w3-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = DaemonPaths(rootURL: dir)

        let service1 = try FaberDaemonService(paths: paths)
        try service1.start()
        defer { service1.stop() }
        let client = FaberDaemonClient(paths: paths, timeout: 10, launch: { throw POSIXError(.ENOENT) })
        _ = try client.call("daemon.health")

        // Simulate stale inode replacement by recording a fresh socket under old inode while starting a new server.
        let staleInode = try #require(UnixSocketPool.socketInode(at: paths.controlURL.path))
        let staleSocket = try UnixSocket.connect(to: paths.controlURL, timeout: 5)
        service1.stop()

        let service2 = try FaberDaemonService(paths: paths)
        try service2.start()
        defer { service2.stop() }
        let newInode = try #require(UnixSocketPool.socketInode(at: paths.controlURL.path))
        #expect(newInode != staleInode)

        UnixSocketPool.shared.checkin(staleSocket, path: paths.controlURL.path, inode: staleInode)
        #expect(UnixSocketPool.shared.checkout(path: paths.controlURL.path, timeout: 5) == nil)
    }
}
