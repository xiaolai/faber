import Darwin
import Foundation
import Testing
@testable import FaberRuntime

@Suite("QEMU shutdown identity checks")
struct VMShutdownTests {
    private struct NoTools: RuntimeCommandExecutor {
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            RuntimeCommandOutput(exitCode: 127)
        }
    }

    // Each synchronous test has an independent simulated guest and temporary PID file.
    private final class Guest: QEMUProcessControl, @unchecked Sendable {
        var sent: [Int32] = []
        var signalError: Int32 = 0
        var probeError: Int32 = 0
        var belongsToVM = true
        var quitRequested = false
        var onPause: (() -> Void)?
        func signal(_ pid: pid_t, _ value: Int32) -> Int32 {
            guard value != 0 else { return probeError }
            sent.append(value)
            return signalError
        }
        func owns(_ pid: pid_t, pidFile: URL) -> Bool { belongsToVM }
        func quit(_ pid: pid_t, socketURL: URL) -> Bool {
            quitRequested = true
            return true
        }
        func pause() { onPause?() }
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var pidFile: URL { root.appendingPathComponent("windows/faber-windows.pid") }
    private func manager(for guest: Guest) throws -> LocalVMManager {
        try FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "1234567\n".write(to: pidFile, atomically: true, encoding: .utf8)
        var manager = LocalVMManager(executor: NoTools(), vmRootDirectory: root)
        manager.qemu = guest
        return manager
    }

    @Test("A session cannot shut down a replacement guest under the same VM name")
    func sessionPID() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let manager = try manager(for: guest)
        #expect(try !manager.stopWindowsQEMU(vmName: "faber-windows", expectedPID: 1234568).ok)
        #expect(guest.sent.isEmpty)
        #expect(!guest.quitRequested)
        #expect(FileManager.default.fileExists(atPath: pidFile.path))
        guest.onPause = { guest.probeError = ESRCH; guest.onPause = nil }
        let result = try manager.stopWindowsQEMU(vmName: "faber-windows", expectedPID: 1234567)
        #expect(result.ok && result.backend == "qemu-hvf")
        #expect(guest.sent == [SIGTERM])
        #expect(!FileManager.default.fileExists(atPath: pidFile.path))
    }

    @Test("Signal denial does not fall through to a monitor quit or another signal")
    func signalDenied() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let manager = try manager(for: guest)
        guest.signalError = EPERM
        #expect(try !manager.stop(platform: .windows).ok)
        #expect(guest.sent == [SIGTERM])
        #expect(!guest.quitRequested)
        #expect(FileManager.default.fileExists(atPath: pidFile.path))
    }

    @Test("A replacement PID file with the same number is preserved", arguments: [ESRCH, Int32(0)])
    func replacementDuringGracePeriod(probe: Int32) throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let manager = try manager(for: guest)
        guest.onPause = {
            guest.onPause = nil
            do {
                try "1234567\n".write(to: pidFile, atomically: true, encoding: .utf8)
                guest.probeError = probe
            } catch { Issue.record(error) }
        }
        #expect(try !manager.stop(platform: .windows).ok)
        #expect(guest.sent == [SIGTERM])
        #expect(FileManager.default.fileExists(atPath: pidFile.path))
    }

    @Test("A symlink cannot select the process to signal")
    func refusesSymlink() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let manager = try manager(for: guest)
        let other = root.appendingPathComponent("other.pid")
        try FileManager.default.moveItem(at: pidFile, to: other)
        try FileManager.default.createSymbolicLink(at: pidFile, withDestinationURL: other)
        #expect(try !manager.stop(platform: .windows).ok)
        #expect(guest.sent.isEmpty)
        #expect(!guest.quitRequested)
    }

    @Test("Inventory does not call a reused or inaccessible PID a running or stopped guest")
    func inventory() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let guest = Guest()
        let manager = try manager(for: guest)
        let config = LocalWindowsVMConfig(diskImagePath: root.appendingPathComponent("windows/disk.qcow2").path)
        try JSONEncoder().encode(config).write(to: pidFile.deletingPathExtension().appendingPathExtension("json"))
        #expect(manager.probeWindowsDefaultVM(hvAvailable: true).state == "running")
        guest.belongsToVM = false
        #expect(manager.probeWindowsDefaultVM(hvAvailable: true).state == "unknown")
        guest.probeError = EPERM
        #expect(manager.probeWindowsDefaultVM(hvAvailable: true).state == "unknown")
        #expect(guest.sent.isEmpty)
    }
}
