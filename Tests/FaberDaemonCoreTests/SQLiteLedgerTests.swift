import FaberDaemonCore
import FaberProtocol
import Foundation
import SQLite3
import Synchronization
import Testing

@Suite("Daemon WAL and content-addressed artifacts")
struct SQLiteLedgerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var database: URL { root.appendingPathComponent("state/faber.db") }
    private func cleanup() { try? FileManager.default.removeItem(at: root) }

    private func observation(_ session: SQLiteLedger.Session, snapshot: String = "p1",
                             expiresInMs: UInt = 30_000) throws -> InspectObservation {
        try InspectObservation(
            session: session.session, epoch: session.epoch, snapshot: snapshot, revision: 1,
            expiresInMs: expiresInMs, platform: session.platform,
            frame: InspectFrame(clean: InspectImage(image: "clean.png", px: [320, 400]),
                                unit: .csspx, toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill),
            nodes: [], consistency: .instrumented, settle: .stable
        )
    }

    private func request(_ session: SQLiteLedger.Session, id: String = "a1", snapshot: String = "p1",
                         text: String = "private-field-value") throws -> ActRequest {
        try ActRequest(session: session.session, epoch: session.epoch, snapshot: snapshot, actionId: id,
                       action: .init(op: .type, text: text), timeoutMs: 500)
    }

    private func receipt(_ action: ActRequest) throws -> ActReceipt {
        try ActReceipt(session: action.session, epoch: action.epoch, snapshot: action.snapshot,
                       actionId: action.actionId, dispatch: .sent, effect: .verified, settle: .stable)
    }

    private func expectFailure(_ code: AgentFailure.Code, _ operation: () throws -> ActReceipt) throws {
        do {
            _ = try operation()
            Issue.record("Action unexpectedly returned a receipt")
        } catch let error as AgentFailure {
            #expect(error.code == code)
            #expect(error.retry == (code == .staleRef ? .inspect : .never))
        }
    }

    private func readDatabase(_ sql: String) throws -> [String] {
        var db: OpaquePointer?
        let status = sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        try #require(status == SQLITE_OK)
        var stmt: OpaquePointer?
        try #require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        defer { sqlite3_finalize(stmt) }
        var results = [String]()
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append(String(cString: try #require(sqlite3_column_text(stmt, 0))))
        }
        return results
    }

    @Test func concurrentSamePlatformSessionsSurviveReopen() async throws {
        defer { cleanup() }
        let desktopLedger = try SQLiteLedger(url: database)
        let phoneLedger = try SQLiteLedger(url: database)
        async let desktop = desktopLedger.startSession(targetId: "webDesktop", platform: .web, posture: "desktop")
        async let phone = phoneLedger.startSession(targetId: "webPhone", platform: .web, posture: "phone")
        let (first, second) = try await (desktop, phone)
        #expect(first.session != second.session)
        #expect(try readDatabase("PRAGMA journal_mode") == ["wal"])
        let tables = try readDatabase("SELECT name FROM sqlite_master WHERE type='table'")
        #expect(Set(["sessions", "snapshots", "actions", "pins", "runs", "baselines"]).isSubset(of: tables))
        let reopened = try SQLiteLedger(url: database)
        #expect(try reopened.sessions(platform: .web).count == 2)
        #expect(try reopened.sessions(targetId: "webPhone") == [second])

        // Driver snapshot IDs start at p1 independently for each session.
        let tree = String(repeating: "a", count: 64)
        try reopened.saveSnapshot(observation(first), treeSHA256: tree)
        try phoneLedger.saveSnapshot(observation(second))
        #expect(try reopened.snapshotTreeSHA256(session: first.session, snapshot: "p1") == tree)
        #expect(try reopened.snapshotTreeSHA256(session: second.session, snapshot: "p1") == nil)
        try reopened.stopSession(first.session)
        #expect(try desktopLedger.sessions() == [second])
        #expect(try phoneLedger.latestSnapshot(session: first.session) == nil)
        #expect(try phoneLedger.snapshotTreeSHA256(session: first.session, snapshot: "p1") == nil)
        #expect(try phoneLedger.latestSnapshot(session: second.session) == "p1")
        try expectFailure(.staleRef) {
            try reopened.performAction(request(first)) { throw CancellationError() }
        }
    }

    @Test func nullableFieldsAndOpaqueLabelsRoundTrip() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let session = try ledger.startSession(targetId: "phone'\0tail", platform: .web, device: "NULL",
                                              manifestPath: "fixtures/项目/faber.yaml")
        let reopened = try SQLiteLedger(url: database)
        let restored = try #require(reopened.sessions(targetId: session.targetId).first)
        #expect(restored == session)
        #expect(restored.posture == nil)
        #expect(restored.device == "NULL")
        #expect(restored.manifestPath == "fixtures/项目/faber.yaml")
        #expect(try reopened.sessions(targetId: "phone'").isEmpty)
        let tree = String(repeating: "b", count: 64)
        try ledger.saveSnapshot(observation(session), treeSHA256: tree)
        _ = try ledger.advanceEpoch(session.session)
        #expect(try reopened.snapshotTreeSHA256(session: session.session, snapshot: "p1") == nil)
    }

    @Test func staleSnapshotAndEpochNeverReachDispatcher() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(1_000)
        let ledger = try SQLiteLedger(url: database, nowMs: { clock.withLock { $0 } })
        let session = try ledger.startSession(targetId: "webPhone", platform: .web)
        try ledger.saveSnapshot(observation(session))
        try expectFailure(.staleRef) {
            try ledger.performAction(request(session, snapshot: "missing")) { throw CancellationError() }
        }
        clock.withLock { $0 += 30_000 }
        #expect(try ledger.latestSnapshot(session: session.session) == nil)
        try expectFailure(.staleRef) {
            try ledger.performAction(request(session)) { throw CancellationError() }
        }
        try ledger.saveSnapshot(observation(session, snapshot: "p2"))
        #expect(try ledger.advanceEpoch(session.session) == session.epoch + 1)
        try expectFailure(.staleRef) {
            try ledger.performAction(request(session, snapshot: "p2")) { throw CancellationError() }
        }
        #expect(try readDatabase("SELECT count(*) FROM actions") == ["0"])
    }

    @Test func reservationPrecedesDispatchAndReceiptIsReusable() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let session = try ledger.startSession(targetId: "webDesktop", platform: .web)
        try ledger.saveSnapshot(observation(session))
        let action = try request(session)
        let expected = try receipt(action)
        let result = try ledger.performAction(action) {
            // A second writer sees a durable reservation even if the first writer
            // crashes after sending input, before receiving a reply.
            let other = try SQLiteLedger(url: database)
            try expectFailure(.outcomeUnknown) {
                try other.performAction(action) {
                    Issue.record("Duplicate in-flight action was replayed")
                    return expected
                }
            }
            return expected
        }
        #expect(result == expected)
        let reopened = try SQLiteLedger(url: database)
        _ = try reopened.advanceEpoch(session.session)
        let cached = try reopened.performAction(action) { throw CancellationError() }
        #expect(cached == expected)
        #expect(try readDatabase("SELECT count(*) FROM actions") == ["1"])
        let stored = try #require(readDatabase("SELECT request_json FROM actions").first)
        #expect(!stored.contains("private-field-value"))
        try expectFailure(.outcomeUnknown) {
            try reopened.performAction(request(session, text: "different")) { return expected }
        }
    }

    @Test func expiringANewerSnapshotDoesNotReviveAnOlderReference() throws {
        defer { cleanup() }
        let clock = Mutex<Int64>(1_000)
        let ledger = try SQLiteLedger(url: database, nowMs: { clock.withLock { $0 } })
        let session = try ledger.startSession(targetId: "webDesktop", platform: .web)
        try ledger.saveSnapshot(observation(session))
        try ledger.saveSnapshot(observation(session, snapshot: "p2", expiresInMs: 5))
        #expect(try ledger.latestSnapshot(session: session.session) == "p2")
        clock.withLock { $0 += 5 }
        #expect(try ledger.latestSnapshot(session: session.session) == nil)
        try expectFailure(.staleRef) {
            try ledger.performAction(request(session)) { throw CancellationError() }
        }
    }

    @Test func driverRejectedStaleActionCanNeverBeDispatchedAgain() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let session = try ledger.startSession(targetId: "webPhone", platform: .web)
        try ledger.saveSnapshot(observation(session))
        let action = try request(session)
        try expectFailure(.staleRef) {
            try ledger.performAction(action) {
                throw AgentFailure(code: .staleRef, message: "Element moved.", actionId: action.actionId)
            }
        }
        #expect(try readDatabase("SELECT dispatch_state || '/' || effect_state FROM actions") == ["notSent/unverified"])
        try expectFailure(.staleRef) {
            try SQLiteLedger(url: database).performAction(action) { try receipt(action) }
        }
    }

    @Test func mismatchedCachedReceiptFailsClosedWithoutDispatch() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let session = try ledger.startSession(targetId: "webDesktop", platform: .web)
        try ledger.saveSnapshot(observation(session))
        let action = try request(session)
        let other = try request(session, id: "a2")
        _ = try ledger.performAction(action) { try receipt(action) }
        _ = try ledger.performAction(other) { try receipt(other) }

        var db: OpaquePointer?
        try #require(sqlite3_open_v2(database.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        let swap = "UPDATE actions SET result_json=(SELECT result_json FROM actions WHERE action_id='a2') WHERE action_id='a1'"
        try #require(sqlite3_exec(db, swap, nil, nil, nil) == SQLITE_OK)
        try expectFailure(.outcomeUnknown) {
            try ledger.performAction(action) {
                Issue.record("A corrupt receipt caused a second dispatch")
                return try receipt(action)
            }
        }
    }

    @Test func droppedReplyNeverReplaysAfterRestart() throws {
        defer { cleanup() }
        let ledger = try SQLiteLedger(url: database)
        let session = try ledger.startSession(targetId: "webPhone", platform: .web)
        try ledger.saveSnapshot(observation(session))
        let action = try request(session)
        try expectFailure(.outcomeUnknown) {
            try ledger.performAction(action) { throw CancellationError() }
        }
        #expect(try readDatabase("SELECT dispatch_state || '/' || effect_state FROM actions") == ["unknown/unknown"])
        try expectFailure(.outcomeUnknown) {
            try SQLiteLedger(url: database).performAction(action) { try receipt(action) }
        }
    }

    @Test func concurrentArtifactWritersPublishOneImmutableObject() async throws {
        defer { cleanup() }
        let store = ArtifactStore(root: root.appendingPathComponent("artifacts/sha256"))
        let bytes = Data("abc".utf8)
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<12 { group.addTask { try store.put(bytes) } }
            for try await actual in group { #expect(actual == digest) }
        }
        let url = try store.url(for: digest)
        #expect(url.path.hasSuffix("/artifacts/sha256/ba/78/\(digest)"))
        #expect(try store.read(digest) == bytes)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o400)
        #expect(try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) == [digest])
        #expect(throws: (any Error).self) { try store.read("../../invalid") }
        // A corrupt pre-existing object must neither be trusted nor overwritten.
        try Data("bad".utf8).write(to: url, options: .atomic)
        #expect(throws: (any Error).self) { try store.read(digest) }
        #expect(throws: (any Error).self) { try store.put(bytes) }
        #expect(try Data(contentsOf: url) == Data("bad".utf8))
    }

    @Test func artifactShardCannotRedirectReadsOrWritesThroughASymlink() throws {
        defer { cleanup() }
        let files = FileManager.default
        let directory = root.appendingPathComponent("artifacts/sha256")
        let store = ArtifactStore(root: directory)
        let bytes = Data("abc".utf8)
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        let outside = root.appendingPathComponent("other")
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: directory.appendingPathComponent("ba"), withDestinationURL: outside)
        #expect(throws: (any Error).self) { try store.put(bytes) }
        #expect(try files.contentsOfDirectory(atPath: outside.path).isEmpty)
        let shard = outside.appendingPathComponent("78")
        try files.createDirectory(at: shard, withIntermediateDirectories: true)
        try bytes.write(to: shard.appendingPathComponent(digest))
        #expect(throws: (any Error).self) { try store.read(digest) }
    }
}
