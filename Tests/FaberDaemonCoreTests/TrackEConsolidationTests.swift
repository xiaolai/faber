import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Track E Structural Consolidation (#2879)")
struct TrackEConsolidationTests {
    @Test("DaemonWriterLease enforces single exclusive writer and releases cleanly")
    func exclusiveWriterLease() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-writer-lease-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("state/faber.db")

        let first = try DaemonWriterLease(databaseURL: dbURL)
        #expect(throws: SQLiteLedger.Failure.self) {
            _ = try DaemonWriterLease(databaseURL: dbURL)
        }
        first.release()

        let second = try DaemonWriterLease(databaseURL: dbURL)
        second.release()
    }

    @Test("Read-only SQLiteLedger serves review.v2 projections without creating tables or mutating")
    func readOnlyLedgerProjectsAndRefusesMutations() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-readonly-ledger-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("faber.db")
        let artifacts = ArtifactStore(root: dir.appendingPathComponent("artifacts"))

        // Create and initialize schema as writer.
        let writer = try SQLiteLedger(url: dbURL)
        let writerEngine = ReviewV2Engine(ledger: writer, artifacts: artifacts)
        try writerEngine.ensureSchema()

        // Read-only handle lists cleanly and rejects mutations.
        let reader = try SQLiteLedger(url: dbURL, readOnly: true)
        #expect(reader.readOnly)
        let readerEngine = ReviewV2Engine(ledger: reader, artifacts: artifacts)
        let list = readerEngine.run(ReviewV2Request(op: .list))
        #expect(list.ok)
        #expect(list.packets.isEmpty)

        let blades = readerEngine.run(ReviewV2Request(op: .blades))
        #expect(blades.ok)

        let mutate = readerEngine.run(ReviewV2Request(op: .open, path: "/tmp/does-not-exist.md"))
        #expect(!mutate.ok)
        #expect(mutate.code == "daemonRequired")

        #expect(throws: SQLiteLedger.Failure.self) {
            try reader.transaction { 1 }
        }
    }

    @Test("FaberDaemonService acquires writer lease on start and blocks contending writers")
    func daemonServiceHoldsWriterLease() throws {
        let root = URL(fileURLWithPath: "/tmp/faberd-lease-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths)
        try service.start()
        defer { service.stop() }

        #expect(throws: SQLiteLedger.Failure.self) {
            _ = try DaemonWriterLease(databaseURL: paths.databaseURL)
        }
    }
}
