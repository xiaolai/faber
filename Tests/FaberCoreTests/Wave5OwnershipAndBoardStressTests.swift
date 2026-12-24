import Darwin
import FaberCore
@testable import FaberPluginIconStudio
import FaberProtocol
import Foundation
import Testing

@Suite("Wave 5 Ownership Enforcement & IconComparisonBoard Stress Tests")
struct Wave5OwnershipAndBoardStressTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-wave5-\(label)-\(UUID().uuidString)", isDirectory: true)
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

    @Test("WorkbenchStateStore.publish enforces WorkbenchStateWriteOwner when writer.lock is held")
    func workbenchOwnershipEnforced() throws {
        let root = try makeTempDir("wb-owner")
        defer { try? FileManager.default.removeItem(at: root) }
        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let lockURL = stateDir.appendingPathComponent("faber.db.writer.lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        #expect(fd >= 0)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        defer {
            _ = flock(fd, LOCK_UN)
            Darwin.close(fd)
        }

        let wbURL = root.appendingPathComponent("workbench-state.json")
        let manifest = root.appendingPathComponent("faber.yaml").path

        #expect(throws: WorkbenchStateStoreError.self) {
            try WorkbenchStateStore.publish(manifestPath: manifest, source: "gui", owner: .guiLocal, to: wbURL)
        }
        #expect(throws: WorkbenchStateStoreError.self) {
            try WorkbenchStateStore.publish(manifestPath: manifest, source: "cli", owner: .statelessFallback, to: wbURL)
        }
        // Authoritative daemon owner still succeeds with mode 0600.
        let rec = try WorkbenchStateStore.publish(manifestPath: manifest, source: "daemon", owner: .daemon, to: wbURL)
        #expect(rec.seq == 1)
        #expect(try fileMode(wbURL) == 0o600)
    }

    @Test("Gate #7: Concurrent IconComparisonBoard.update preserves all records with mode 0600")
    func iconComparisonBoardConcurrentStress() async throws {
        let dir = try makeTempDir("board-stress")
        defer { try? FileManager.default.removeItem(at: dir) }
        let boardURL = dir.appendingPathComponent("icon-compare-state.json")

        let total = 20
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<total {
                group.addTask {
                    _ = try IconComparisonBoard.update(at: boardURL) { state in
                        state.items.append(IconCompareRecord(
                            title: "Icon \(i)",
                            subtitle: "variant-\(i)",
                            pixelWidth: 1024,
                            pixelHeight: 1024,
                            kind: .importedFile
                        ))
                    }
                }
            }
            try await group.waitForAll()
        }

        let loaded = try IconComparisonBoard.loadState(from: boardURL)
        let titles = Set(loaded.items.map(\.title))
        #expect(titles.count == total)
        #expect(try fileMode(boardURL) == 0o600)
    }

    @Test("IconComparisonBoard.saveState enforces 0600 mode and rejects symlink targets")
    func iconComparisonBoardSaveStateSymlink() throws {
        let dir = try makeTempDir("board-sym")
        defer { try? FileManager.default.removeItem(at: dir) }
        let real = dir.appendingPathComponent("real.json")
        try Data("{}".utf8).write(to: real)
        let link = dir.appendingPathComponent("icon-compare-state.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        #expect(throws: SafeFileIOError.self) {
            try IconComparisonBoard.saveState(IconCompareBoardState(), to: link)
        }
    }
}
