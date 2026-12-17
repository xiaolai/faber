import Foundation
import Testing
@testable import FaberCLI
@testable import FaberRuntime

@Suite("Effective guest memory and checkpointable Linux setup")
struct GuestMemoryTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let gib = ResourceGovernor.gib

    private func manager(_ mock: MockCommandExecutor, governor: ResourceGovernor? = nil) -> LocalVMManager {
        LocalVMManager(executor: mock, vmRootDirectory: root,
            governor: governor ?? .init(physicalRAM: 64 * gib, capacity: { _ in .max }))
    }

    private func metadata(_ platform: String, name: String = "guest") throws -> URL {
        let dir = root.appending(path: platform)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: name + ".json")
        try Data(#"{"memoryGiB":"4","cpus":"3","other":"keep"}"#.utf8).write(to: file)
        return file
    }

    private static func tool(_ spec: RuntimeCommandSpec) -> RuntimeCommandOutput {
        if spec.executable == "which" {
            return RuntimeCommandOutput(exitCode: 0, stdoutString: "/bin/" + (spec.arguments.first ?? "tool"))
        }
        return RuntimeCommandOutput(exitCode: 0)
    }

    @Test("Tart inventory MiB and Lima bytes supersede stale metadata and survive a setup without resizing")
    func effectiveRAM() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = try metadata("macos")
        let linux = try metadata("linux")
        let mock = MockCommandExecutor { spec in
            if spec.executable == "tart", spec.arguments == ["get", "guest", "--format", "json"] {
                return .init(exitCode: 0, stdoutString: #"{"Memory":6656,"State":"Stopped"}"#)
            }
            if spec.executable == "limactl", spec.arguments == ["list", "--json", "guest"] {
                return .init(exitCode: 0, stdoutString: #"{"name":"guest","status":"Stopped","memory":10737418240,"vmType":"qemu"}"#)
            }
            return Self.tool(spec)
        }
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in .max })
        let owner = manager(mock, governor: governor)
        #expect(try owner.configuredRAM(platform: .macos, name: "guest") == 6656 << 20)
        #expect(try owner.configuredRAM(platform: .linux, name: "guest") == 10 * gib)
        _ = try owner.setup(platform: .macos, name: "guest", memoryGiB: 2)
        _ = try owner.setup(platform: .linux, name: "guest", memoryGiB: 2, checkpointable: true)
        #expect(governor.usage.reservedBytes == 13 * gib)
        #expect(!mock.executedSpecs.contains { ["create", "set", "clone"].contains($0.arguments.first ?? "") })
        let offline = manager(MockCommandExecutor { _ in .init(exitCode: 127) })
        #expect(try offline.configuredRAM(platform: .macos, name: "guest") == 6656 << 20)
        #expect(try offline.configuredRAM(platform: .linux, name: "guest") == 10 * gib)
        for url in [mac, linux] {
            let fields = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            #expect(fields["cpus"] as? String == "3")
            #expect(fields["other"] as? String == "keep")
        }
    }

    @Test("An existing Tart guest keeps legacy memory when the inventory lacks sizes")
    func fallbackRAM() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try metadata("macos")
        let mock = MockCommandExecutor { spec in
            if spec.executable == "tart", spec.arguments == ["list"] {
                return .init(exitCode: 0, stdoutString: "local\tguest\t50\t20\tstopped\n")
            }
            return Self.tool(spec)
        }
        let owner = manager(mock)
        _ = try owner.setup(platform: .macos, name: "guest", memoryGiB: 16)
        #expect(try owner.configuredRAM(platform: .macos, name: "guest") == 4 * gib)
        #expect(!mock.executedSpecs.contains { $0.arguments.first == "set" })
    }

    @Test("A failed Tart resize never publishes the requested allocation")
    func failedResize() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = MockCommandExecutor { spec in
            if spec.executable == "tart", spec.arguments.first == "set" { return .init(exitCode: 1) }
            return Self.tool(spec)
        }
        #expect(throws: LiveRuntimeError.self) { try manager(mock).setup(platform: .macos, name: "guest") }
        #expect(mock.executedSpecs.contains { $0.arguments.first == "set" })
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "macos/guest.json").path))
    }

    @Test("Do not start oversized Linux guests on the strength of a smaller setup request")
    func largerGuestIsRefused() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments.first == "list" {
                return .init(exitCode: 0, stdoutString: #"{"name":"guest","status":"Stopped","memory":8589934592,"vmType":"qemu"}"#)
            }
            return Self.tool(spec)
        }
        let governor = ResourceGovernor(physicalRAM: 16 * gib, capacity: { _ in .max })
        let owner = manager(mock, governor: governor)
        #expect(throws: ResourceGovernor.Refusal.self) {
            try owner.setup(platform: .linux, name: "guest", memoryGiB: 2)
        }
        #expect(!mock.executedSpecs.contains { $0.arguments.first == "start" })
        #expect(governor.usage.reservedBytes == 2 * gib)
    }

    @Test("Checkpointable onboarding refuses existing VZ, unverified, and failed inventories")
    func refusesUnsupportedBackend() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for reply in [
            #"{"name":"guest","status":"Stopped","memory":4294967296,"vmType":"vz"}"#,
            #"{"name":"guest","status":"Running","memory":4294967296}"#, "invalid", "",
        ] {
            let mock = MockCommandExecutor { spec in
                if spec.executable == "limactl", spec.arguments.first == "list" {
                    return .init(exitCode: reply.isEmpty ? 1 : 0, stdoutString: reply)
                }
                return Self.tool(spec)
            }
            #expect(throws: LiveRuntimeError.self) {
                try manager(mock).setup(platform: .linux, name: "guest", checkpointable: true)
            }
            #expect(!mock.executedSpecs.contains { ["create", "start"].contains($0.arguments.first ?? "") })
        }
    }

    @Test("Repeated setup recovers one running guest charge without restarting or resizing it")
    func idempotentSetup() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let mock = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments.first == "list" {
                return .init(exitCode: 0, stdoutString: #"{"name":"guest","status":"Running","memory":6442450944,"vmType":"qemu"}"#)
            }
            return Self.tool(spec)
        }
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in .max })
        let owner = manager(mock, governor: governor)
        for size in [4, 12] {
            let receipt = try owner.setup(platform: .linux, name: "guest", memoryGiB: size, checkpointable: true)
            #expect(receipt.commands.isEmpty)
            #expect(governor.usage.reservedBytes == 9 * gib)
        }
    }

    @Test("Standalone admission counts the complete allocation of paused guests")
    func pausedGuests() throws {
        let mock = MockCommandExecutor { spec in
            if spec.executable == "limactl", spec.arguments.starts(with: ["list", "--format"]) {
                return .init(exitCode: 0, stdoutString: "faber-linux\tPaused\taarch64\t4\t6GiB\t64GiB\n")
            }
            if spec.executable == "limactl", spec.arguments.starts(with: ["list", "--json"]) {
                return .init(exitCode: 0, stdoutString: #"{"name":"faber-linux","status":"Paused","memory":6442450944,"vmType":"qemu"}"#)
            }
            return Self.tool(spec)
        }
        let governor = ResourceGovernor(physicalRAM: 64 * gib, capacity: { _ in .max })
        try manager(mock, governor: governor).accountForRunningGuests(excluding: .macos, name: nil)
        #expect(governor.usage.reservedBytes == 9 * gib)
        #expect(governor.usage.activeHeavyVMs == 1)
    }

    @Test("CLI setup keeps ordinary VZ and checkpointable QEMU guests separate")
    func cliSetup() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for checkpointable in [true, false] {
            var created = false
            let expectedName = checkpointable ? "faber-linux-qemu" : "faber-linux"
            let backend = checkpointable ? "qemu" : "vz"
            let mock = MockCommandExecutor { spec in
                if spec.executable == "limactl" {
                    if spec.arguments.first == "create" { created = true }
                    if spec.arguments == ["list", "--json", expectedName] {
                        if !created { return .init(exitCode: 1) }
                        let output = #"{"name":"\#(expectedName)","status":"Stopped","memory":4294967296,"vmType":"\#(backend)"}"#
                        return .init(exitCode: 0, stdoutString: output)
                    }
                }
                return Self.tool(spec)
            }
            let arguments = ["vm", "setup", "linux", "--json"] + (checkpointable ? ["--checkpointable"] : [])
            guard case .vm(let command) = try CLIParser.parse(arguments) else {
                Issue.record("Expected VM command")
                return
            }
            let out = try VMCommands.run(command, vmManager: manager(mock))
            let receipt = try JSONDecoder().decode(LocalVMSetupReceipt.self, from: Data(out.stdout.utf8))
            #expect(receipt.vmName == expectedName)
            let create = try #require(mock.executedSpecs.first { $0.arguments.first == "create" })
            #expect(create.arguments.contains("--vm-type=" + backend))
            #expect(create.arguments.contains("--name=" + expectedName))
            #expect(create.arguments.contains("--mount-type=reverse-sshfs") == checkpointable)
        }
    }
}
