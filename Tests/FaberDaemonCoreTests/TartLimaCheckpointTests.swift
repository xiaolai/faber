#if !FABER_APP_STORE
@testable import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Managed desktop checkpoints")
struct TartLimaCheckpointTests {
    // Each test owns one synchronous driver. Even the launcher updates the
    // fake guest inline, so no test ever starts a VM or a subprocess.
    private final class Hypervisor: RuntimeCommandExecutor, @unchecked Sendable {
        var instances = ["guest": "Running"]
        var snapshots: [String] = []
        var commands: [RuntimeCommandSpec] = []
        var vmType = "qemu"
        var refuseStop = false
        var refuseSave = false
        var damagedClone = false
        var failRename = false
        var failApply = false
        var failLaunch = false
        var missingProof = false

        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            commands.append(spec)
            let a = spec.arguments
            let ok = RuntimeCommandOutput(exitCode: 0)
            let failed = RuntimeCommandOutput(exitCode: 1)
            switch (spec.executable, a[0]) {
            case ("tart", "get"):
                guard let state = instances[a[1]] else { return failed }
                let json = #"{"State":"\#(state)","Running":\#(state == "Running")}"#
                return .init(exitCode: 0, stdoutString: json)
            case ("tart", "suspend"):
                if !refuseSave { instances[a[1]] = "Suspended" }
            case ("tart", "clone"):
                guard instances[a[1]] == "Suspended", instances[a[2]] == nil else { return failed }
                instances[a[2]] = damagedClone ? "Stopped" : "Suspended"
            case ("tart", "rename"):
                if failRename && a[1].hasPrefix("faber-restore-") { return failed }
                guard instances[a[2]] == nil, let state = instances.removeValue(forKey: a[1]) else { return failed }
                instances[a[2]] = state
            case ("tart", "delete"):
                instances.removeValue(forKey: a[1])
            case ("tart", "stop"), ("limactl", "stop"):
                if !refuseStop { instances[a[1]] = "Stopped" }
            case ("limactl", "start"):
                instances["guest"] = "Running"
            case ("limactl", "list"):
                guard let state = instances["guest"] else { return failed }
                let json = #"{"name":"guest","status":"\#(state)","vmType":"\#(vmType)"}"#
                return .init(exitCode: 0, stdoutString: json)
            case ("limactl", "snapshot"):
                switch a[1] {
                case "create":
                    if !refuseSave { snapshots.append(a[4]) }
                case "list":
                    let json = snapshots.enumerated().map { index, tag in
                        #"{"id":"\#(index)","tag":"\#(tag)"}"#
                    }.joined(separator: "\n")
                    return .init(exitCode: 0, stdoutString: json)
                case "apply":
                    if failApply || instances["guest"] != "Running" || !snapshots.contains(a[4]) { return failed }
                case "delete": snapshots.removeAll { $0 == a[4] }
                default: return failed
                }
            default: return failed
            }
            return ok
        }

        func driver(_ directory: URL) -> TartLimaCheckpoint {
            TartLimaCheckpoint(executor: self, directory: directory, transitionTimeout: 0) { [self] spec in
                commands.append(spec)
                if failLaunch { throw POSIXError(.ENOENT) }
                if !missingProof { instances["guest"] = "Running" }
                return { true }
            }
        }
    }

    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    @Test("Tart requires a suspended clone, restores transactionally and resumes headlessly")
    func tartLifecycle() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mock = Hypervisor()
        let driver = mock.driver(directory)
        for operation in [CheckpointOperation.snapshot, .snapshot, .restore, .suspend, .resume, .suspend, .resume] {
            try driver.perform(operation, platform: .macos, name: "guest", tag: "faber-slot")
            #expect(mock.instances["guest"] == (operation == .suspend ? "Suspended" : "Running"))
        }
        #expect(mock.instances.count == 2)
        #expect(mock.commands.filter { $0.arguments.first == "clone" }.count == 3)
        #expect(mock.commands.filter { $0.arguments.first == "clone" }.allSatisfy {
            $0.environment["TART_NO_AUTO_PRUNE"] == "1" && !$0.arguments.contains("--overwrite")
        })
        #expect(mock.commands.filter { $0.arguments.first == "run" }.allSatisfy {
            $0.arguments == ["run", "--no-graphics", "--suspendable", "guest"]
        })
        try driver.stop(platform: .macos, name: "guest")
        #expect(mock.instances["guest"] == "Stopped")
    }

    @Test("Tart keeps the last good clone and recovers the original VM on a failed exchange")
    func tartRollback() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mock = Hypervisor()
        let driver = mock.driver(directory)
        try driver.perform(.snapshot, platform: .macos, name: "guest", tag: "faber-slot")
        let first = try #require(mock.instances.keys.first(where: { $0 != "guest" }))
        mock.damagedClone = true
        #expect(throws: (any Error).self) {
            try driver.perform(.snapshot, platform: .macos, name: "guest", tag: "faber-slot")
        }
        #expect(mock.instances["guest"] == "Running")
        mock.damagedClone = false
        mock.failRename = true
        #expect(throws: (any Error).self) {
            try driver.perform(.restore, platform: .macos, name: "guest", tag: "faber-slot")
        }
        #expect(mock.instances["guest"] == "Running")
        #expect(mock.instances[first] == "Suspended")
        #expect(mock.commands.last(where: { $0.arguments[0] == "clone" })?.arguments[1] == first)
    }

    @Test("A signal acknowledgement alone is insufficient, and uncertain launches retain RAM")
    func tartProof() throws {
        let mock = Hypervisor()
        let driver = mock.driver(directory)
        mock.refuseSave = true
        #expect(throws: (any Error).self) {
            try driver.perform(.suspend, platform: .macos, name: "guest", tag: "faber-slot")
        }
        mock.refuseSave = false
        try driver.perform(.suspend, platform: .macos, name: "guest", tag: "faber-slot")
        mock.missingProof = true
        #expect(throws: CheckpointFailure.self) {
            try driver.perform(.resume, platform: .macos, name: "guest", tag: "faber-slot")
        }
    }

    @Test("Lima QEMU checks each snapshot generation and reapplies RAM only after boot")
    func limaLifecycle() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mock = Hypervisor()
        let driver = mock.driver(directory)
        try driver.perform(.snapshot, platform: .linux, name: "guest", tag: "faber-copy")
        let first = mock.snapshots
        mock.refuseSave = true
        #expect(throws: (any Error).self) {
            try driver.perform(.snapshot, platform: .linux, name: "guest", tag: "faber-copy")
        }
        #expect(mock.snapshots == first)
        mock.refuseSave = false
        try driver.perform(.restore, platform: .linux, name: "guest", tag: "faber-copy")
        for _ in 0..<2 {
            try driver.perform(.suspend, platform: .linux, name: "guest", tag: "faber-sleep")
            #expect(mock.instances["guest"] == "Stopped")
            try driver.perform(.resume, platform: .linux, name: "guest", tag: "faber-sleep")
            #expect(mock.instances["guest"] == "Running")
            #expect(mock.snapshots.count == 2)
        }
        #expect(mock.commands.filter { $0.arguments.starts(with: ["snapshot", "apply"]) }.count == 3)
        #expect(mock.snapshots.first == first.first)
    }

    @Test("Unsupported Lima drivers and missing save evidence never stop a running guest")
    func limaFailClosed() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mock = Hypervisor()
        let driver = mock.driver(directory)
        for backend in ["vz", "qemu"] {
            mock.vmType = backend
            mock.refuseSave = true
            #expect(throws: (any Error).self) {
                try driver.perform(.suspend, platform: .linux, name: "guest", tag: "faber-sleep")
            }
        }
        #expect(!mock.commands.contains { $0.arguments[0] == "stop" })
        mock.refuseSave = false
        mock.refuseStop = true
        #expect(throws: (any Error).self) {
            try driver.perform(.suspend, platform: .linux, name: "guest", tag: "faber-sleep")
        }
        mock.refuseStop = false
        try driver.perform(.suspend, platform: .linux, name: "guest", tag: "faber-sleep")
        mock.failApply = true
        #expect(throws: JSONRPCError.self) {
            try driver.perform(.resume, platform: .linux, name: "guest", tag: "faber-sleep")
        }
        #expect(mock.instances["guest"] == "Stopped")
        mock.refuseStop = true
        #expect(throws: CheckpointFailure.self) {
            try driver.perform(.resume, platform: .linux, name: "guest", tag: "faber-sleep")
        }
    }

    @Test("Invalid VM identities and unsupported platforms fail before invoking a command")
    func invalidGuest() throws {
        let mock = Hypervisor()
        let driver = mock.driver(directory)
        for name in ["--help", "path/guest", "guest.yaml", " guest", "template:ubuntu"] {
            #expect(throws: (any Error).self) {
                try driver.perform(.restore, platform: .linux, name: name, tag: "faber-sleep")
            }
        }
        #expect(throws: (any Error).self) {
            try driver.perform(.snapshot, platform: .web, name: "guest", tag: "faber-snapshot")
        }
        #expect(mock.commands.isEmpty)
    }
}
#endif
