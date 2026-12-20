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
            if spec.executable == "sysctl" { return .init(exitCode: 0, stdoutString: "1\n") }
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
        do {
            // Existing legacy and USB-controller profiles keep their original hardware.
            let old = LocalWindowsVMConfig(vmName: "demo", diskImagePath: disk.path, usbInstaller: legacy ? nil : true)
            try JSONEncoder().encode(old).write(to: config)
            try Data().write(to: disk)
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
        #expect(args[index + 1] == "unix:\(console.path),id=console")
        #expect(args.filter { $0 == "-vnc" }.count == 2)
        let shared = monitor.deletingPathExtension().appendingPathExtension("share")
        #expect(args.contains("unix:\(shared.path),id=share,password=on"))
        #expect(args.contains("hvf") && !args.contains("tcg"))
        try Data("invalid".utf8).write(to: dir.appending(path: "demo.pid"))
        #expect(throws: LiveRuntimeError.self) { try backend.start(vmName: "demo") }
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

    @Test
    func namedGuestKeepsPrivateFirmwareAndRejectsMissingState() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appending(path: "windows")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for path in ["AAVMF_CODE.ms.fd", "AAVMF_VARS.ms.fd", "setup.iso"] {
            try Data([1]).write(to: dir.appending(path: path))
        }
        let executor = MockCommandExecutor { spec in
            if spec.executable == "sysctl" { return .init(exitCode: 0, stdoutString: "1") }
            return .init(exitCode: 0, stdoutString: "/bin/qemu")
        }
        let owner = LocalVMManager(executor: executor, vmRootDirectory: root)
        let backend = owner.qemuBackend
        func setup() throws {
            _ = try backend.setup(vmName: "custom", isoPath: dir.appending(path: "setup.iso").path,
                                  cpus: 4, memoryGiB: 8, diskGiB: 80)
        }
        let template = dir.appending(path: "AAVMF_VARS.ms.fd")
        try FileManager.default.removeItem(at: template)
        #expect(throws: LiveRuntimeError.self) { try setup() }
        for artifact in ["custom.json", "custom.hardware", "custom.qcow2"] {
            #expect(!FileManager.default.fileExists(atPath: dir.appending(path: artifact).path))
        }
        #expect(!executor.executedSpecs.contains { $0.arguments.first == "create" })
        try Data([1]).write(to: template)
        try setup()
        let vars = dir.appending(path: "custom.hardware/vars.fd")
        #expect(try LocalWindowsVMConfig.load(name: "custom", root: root).secureHardware == true)
        #expect(try Data(contentsOf: vars) == Data([1]))
        try Data([2]).write(to: vars)
        try Data().write(to: dir.appending(path: "custom.qcow2"))
        try setup()
        #expect(try Data(contentsOf: vars) == Data([2]))
        #expect(try Data(contentsOf: dir.appending(path: "AAVMF_VARS.ms.fd")) == Data([1]))
        #expect(owner.probeWindowsVM(name: "custom").provisioned)
        #expect(!owner.probeWindowsVM(name: "absent").provisioned)
        #expect(!owner.probeWindowsVM(name: nil).provisioned)
        try FileManager.default.removeItem(at: vars)
        do {
            _ = try backend.start(vmName: "custom")
            Issue.record("Unexpected boot without per-guest firmware")
        } catch LiveRuntimeError.ioFailed(let message) {
            #expect(message.contains("Missing private Windows firmware"))
        }
    }

    @Test("Interrupted secure setup never reclassifies the disk as legacy", arguments: [false, true])
    func interruptedSecureSetup(partialDisk: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appending(path: "windows")
        let disk = dir.appending(path: "demo.qcow2")
        let vars = dir.appending(path: "demo.hardware/vars.fd")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in ["AAVMF_CODE.ms.fd", "AAVMF_VARS.ms.fd"] {
            try Data([1]).write(to: dir.appending(path: name))
        }
        let executor = MockCommandExecutor { spec in
            if spec.arguments.first == "create" {
                if partialDisk { try? Data([2]).write(to: disk) }
                return .init(exitCode: 1, stdoutString: "", stderrString: "Interrupted disk creation")
            }
            return .init(exitCode: 0, stdoutString: "/bin/qemu")
        }
        let backend = LocalVMManager(executor: executor, vmRootDirectory: root).qemuBackend
        func setup() throws {
            _ = try backend.setup(vmName: "demo", isoPath: nil, cpus: 4, memoryGiB: 8, diskGiB: 80)
        }
        #expect(throws: (any Error).self) { try setup() }
        #expect(try Data(contentsOf: vars) == Data([1]))
        try Data([3]).write(to: vars)
        do {
            try setup()
            Issue.record("An interrupted Windows guest must not be adopted.")
        } catch let LiveRuntimeError.ioFailed(message) {
            #expect(message.contains("Restore") && message.contains("--name"))
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "demo.json").path))
        #expect(try Data(contentsOf: vars) == Data([3]))
        #expect((try? Data(contentsOf: disk)) == (partialDisk ? Data([2]) : nil))
        #expect(executor.executedSpecs.filter { $0.arguments.first == "create" }.count == 1)
    }
}
