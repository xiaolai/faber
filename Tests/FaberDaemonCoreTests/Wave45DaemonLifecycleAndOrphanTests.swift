import Darwin
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Wave 4+5 Daemon Lifecycle, Orphan Scanners & Snapshot Export")
struct Wave45DaemonLifecycleAndOrphanTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("faber-w45-daemon-\(label)-\(UUID().uuidString)", isDirectory: true)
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

    @Test("Doctor scans review-shm/staging recursively and state/daemon stale locks safely")
    func doctorOrphanScannersMatchCasAndLockDirs() throws {
        let root = try makeTempDir("orphans")
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("review-shm/staging", isDirectory: true)
        let stateDir = root.appendingPathComponent("state", isDirectory: true)
        let daemonDir = root.appendingPathComponent("daemon", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        try fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: daemonDir, withIntermediateDirectories: true)

        let shm1 = staging.appendingPathComponent("123-456-1.b3t.tmp")
        let shm2 = staging.appendingPathComponent("789.tmp")
        let shm3 = root.appendingPathComponent("review-shm/blob.part")
        let lock1 = stateDir.appendingPathComponent("old.stale.lock")
        let lock2 = daemonDir.appendingPathComponent("old.tmp.lock")
        let oldDate = Date().addingTimeInterval(-600)
        for u in [shm1, shm2, shm3, lock1, lock2] {
            try Data("orphan".utf8).write(to: u)
            try fm.setAttributes([.modificationDate: oldDate], ofItemAtPath: u.path)
        }

        let paths = DaemonPaths(rootURL: root)
        let doctor = try RuntimeDoctor(paths: paths)
        let before = try doctor.diagnose(DoctorOptions(deep: false, fix: false))
        #expect(before.layers?.daemonIpcShm?.reviewShmOrphans == 3)
        #expect(before.layers?.daemonIpcShm?.staleLocks == 2)

        // When daemon/sockets.lock is actively held, stale lock scanner must report 0 and refuse removal.
        let sockLock = daemonDir.appendingPathComponent("sockets.lock")
        let fd = open(sockLock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        #expect(fd >= 0)
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let whileLocked = try doctor.diagnose(DoctorOptions(deep: false, fix: false))
        #expect(whileLocked.layers?.daemonIpcShm?.staleLocks == 0)
        _ = flock(fd, LOCK_UN)
        Darwin.close(fd)

        // With locks unheld, --fix clears all 3 SHM orphans and 2 stale locks.
        let after = try doctor.diagnose(DoctorOptions(deep: false, fix: true))
        #expect(after.layers?.daemonIpcShm?.reviewShmOrphans == 0)
        #expect(after.layers?.daemonIpcShm?.staleLocks == 0)
        for u in [shm1, shm2, shm3, lock1, lock2] {
            #expect(!fm.fileExists(atPath: u.path))
        }
    }

    @Test("PinRecordStore enforces 0600 mode and rejects target symlink")
    func pinRecordStoreAtomicAndSafe() throws {
        let root = try makeTempDir("pins")
        defer { try? FileManager.default.removeItem(at: root) }
        let pinsURL = root.appendingPathComponent("pins.json")
        let env = ["FABER_PINS_PATH": pinsURL.path]

        let pin = try PinRecord(
            pinId: "pin-1",
            projectId: "proj-1",
            session: "s-1",
            targetId: "web-1",
            platform: .web,
            deviceClass: .desktop,
            screenId: "home",
            scenario: .init(name: "Typical", appearance: "light", type: "default", locale: "en-US", viewport: [1280, 720]),
            nx: 0.5,
            ny: 0.5,
            note: "Check padding",
            nodeCrop: "artifacts/node.png",
            contextCrop: "artifacts/context.png",
            reproduce: "faber target open"
        )
        try PinRecordStore.save([pin], environment: env)
        #expect(try fileMode(pinsURL) == 0o600)
        #expect(try PinRecordStore.load(environment: env).count == 1)

        let link = root.appendingPathComponent("pins-link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: pinsURL)
        #expect(throws: (any Error).self) {
            try PinRecordStore.save([pin], environment: ["FABER_PINS_PATH": link.path])
        }
    }

    @Test("FaberDaemonService exports SQLiteLedger live-sessions.json snapshot (0600) and stops cleanly")
    func daemonExportsLiveSessionsSnapshotAndStopsCleanly() throws {
        let root = URL(fileURLWithPath: "/tmp/fw45-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let service = try FaberDaemonService(paths: paths)
        try service.start()
        defer { service.stop() }

        #expect(FileManager.default.fileExists(atPath: paths.liveSessionsURL.path))
        #expect(try fileMode(paths.liveSessionsURL) == 0o600)
        let decoded = try JSONDecoder().decode([LiveSession].self, from: Data(contentsOf: paths.liveSessionsURL))
        #expect(decoded.isEmpty)
    }
}
