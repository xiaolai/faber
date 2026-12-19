@testable import FaberRuntime
import Foundation
import Testing

struct WindowsInstallerMediaTests {
    @Test(arguments: [false, true])
    func windowsInstallerMediaPreservesLegacyControllers(legacy: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appending(path: "windows")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let drivers = dir.appending(path: "virtio-win.iso")
        let installer = dir.appending(path: "Windows,ARM.iso")
        let disk = dir.appending(path: "demo.qcow2")
        let config = dir.appending(path: "demo.json")
        try Data().write(to: drivers)
        let executor = MockCommandExecutor { spec in
            if spec.executable.hasSuffix("which"), let tool = spec.arguments.first {
                return .init(exitCode: tool.hasPrefix("qemu") ? 0 : 1, stdoutString: "/bin/\(tool)\n")
            }
            return .init(exitCode: 0, stdoutString: "QEMU 11\n")
        }
        let backend = QEMUBackend(executor: executor, vmRootDirectory: root, windowsISOResolver: .init(),
                                  qemu: LocalQEMUProcessControl(executor: executor))
        func setup(_ path: String?) throws -> LocalWindowsVMConfig {
            _ = try backend.setup(vmName: "demo", isoPath: path, cpus: 4, memoryGiB: 8, diskGiB: 80)
            return try JSONDecoder().decode(LocalWindowsVMConfig.self, from: Data(contentsOf: config))
        }
        if legacy {
            let old = LocalWindowsVMConfig(vmName: "demo", diskImagePath: disk.path)
            try JSONEncoder().encode(old).write(to: config)
        }
        let empty = try setup(nil)
        #expect(empty.isoPath == nil)
        try Data().write(to: disk)
        try Data().write(to: installer)
        let prepared = try setup(installer.path)
        #expect((prepared.usbInstaller == true) == !legacy)
        _ = try backend.start(vmName: "demo")
        let args = try #require(executor.executedSpecs.last?.arguments)
        let monitor = try backend.qmpSocket(for: dir.appendingPathComponent("demo.pid"))
        let console = monitor.deletingPathExtension().appendingPathExtension("rfb")
        let index = try #require(args.firstIndex(of: "-vnc"))
        #expect(args[index + 1] == "unix:\(console.path)")
        #expect(args.filter { $0 == "-vnc" }.count == 1)
        if legacy {
            #expect(args.contains("-cdrom"))
            #expect(!args.contains(where: { $0.contains("virtio-win.iso") }))
        } else {
            #expect(!args.contains("-cdrom"))
            #expect(args.contains("usb-storage,drive=install0"))
            #expect(args.contains("usb-storage,drive=install1"))
            #expect(args.filter { $0.hasSuffix("format=raw,media=cdrom,readonly=on") }.count == 2)
            #expect(args.contains(where: { $0.contains("Windows,,ARM.iso") }))
            #expect(args.contains(where: { $0.contains("virtio-win.iso") }))
        }
    }
}
