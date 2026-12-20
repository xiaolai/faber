@testable import FaberRuntime
import Darwin
import Foundation
import ImageIO
import Testing

struct RFBConsoleTests {
    @Test("Unregistered or replaced Windows consoles never reach the guest socket")
    func binding() throws {
        let executor = MockCommandExecutor { _ in .init(exitCode: 1) }
        let vm = LocalVMManager(executor: executor)
        let guest = LiveSession(sessionId: "guest", platform: .windows, device: "windows",
            posture: .desktop, host: "remote.invalid", status: "running", startedAt: "",
            metadata: ["transport": "qemu-rfb", "vmName": "windows", "vmPID": "123"])
        #expect(throws: LiveRuntimeError.self) { try vm.consoleFrame(guest) }
        #expect(throws: LiveRuntimeError.self) {
            try vm.consoleFrame(guest, width: 320, height: 240, action: .key(name: "enter"))
        }
        #expect(executor.executedSpecs.isEmpty)
    }

    @Test("A substituted local console endpoint is refused before protocol negotiation")
    func peerPID() throws {
        let url = URL(fileURLWithPath: "/tmp/\(UUID().uuidString).sock")
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(listener >= 0)
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(url.path.utf8) + [0]) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(result == 0)
        defer { unlink(url.path) }
        try #require(listen(listener, 2) == 0)
        #expect(throws: LiveRuntimeError.self) { try WindowsConsole.connect(url, expectedPID: getppid()) }
        let verified = try WindowsConsole.connect(url, expectedPID: getpid())
        close(verified)
    }

    @Test("Raw RGBX frames become unannotated PNG evidence")
    func pixels() throws {
        let image = WindowsConsole()
        #expect(image.encode(2, 1, [255, 0, 0, 0, 0, 0, 255, 0]))
        let data = try #require(image.png)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(decoded.width == 2 && decoded.height == 1)
    }

    private struct AliasProcess: QEMUProcessControl {
        let expected: String
        func signal(_ pid: pid_t, _ value: Int32) -> Int32 { value == 0 ? 0 : EPERM }
        func owns(_ pid: pid_t, pidFile: URL) -> Bool { pidFile.path == expected }
        func pause() {}
        func quit(_ pid: pid_t, socketURL: URL) -> Bool { false }
    }

    @Test("Listener and monitor use the verified QEMU launch spelling", arguments: [false, true], [false, true])
    func temporaryDirectoryAlias(privateRoot: Bool, privateLaunch: Bool) throws {
        let suffix = "/tmp/\(UUID().uuidString)"
        let root = URL(fileURLWithPath: privateRoot ? "/private" + suffix : suffix)
        let directory = root.appendingPathComponent("windows")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = directory.appendingPathComponent("demo.pid")
        try "424242".write(to: file, atomically: false, encoding: .utf8)
        let executor = MockCommandExecutor { _ in .init(exitCode: 0, stdoutString: "p424242\nf17\n") }
        let launch = URL(fileURLWithPath: (privateLaunch ? "/private" : "") + suffix + "/windows/demo.pid")
        let backend = QEMUBackend(executor: executor, vmRootDirectory: root, windowsISOResolver: .init(),
                                  qemu: AliasProcess(expected: launch.path))
        #expect(try backend.qmpSocket(for: file) == backend.qmpSocket(for: launch))
        var config = LocalWindowsVMConfig(vmName: "demo", diskImagePath: file.path, isoPath: "installer", accelerator: "tcg")
        let settings = directory.appendingPathComponent("demo.json")
        config.attachOnlyPID = 424242
        try JSONEncoder().encode(config).write(to: settings)
        let info = try #require(backend.discoverAll(hvAvailable: true).first { $0.vmName == "demo" })
        #expect(info.state == "running")
        #expect(info.details?.contains("accelerator=tcg") == true)
        config.attachOnlyPID = 424243
        try JSONEncoder().encode(config).write(to: settings)
        #expect(backend.discoverAll(hvAvailable: true).first { $0.vmName == "demo" }?.state == "unknown")
        let owner = try backend.windowsGuest(forwardedHost: "127.0.0.1:32830")
        #expect(owner.name == "demo" && owner.pid == 424242)
        try "424243".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: LiveRuntimeError.self) { try backend.windowsGuest(forwardedHost: "127.0.0.1:32830") }
        let other = directory.appendingPathComponent("other")
        try "424242".write(to: other, atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: other)
        #expect(throws: LiveRuntimeError.self) { try backend.windowsGuest(forwardedHost: "127.0.0.1:32830") }
    }
}
