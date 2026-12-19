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
}
