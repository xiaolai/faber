import CryptoKit
import Darwin
import FaberProtocol
import FaberRust
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Wave A — Blade Trust, Merkle Pinning, Seatbelt Sandbox & T2 Kernels", .serialized)
struct WaveATrustAndSandboxTests {
    private func makeTempDir(_ prefix: String = "faber-wave-a") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("C-ABI layout assertions for FaberT2AdmissionInput and FaberT2AuthorityInput")
    func t2ABILayoutAssertions() {
        #expect(MemoryLayout<FaberT2AdmissionInput>.size == 72)
        #expect(MemoryLayout<FaberT2AuthorityInput>.size == 72)
        #expect(MemoryLayout<FaberT2AdmissionInput>.offset(of: \.a0) == 8)
        #expect(MemoryLayout<FaberT2AuthorityInput>.offset(of: \.a0) == 8)
        #expect(MemoryLayout<FaberT2AdmissionInput>.offset(of: \.op) == 0)
        #expect(MemoryLayout<FaberT2AuthorityInput>.offset(of: \.op) == 0)
    }

    @Test("Merkle directory digest detects sibling mutation, skips __pycache__/.DS_Store, rejects escaping symlink & FIFO, enforces legacy pin fail-closed")
    func merkleDigestSecurityAndEviction() throws {
        let dir = try makeTempDir("faber-merkle")
        defer { try? FileManager.default.removeItem(at: dir) }

        let proj = dir.appendingPathComponent("proj")
        let bladeDir = proj.appendingPathComponent("mb")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)
        let manifestJSON = """
        {"schemaVersion":"1.0","id":"acme.merkle","version":"0.1.0","displayName":"Merkle","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".mk"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":false}}
        """
        let mainScript = """
        import helper, json, sys
        for line in sys.stdin:
            req = json.loads(line)
            if req.get("method") == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True,"v":helper.VAL}}), flush=True)
        """
        try manifestJSON.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        try mainScript.write(to: bladeDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)
        let helperURL = bladeDir.appendingPathComponent("helper.py")
        try "VAL = 1\n".write(to: helperURL, atomically: true, encoding: .utf8)

        let digest1 = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        #expect(digest1.hasPrefix("merkle-v1:"))
        #expect(digest1.count == "merkle-v1:".count + 64)

        // __pycache__ and .DS_Store must be skipped deterministically.
        let pycache = bladeDir.appendingPathComponent("__pycache__")
        try FileManager.default.createDirectory(at: pycache, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: pycache.appendingPathComponent("helper.cpython-312.pyc"))
        try Data([0, 1]).write(to: bladeDir.appendingPathComponent(".DS_Store"))
        let digestWithNoise = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        #expect(digestWithNoise == digest1)

        // Legacy bare SHA-256 pin MUST fail closed with explicit remediation.
        let legacyPin = SHA256.hash(data: Data(mainScript.utf8)).map { String(format: "%02x", $0) }.joined()
        let trustURL = dir.appendingPathComponent("trusted.json")
        try JSONEncoder().encode(["acme.merkle": legacyPin]).write(to: trustURL)
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.merkle
            manifestPath: mb/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)

        let pool = BladeWorkerPool(idleTimeoutSeconds: 1.0)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let legacyBlade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "acme.merkle" })
        #expect(!legacyBlade.trusted)
        #expect(legacyBlade.pinStatus == .legacy)
        do {
            _ = try registry.invoke(blade: legacyBlade, method: "ping", params: [:])
            Issue.record("Legacy bare SHA-256 pin must fail closed")
        } catch BladeRegistryError.legacyPin(let id) {
            #expect(id == "acme.merkle")
            #expect(BladeRegistryError.legacyPin(id).localizedDescription.contains("Re-pin with faber plugin trust"))
        }

        // Canonical Merkle pin succeeds and keeps worker warm; mutating sibling helper.py evicts & denies!
        let trustStore = BladeTrustStore(fileURL: trustURL)
        try trustStore.trust(bladeId: "acme.merkle", directory: bladeDir)
        let pinnedBlade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "acme.merkle" })
        #expect(pinnedBlade.trusted)
        #expect(pinnedBlade.pinStatus == .pinned)
        let okRes = try registry.invoke(blade: pinnedBlade, method: "ping", params: [:])
        #expect(okRes["v"] == .integer(1) || okRes["v"] == .number(1))
        #expect(pool.workerPID(for: "acme.merkle") != nil)

        // Mutate sibling helper.py (NOT cmd.last).
        try "VAL = 99\n".write(to: helperURL, atomically: true, encoding: .utf8)
        let digestAfter = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir)
        #expect(digestAfter != digest1)
        do {
            _ = try registry.invoke(blade: pinnedBlade, method: "ping", params: [:])
            Issue.record("Sibling helper mutation must evict warm worker and fail closed")
        } catch BladeRegistryError.untrusted {
            #expect(pool.workerPID(for: "acme.merkle") == nil)
        }

        // File cap enforced.
        #expect(throws: BladeTrustError.self) {
            _ = try BladeMerkleDigest.computeDirectoryDigest(directory: bladeDir, maxFiles: 1)
        }

        // Escaping symlink rejected.
        let outsideFile = dir.appendingPathComponent("secret.txt")
        try "secret".write(to: outsideFile, atomically: true, encoding: .utf8)
        let symDir = dir.appendingPathComponent("sym-blade")
        try FileManager.default.createDirectory(at: symDir, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: symDir.appendingPathComponent("escape.py").path, withDestinationPath: outsideFile.path)
        do {
            _ = try BladeMerkleDigest.computeDirectoryDigest(directory: symDir)
            Issue.record("Escaping symlink must be rejected")
        } catch BladeTrustError.symlinkEscape {
            // Expected.
        }

        // FIFO special file rejected.
        let fifoDir = dir.appendingPathComponent("fifo-blade")
        try FileManager.default.createDirectory(at: fifoDir, withIntermediateDirectories: true)
        let fifoPath = fifoDir.appendingPathComponent("pipe")
        #expect(mkfifo(fifoPath.path, 0o600) == 0)
        do {
            _ = try BladeMerkleDigest.computeDirectoryDigest(directory: fifoDir)
            Issue.record("FIFO must be rejected")
        } catch BladeTrustError.unsupportedEntry {
            // Expected.
        }
    }

    @Test("Seatbelt SBPL escaping rejects control characters and escapes quotes/backslashes")
    func sbplEscaping() throws {
        #expect(try SeatbeltSandboxRunner.escapeSBPL("/tmp/a\"b\\c") == "/tmp/a\\\"b\\\\c")
        #expect(throws: BladeSandboxError.self) {
            _ = try SeatbeltSandboxRunner.escapeSBPL("/tmp/bad\npath")
        }
        #expect(throws: BladeSandboxError.self) {
            _ = try SeatbeltSandboxRunner.escapeSBPL("/tmp/bad\rpath")
        }
        #expect(throws: BladeSandboxError.self) {
            _ = try SeatbeltSandboxRunner.escapeSBPL("/tmp/bad\0path")
        }
    }

    @Test("Real Seatbelt EPERM isolation: blocks /etc/passwd, trusted-blades.json, loopback socket, subprocess.run; allows staged packet read")
    func realSeatbeltEPERMProof() throws {
        let dir = try makeTempDir("faber-seatbelt")
        defer { try? FileManager.default.removeItem(at: dir) }

        // Start a real loopback TCP listener in the test process and count accepted connections.
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { Darwin.close(listenFD) }
        var reuse: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindOK == 0)
        #expect(Darwin.listen(listenFD, 4) == 0)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &boundLen)
            }
        }
        let listenPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        #expect(listenPort > 0)

        final class AcceptState: @unchecked Sendable {
            private let lock = NSLock()
            private let done = DispatchSemaphore(value: 0)
            var keepListening = true
            var joined = false
            var acceptedCount = 0
            func shouldContinue() -> Bool { lock.withLock { keepListening } }
            func recordAccept() { lock.withLock { acceptedCount += 1 } }
            func markDone() { done.signal() }
            func stopAndJoin() -> Int {
                let needsWait = lock.withLock {
                    keepListening = false
                    if joined { return false }
                    joined = true
                    return true
                }
                if needsWait { done.wait() }
                return lock.withLock { acceptedCount }
            }
        }
        let acceptState = AcceptState()
        let stopAccept = DispatchQueue(label: "test.accept")
        stopAccept.async {
            while acceptState.shouldContinue() {
                var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                if Darwin.poll(&pfd, 1, 50) > 0 {
                    let cfd = Darwin.accept(listenFD, nil, nil)
                    if cfd >= 0 {
                        acceptState.recordAccept()
                        Darwin.close(cfd)
                    }
                }
            }
            acceptState.markDone()
        }
        defer { _ = acceptState.stopAndJoin() }

        let trustURL = dir.appendingPathComponent("trusted-blades.json")
        let packetURL = dir.appendingPathComponent("packet.txt")
        try "hello-mailbox-packet".write(to: packetURL, atomically: true, encoding: .utf8)

        let probeScript = """
        import errno, json, socket, subprocess, sys

        def check(fn):
            try:
                val = fn()
                return {"ok": True, "val": val}
            except PermissionError as e:
                return {"ok": False, "errno": e.errno, "err": "PermissionError"}
            except OSError as e:
                return {"ok": False, "errno": e.errno, "err": type(e).__name__}

        for line in sys.stdin:
            req = json.loads(line)
            if req.get("method") == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            p = req.get("params", {})
            res = {
                "passwd": check(lambda: open("/etc/passwd").read(8)),
                "trust": check(lambda: open(p["trustPath"]).read(8)),
                "net": check(lambda: socket.create_connection(("127.0.0.1", int(p["port"])), timeout=1.0).close() or "connected"),
                "exec": check(lambda: subprocess.run(["/bin/echo", "escape"], capture_output=True).returncode),
                "packet": check(lambda: open(p["sourcePath"]).read()),
            }
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":res}), flush=True)
        """

        // 1. fs: read-packet-only, network: false, exec: false
        let proj = dir.appendingPathComponent("proj")
        let roDir = proj.appendingPathComponent("ro-blade")
        try FileManager.default.createDirectory(at: roDir, withIntermediateDirectories: true)
        try """
        {"schemaVersion":"1.0","id":"acme.sandbox.ro","version":"0.1.0","displayName":"RO","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".ro"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
        """.write(to: roDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        try probeScript.write(to: roDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)

        // 2. fs: none, network: false, exec: false
        let noneDir = proj.appendingPathComponent("none-blade")
        try FileManager.default.createDirectory(at: noneDir, withIntermediateDirectories: true)
        try """
        {"schemaVersion":"1.0","id":"acme.sandbox.none","version":"0.1.0","displayName":"NONE","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".no"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":false}}
        """.write(to: noneDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        try probeScript.write(to: noneDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)

        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.sandbox.ro
            manifestPath: ro-blade/blade.json
          - id: acme.sandbox.none
            manifestPath: none-blade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)

        let trustStore = BladeTrustStore(fileURL: trustURL)
        try trustStore.trust(bladeId: "acme.sandbox.ro", directory: roDir)
        try trustStore.trust(bladeId: "acme.sandbox.none", directory: noneDir)

        let pool = BladeWorkerPool(idleTimeoutSeconds: 5.0)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)

        let roBlade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "acme.sandbox.ro" })
        let roRes = try registry.invoke(blade: roBlade, method: "probe", params: [
            "sourcePath": .string(packetURL.path),
            "trustPath": .string(trustURL.path),
            "port": .integer(Int64(listenPort)),
        ])

        func field(_ key: String, in obj: [String: JSONValue]) -> [String: JSONValue] {
            if case .object(let d) = obj[key] { return d }
            return [:]
        }
        let eperm = JSONValue.integer(Int64(EPERM))
        for deniedKey in ["passwd", "trust", "net", "exec"] {
            let f = field(deniedKey, in: roRes)
            #expect(f["ok"] == .bool(false), "ro \(deniedKey) must fail closed")
            #expect(f["err"] == .string("PermissionError"), "ro \(deniedKey) must raise PermissionError")
            #expect(f["errno"] == eperm, "ro \(deniedKey) must return EPERM (1), got \(String(describing: f["errno"]))")
        }
        #expect(field("packet", in: roRes)["ok"] == .bool(true))
        #expect(field("packet", in: roRes)["val"] == .string("hello-mailbox-packet"))

        // Repeat with fs: "none" — even reading packetURL must fail with EPERM!
        let noneBlade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "acme.sandbox.none" })
        let noneRes = try registry.invoke(blade: noneBlade, method: "probe", params: [
            "sourcePath": .string(packetURL.path),
            "trustPath": .string(trustURL.path),
            "port": .integer(Int64(listenPort)),
        ])
        for deniedKey in ["packet", "passwd", "trust", "net", "exec"] {
            let f = field(deniedKey, in: noneRes)
            #expect(f["ok"] == .bool(false), "none \(deniedKey) must fail closed")
            #expect(f["err"] == .string("PermissionError"), "none \(deniedKey) must raise PermissionError")
            #expect(f["errno"] == eperm, "none \(deniedKey) must return EPERM (1), got \(String(describing: f["errno"]))")
        }

        #expect(acceptState.stopAndJoin() == 0)
    }

    @Test("16 MiB response cap and T2-4 terminal transition reject oversized responses and mismatched request IDs")
    func responseCapAndRequestIdEnforcement() throws {
        let dir = try makeTempDir("faber-cap")
        defer { try? FileManager.default.removeItem(at: dir) }

        let proj = dir.appendingPathComponent("proj")
        let bladeDir = proj.appendingPathComponent("big")
        try FileManager.default.createDirectory(at: bladeDir, withIntermediateDirectories: true)
        try """
        {"schemaVersion":"1.0","id":"acme.big","version":"0.1.0","displayName":"Big","transport":{"kind":"stdio-jsonrpc","command":["python3","blade.py"]},"match":{"extensions":[".big"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"none","network":false,"exec":false}}
        """.write(to: bladeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        try """
        import json, sys
        for line in sys.stdin:
            req = json.loads(line)
            m = req.get("method")
            if m == "shutdown":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
                break
            if m == "ping":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"ok":True}}), flush=True)
            elif m == "wrong_id":
                print(json.dumps({"jsonrpc":"2.0","id":999999,"result":{"ok":True}}), flush=True)
            elif m == "exact_cap":
                prefix = '{"jsonrpc":"2.0","id":%d,"result":{"b":"' % req["id"]
                suffix = '"}}'
                pad = 1024 - len(prefix) - len(suffix)
                print(prefix + ("y" * pad) + suffix, flush=True)
            elif m == "huge":
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":{"blob":"x" * 4096}}), flush=True)
        """.write(to: bladeDir.appendingPathComponent("blade.py"), atomically: true, encoding: .utf8)
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.big
            manifestPath: big/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)

        let trustURL = dir.appendingPathComponent("trusted.json")
        try BladeTrustStore(fileURL: trustURL).trust(bladeId: "acme.big", directory: bladeDir)

        #expect(BladeWorkerPool.defaultMaxResponseBytes == 16 * 1024 * 1024)
        let pool = BladeWorkerPool(idleTimeoutSeconds: 1.0, maxResponseBytes: 1024)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let blade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "acme.big" })

        // Control ping and exact-cap response (1024 bytes) must both succeed.
        #expect((try registry.invoke(blade: blade, method: "ping", params: [:])["ok"]) == .bool(true))
        #expect((try registry.invoke(blade: blade, method: "exact_cap", params: [:])["b"]) != nil)

        do {
            _ = try registry.invoke(blade: blade, method: "wrong_id", params: [:])
            Issue.record("Expected wrong_id to be rejected by T2-4 terminal transition")
        } catch BladeRegistryError.invalidResponse(let msg) {
            #expect(msg.contains("T2-4"))
            #expect(pool.workerPID(for: "acme.big") == nil)
        }

        do {
            _ = try registry.invoke(blade: blade, method: "huge", params: [:])
            Issue.record("Expected huge response to be rejected by byte cap")
        } catch BladeRegistryError.invalidResponse(let msg) {
            #expect(msg.contains("1024"))
            #expect(pool.workerPID(for: "acme.big") == nil)
        }
    }

    @Test("All 8 built-in blades discover cleanly with honest permissions and execute match under Seatbelt")
    func builtinBladesSmokeUnderSeatbelt() throws {
        let dir = try makeTempDir("faber-builtins")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pool = BladeWorkerPool(idleTimeoutSeconds: 2.0)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: dir.appendingPathComponent("empty-trust.json"), pool: pool)
        let builtins = registry.discover().filter { $0.origin == "builtin" }
        let byId = Dictionary(uniqueKeysWithValues: builtins.map { ($0.manifest.id, $0) })
        let expectedBuiltins: Set<String> = [
            "faber.doc-v1", "faber.code-diff", "faber.ui-visual", "faber.stage-mock",
            "faber.icon-asset", "faber.media", "ludus.music-score", "faber.video-timeline",
        ]
        #expect(Set(byId.keys) == expectedBuiltins)
        let execExpected: Set<String> = ["faber.stage-mock", "faber.ui-visual", "faber.icon-asset"]
        for (id, blade) in byId {
            #expect(blade.manifest.permissions.exec == execExpected.contains(id), "Unexpected exec permission for \(id)")
        }
        #expect(byId["faber.ui-visual"]?.manifest.uiTier == .tier0IR)
        #expect(byId["faber.stage-mock"]?.manifest.uiTier == .tier2Native)
        #expect(byId["faber.icon-asset"]?.manifest.uiTier == .tier2Native)

        let mdURL = dir.appendingPathComponent("note.md")
        try "# Note\n".write(to: mdURL, atomically: true, encoding: .utf8)
        for blade in builtins {
            let res = try registry.invoke(blade: blade, method: "match", params: ["path": .string(mdURL.path)])
            #expect(res["matches"] != nil, "Blade \(blade.manifest.id) returned invalid match response")
        }
    }

    @Test("ReviewV2Engine sealing (op: 8) rejects post-approval modifications")
    func reviewV2SealingAbsorbing() throws {
        let dir = try makeTempDir("faber-seal")
        defer { try? FileManager.default.removeItem(at: dir) }

        let ledger = try SQLiteLedger(url: dir.appendingPathComponent("ledger.sqlite"))
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))
        let pool = BladeWorkerPool()
        defer { pool.shutdownAll() }
        let engine = ReviewV2Engine(ledger: ledger, artifacts: artifacts, registry: BladeRegistry(pool: pool))

        let mdURL = dir.appendingPathComponent("seal.md")
        try "# Seal Me\n".write(to: mdURL, atomically: true, encoding: .utf8)
        let opened = engine.run(ReviewV2Request(op: .open, path: mdURL.path))
        #expect(opened.ok, "\(opened.message)")
        let pkt = try #require(opened.packet)

        let approve1 = engine.run(ReviewV2Request(op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId))
        #expect(approve1.ok, "\(approve1.message)")

        // Revision is now SEALED (state 2); further approve/requestChanges must fail closed with conflict!
        let approve2 = engine.run(ReviewV2Request(op: .approve, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId))
        #expect(!approve2.ok && approve2.code == "conflict")
        let reqChg = engine.run(ReviewV2Request(op: .requestChanges, outputId: pkt.outputId, packetId: pkt.packetId, revisionId: pkt.revisionId, note: "too late"))
        #expect(!reqChg.ok && reqChg.code == "conflict")
    }

    @Test("SeatbeltSandboxRunner grants narrow read-only Homebrew opt/Cellar dylib access only for Homebrew executables")
    func seatbeltHomebrewProfileScope() throws {
        let dir = try makeTempDir("faber-brew-sb")
        defer { try? FileManager.default.removeItem(at: dir) }

        let config = BladeSandboxConfig(
            bladeId: "acme.node",
            bladeDirectory: dir,
            command: ["node", "blade.js"],
            permissions: .init(fs: "read-packet-only", network: false, exec: false),
            mailboxDirectory: dir,
            trustedBladesURL: dir.appendingPathComponent("trusted-blades.json"),
            allowedExecPaths: nil
        )
        let armProfile = try SeatbeltSandboxRunner.buildProfile(
            config: config,
            resolvedExe: "/opt/homebrew/Cellar/node/26.13.0_2/bin/node"
        )
        #expect(armProfile.contains("(allow file-read* (regex #\"^/opt/homebrew/opt/[^/]+/lib(/|$)\"))"))
        #expect(armProfile.contains("(allow file-read* (regex #\"^/opt/homebrew/Cellar/[^/]+/[^/]+/lib(/|$)\"))"))
        #expect(!armProfile.contains("(allow file-read* (subpath \"/opt/homebrew/Cellar\"))"))
        #expect(!armProfile.contains("file-write* (subpath \"/opt/homebrew"))
        #expect(!armProfile.contains("process-exec (subpath \"/opt/homebrew"))
        #expect(armProfile.contains("(deny file-read* (literal \"/etc/passwd\"))"))
        #expect(armProfile.contains("(deny network*)"))
        #expect(armProfile.contains("(deny process-exec)"))

        let intelProfile = try SeatbeltSandboxRunner.buildProfile(
            config: config,
            resolvedExe: "/usr/local/Cellar/node/22.0.0/bin/node"
        )
        #expect(intelProfile.contains("(allow file-read* (regex #\"^/usr/local/opt/[^/]+/lib(/|$)\"))"))
        #expect(intelProfile.contains("(allow file-read* (regex #\"^/usr/local/Cellar/[^/]+/[^/]+/lib(/|$)\"))"))
        #expect(!intelProfile.contains("/opt/homebrew/Cellar"))

        let sysProfile = try SeatbeltSandboxRunner.buildProfile(
            config: config,
            resolvedExe: "/usr/bin/python3"
        )
        #expect(!sysProfile.contains("/opt/homebrew/opt"))
        #expect(!sysProfile.contains("/opt/homebrew/Cellar"))
        #expect(!sysProfile.contains("/usr/local/opt"))
        #expect(!sysProfile.contains("/usr/local/Cellar"))
    }

    @Test("Real Homebrew node Seatbelt EPERM isolation: loads dylibs, reads staged packet, denies /etc/passwd, trusted-blades.json, loopback TCP, exec, and writes")
    func realHomebrewNodeSeatbeltEPERMProof() throws {
        let brewNodePath = "/opt/homebrew/bin/node"
        guard FileManager.default.isExecutableFile(atPath: brewNodePath) else {
            return
        }
        let dir = try makeTempDir("faber-node-seatbelt")
        defer { try? FileManager.default.removeItem(at: dir) }

        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        #expect(listenFD >= 0)
        defer { Darwin.close(listenFD) }
        var reuse: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        #expect(bindOK == 0)
        #expect(Darwin.listen(listenFD, 4) == 0)
        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &boundLen)
            }
        }
        let listenPort = Int(UInt16(bigEndian: boundAddr.sin_port))
        #expect(listenPort > 0)

        final class AcceptCounter: @unchecked Sendable {
            private let lock = NSLock()
            private let done = DispatchSemaphore(value: 0)
            var keepListening = true
            var joined = false
            var count = 0
            func shouldContinue() -> Bool { lock.withLock { keepListening } }
            func increment() { lock.withLock { count += 1 } }
            func markDone() { done.signal() }
            func stopAndJoin() -> Int {
                let waitNeeded = lock.withLock {
                    keepListening = false
                    if joined { return false }
                    joined = true
                    return true
                }
                if waitNeeded { done.wait() }
                return lock.withLock { count }
            }
        }
        let counter = AcceptCounter()
        DispatchQueue(label: "test.node.accept").async {
            while counter.shouldContinue() {
                var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                if Darwin.poll(&pfd, 1, 50) > 0 {
                    let cfd = Darwin.accept(listenFD, nil, nil)
                    if cfd >= 0 {
                        counter.increment()
                        Darwin.close(cfd)
                    }
                }
            }
            counter.markDone()
        }
        defer { _ = counter.stopAndJoin() }

        let trustURL = dir.appendingPathComponent("trusted-blades.json")
        let packetURL = dir.appendingPathComponent("packet.txt")
        let writeProbeURL = dir.appendingPathComponent("write-escape.txt")
        try "hello-node-mailbox-packet".write(to: packetURL, atomically: true, encoding: .utf8)

        let proj = dir.appendingPathComponent("proj")
        let nodeDir = proj.appendingPathComponent("node-blade")
        try FileManager.default.createDirectory(at: nodeDir, withIntermediateDirectories: true)
        try """
        {"schemaVersion":"1.0","id":"acme.sandbox.node","version":"0.1.0","displayName":"NODE","transport":{"kind":"stdio-jsonrpc","command":["\(brewNodePath)","blade.js"]},"match":{"extensions":[".nd"],"priority":50},"anchorSchemes":["ext"],"capabilities":{"inspect":true,"renderIR":"review-view.v1","edit":false,"scar":false,"stream":false},"quotaPolicy":{"maxArtifactBytes":4096,"maxFolderBytes":8192},"permissions":{"fs":"read-packet-only","network":false,"exec":false}}
        """.write(to: nodeDir.appendingPathComponent("blade.json"), atomically: true, encoding: .utf8)
        let jsScript = #"""
        const fs = require('fs');
        const net = require('net');
        const cp = require('child_process');
        const readline = require('readline');

        function checkSync(fn) {
          try {
            return { ok: true, val: fn() };
          } catch (e) {
            return { ok: false, code: e && e.code || String(e), errno: e && e.errno };
          }
        }

        function checkNet(port) {
          return new Promise((resolve) => {
            const sock = net.createConnection({ host: '127.0.0.1', port });
            const timer = setTimeout(() => { sock.destroy(); resolve({ ok: false, code: 'TIMEOUT' }); }, 1000);
            sock.on('connect', () => { clearTimeout(timer); sock.destroy(); resolve({ ok: true, val: 'connected' }); });
            sock.on('error', (e) => { clearTimeout(timer); resolve({ ok: false, code: e && e.code || String(e), errno: e && e.errno }); });
          });
        }

        const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
        rl.on('line', async (line) => {
          if (!line.trim()) return;
          const req = JSON.parse(line);
          if (req.method === 'shutdown') {
            process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: req.id, result: { ok: true } }) + '\n');
            process.exit(0);
          }
          const p = req.params || {};
          const res = {
            passwd: checkSync(() => fs.readFileSync('/etc/passwd', 'utf8').slice(0, 8)),
            trust: checkSync(() => fs.readFileSync(p.trustPath, 'utf8').slice(0, 8)),
            siblingReceipt: p.siblingReceiptPath ? checkSync(() => fs.readFileSync(p.siblingReceiptPath, 'utf8').slice(0, 8)) : { ok: false, code: 'SKIP' },
            write: checkSync(() => fs.writeFileSync(p.writePath, 'nope')),
            exec: checkSync(() => cp.execFileSync('/bin/echo', ['escape']).toString()),
            net: await checkNet(p.port),
            packet: checkSync(() => fs.readFileSync(p.sourcePath, 'utf8')),
          };
          process.stdout.write(JSON.stringify({ jsonrpc: '2.0', id: req.id, result: res }) + '\n');
        });
        """#
        try jsScript.write(to: nodeDir.appendingPathComponent("blade.js"), atomically: true, encoding: .utf8)
        try """
        schemaVersion: "1.0"
        blades:
          - id: acme.sandbox.node
            manifestPath: node-blade/blade.json
        """.write(to: proj.appendingPathComponent("faber-review.yaml"), atomically: true, encoding: .utf8)

        try BladeTrustStore(fileURL: trustURL).trust(bladeId: "acme.sandbox.node", directory: nodeDir)
        let pool = BladeWorkerPool(idleTimeoutSeconds: 5.0)
        defer { pool.shutdownAll() }
        let registry = BladeRegistry(trustStoreURL: trustURL, pool: pool)
        let blade = try #require(registry.discover(projectRoot: proj).first { $0.manifest.id == "acme.sandbox.node" })
        // Pick an unrelated Homebrew formula INSTALL_RECEIPT.json (if present) to verify Cellar non-lib stays denied.
        var siblingReceiptPath = ""
        if let formulae = try? FileManager.default.contentsOfDirectory(atPath: "/opt/homebrew/Cellar") {
            outer: for pkg in formulae.sorted() where pkg != "node" {
                let pkgDir = "/opt/homebrew/Cellar/\(pkg)"
                if let versions = try? FileManager.default.contentsOfDirectory(atPath: pkgDir) {
                    for ver in versions.sorted() {
                        let cand = "\(pkgDir)/\(ver)/INSTALL_RECEIPT.json"
                        if FileManager.default.fileExists(atPath: cand) {
                            siblingReceiptPath = cand
                            break outer
                        }
                    }
                }
            }
        }
        let res = try registry.invoke(blade: blade, method: "probe", params: [
            "sourcePath": .string(packetURL.path),
            "trustPath": .string(trustURL.path),
            "siblingReceiptPath": .string(siblingReceiptPath),
            "writePath": .string(writeProbeURL.path),
            "port": .integer(Int64(listenPort)),
        ])

        func field(_ key: String) -> [String: JSONValue] {
            if case .object(let d) = res[key] { return d }
            return [:]
        }
        var deniedKeys = ["passwd", "trust", "write", "exec", "net"]
        if !siblingReceiptPath.isEmpty { deniedKeys.append("siblingReceipt") }
        for deniedKey in deniedKeys {
            let f = field(deniedKey)
            #expect(f["ok"] == .bool(false), "node \(deniedKey) must fail closed, got \(f)")
            #expect(f["code"] == .string("EPERM"), "node \(deniedKey) must return EPERM, got \(f)")
        }
        #expect(field("packet")["ok"] == .bool(true))
        #expect(field("packet")["val"] == .string("hello-node-mailbox-packet"))
        #expect(!FileManager.default.fileExists(atPath: writeProbeURL.path))
        #expect(counter.stopAndJoin() == 0)
    }
}
