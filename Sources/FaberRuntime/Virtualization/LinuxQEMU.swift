import Darwin
import FaberRust
import Foundation

extension LocalVMManager {
    private static func linuxPID(_ name: String) -> URL {
        let home = ProcessInfo.processInfo.environment["LIMA_HOME"].flatMap { value -> URL? in
            guard !value.isEmpty else { return nil }
            return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
        }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lima")
        return home.appendingPathComponent(name).appendingPathComponent("qemu.pid")
    }

    package func managedLinuxDisplay(name: String) throws -> (pid: Int32, monitor: URL) {
        let name = try LinuxDesktopTemplate.validatedName(name)
        let file = Self.linuxPID(name)
        let failure = LiveRuntimeError.ioFailed("Restart the managed Linux desktop with Faber and QEMU + HVF.")
        guard LinuxDesktopTemplate.profile(name) != nil, case let .guest(pid, _, _) = QEMUPIDFile.read(file) else { throw failure }
        let monitor = try qmpSocket(for: file)
        var path = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &path, UInt32(path.count))
        let argv = try executor.execute(RuntimeCommandSpec(executable: "/bin/ps",
            arguments: ["-ww", "-p", String(pid), "-o", "command="]))
        guard length > 0, String(decoding: path.prefix(Int(length)), as: UTF8.self).hasSuffix("/qemu-system-aarch64"),
              argv.exitCode == 0, faber_linux_qemu_owned_v1(monitor.deletingPathExtension().path, argv.stdoutString)
        else { throw failure }
        return (pid, monitor)
    }

    package func linuxDisplayEnvironment(name: String) throws -> [String: String] {
        let name = try LinuxDesktopTemplate.validatedName(name)
        guard LinuxDesktopTemplate.profile(name) != nil else { return [:] }
        let pid = Self.linuxPID(name)
        let monitor = try qmpSocket(for: pid)
        var hvf: Int32 = 0
        var size = MemoryLayout.size(ofValue: hvf)
        let available = sysctlbyname("kern.hv_support", &hvf, &size, nil, 0) == 0 && hvf == 1
        var buffer = [CChar](repeating: 0, count: 1024)
        guard faber_linux_qemu_plan_v1(monitor.deletingPathExtension().path, true, available, &buffer, buffer.count) else {
            throw LiveRuntimeError.ioFailed("Linux desktops require QEMU with HVF and private display sockets.")
        }
        return ["QEMU_SYSTEM_AARCH64": String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)]
    }

    func linuxDisplayMetadata(name: String) throws -> [String: String] {
        let owner = try managedLinuxDisplay(name: name)
        return ["transport": "qemu-rfb", "vmName": name, "vmPID": String(owner.pid)]
    }
}
