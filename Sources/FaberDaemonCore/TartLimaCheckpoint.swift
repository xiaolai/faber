import FaberRust
#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

/// The router owns the guest lane and reservations. Only a confirmed save and
/// an observed hypervisor state transition let it refund the guest's RAM.
struct TartLimaCheckpoint: Sendable {
    typealias Launcher = @Sendable (RuntimeCommandSpec) throws -> @Sendable () -> Bool
    let executor: any RuntimeCommandExecutor
    private let directory: URL
    private let transitionTimeout: TimeInterval
    private let launch: Launcher

    init(executor: any RuntimeCommandExecutor,
         directory: URL = DaemonPaths.standard.directory.appendingPathComponent("checkpoints"),
         transitionTimeout: TimeInterval = 60, launch: @escaping Launcher = ProcessCommandExecutor.launchTart) {
        self.executor = executor
        self.directory = directory
        self.transitionTimeout = transitionTimeout
        self.launch = launch
    }

    func perform(_ operation: CheckpointOperation, platform: FaberPlatform, name: String, tag: String) throws {
        try validate(name)
        try validate(tag)
        guard faber_resource_checkpoint_tag_v1(tag.hasPrefix("faber-"), tag != name) else { throw JSONRPCError.invalid("Invalid checkpoint tag") }
        let slot = Slot(root: directory, platform: platform, name: name, tag: tag)
        switch faber_resource_checkpoint_backend_v1(platform == .macos, platform == .linux) {
        case 1:
            switch faber_resource_checkpoint_verb_v1(operation == .snapshot, operation == .suspend, operation == .resume, operation == .restore) {
            case 1: try snapshotTart(name, slot: slot)
            case 2: try suspendTart(name)
            case 3: try resumeTart(name)
            case 4: try restoreTart(name, slot: slot)
            default: throw JSONRPCError.invalid("Unexpected checkpoint operation.")
            }
        case 2:
            try checkpointLima(operation, name: name, slot: slot)
        default:
            throw JSONRPCError.offline("No Tart or Lima guest for this platform.")
        }
    }

    func stop(platform: FaberPlatform, name: String) throws {
        try validate(name)
        switch faber_resource_checkpoint_backend_v1(platform == .macos, platform == .linux) {
        case 1:
            if try tartState(name) != "stopped" { try run("tart", ["stop", name]) }
            try waitForTart(name, state: "stopped")
        case 2:
            let guest = try limaGuest(name)
            if guest.status == "Running" { try run("limactl", ["stop", name]) }
            guard try limaGuest(name).status == "Stopped" else {
                throw JSONRPCError.offline("Lima did not confirm shutdown.")
            }
        default:
            throw JSONRPCError.offline("No Tart or Lima guest for this platform.")
        }
    }

    private func validate(_ value: String) throws {
        guard faber_resource_checkpoint_name_v1(try RuntimeInputSanitizer.validateBundleIdentifier(value) == value,
              !value.lowercased().hasSuffix(".yaml") && !value.lowercased().hasSuffix(".yml")) else {
            throw JSONRPCError.invalid("Invalid local guest name")
        }
    }

    /// Avoid replacing an intact hypervisor snapshot with a half-written save.
    /// Publish only UUIDs. A damaged pointer can never name an arbitrary guest.
    private struct Slot {
        let pointer: URL
        let tag: String

        init(root: URL, platform: FaberPlatform, name: String, tag: String) {
            self.tag = tag
            let key = ArtifactStore.sha256(Data("\(platform.rawValue)/\(name)/\(tag)".utf8))
            pointer = root.appendingPathComponent(key)
        }

        func current() throws -> String {
            guard let id = try? String(contentsOf: pointer, encoding: .utf8), UUID(uuidString: id) != nil else {
                throw JSONRPCError.offline("No verified checkpoint. Create a new snapshot first.")
            }
            return tag + "-" + id
        }

        func publish(_ id: UUID) throws {
            try FileManager.default.createDirectory(at: pointer.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try Data(id.uuidString.utf8).write(to: pointer, options: .atomic)
        }
    }

    @discardableResult
    private func run(_ executable: String, _ args: [String]) throws -> Data {
        var environment = executable == "tart" ? ["TART_NO_AUTO_PRUNE": "1"] : [:]
        if executable == "limactl", args.first == "start", let name = args.last {
            environment = try LocalVMManager().linuxDisplayEnvironment(name: name)
        }
        let spec = RuntimeCommandSpec(executable: executable, arguments: args, environment: environment)
        let result = try executor.execute(spec)
        guard result.exitCode == 0 else {
            throw JSONRPCError.offline("\(executable) \(args[0]) failed. Check guest state and snapshot support.")
        }
        return result.stdout
    }

    // MARK: - Tart

    private func tartState(_ name: String) throws -> String {
        struct Info: Decodable { let State: String; let Running: Bool }
        let data = try run("tart", ["get", name, "--format", "json"])
        guard let info = try? JSONDecoder().decode(Info.self, from: data),
              faber_resource_tart_state_v1(["running", "suspended", "stopped"].contains(info.State.lowercased()),
                info.Running == (info.State.lowercased() == "running")) else {
            throw JSONRPCError.offline("Tart returned an unknown or inconsistent guest state.")
        }
        return info.State.lowercased()
    }

    private func waitForTart(_ name: String, state: String, alive: () -> Bool = { true }) throws {
        let deadline = ProcessInfo.processInfo.systemUptime + transitionTimeout
        repeat {
            let matched = try tartState(name) == state
            let running = alive()
            if faber_resource_tart_ready_v1(matched, running) { return }
            if !running || ProcessInfo.processInfo.systemUptime >= deadline { break }
            Thread.sleep(forTimeInterval: 0.2)
        } while true
        throw JSONRPCError.offline("Tart did not confirm \(state). Check that the guest supports suspension.")
    }

    private func suspendTart(_ name: String) throws {
        guard try tartState(name) == "running" else { throw JSONRPCError.offline("Tart guest is not running.") }
        // A successful 'tart suspend' only means SIGUSR1 was sent.
        try run("tart", ["suspend", name])
        try waitForTart(name, state: "suspended")
    }

    private func resumeTart(_ name: String) throws {
        let state = try? tartState(name)
        let plan = faber_resource_tart_resume_v1(state != nil, state == "running", state == "suspended")
        guard plan != 1 else {
            throw CheckpointFailure.resumeUnverified
        }
        guard plan == 0 else { throw JSONRPCError.offline("Tart has no suspended state to restore.") }
        let alive = try launch(.init(executable: "tart", arguments: ["run", "--no-graphics", "--suspendable", name]))
        do { try waitForTart(name, state: "running", alive: alive) }
        catch {
            if !alive(), (try? tartState(name)) == "suspended" { throw error }
            throw CheckpointFailure.resumeUnverified
        }
    }

    private func discardClone(_ candidate: String) {
        let state = try? tartState(candidate)
        if faber_resource_tart_discard_v1(state != nil, state != "running") {
            _ = try? run("tart", ["delete", candidate])
        }
    }

    private func cloneSuspended(_ name: String, to candidate: String) throws {
        guard try tartState(name) == "suspended" else { throw JSONRPCError.offline("Missing Tart saved state.") }
        try run("tart", ["clone", name, candidate])
        guard (try? tartState(candidate)) == "suspended" else {
            discardClone(candidate)
            throw JSONRPCError.offline("Cloned guest did not retain its saved state.")
        }
    }

    private func snapshotTart(_ name: String, slot: Slot) throws {
        let old = try? slot.current()
        let id = UUID()
        let candidate = slot.tag + "-" + id.uuidString
        try suspendTart(name)
        do { try cloneSuspended(name, to: candidate) }
        catch {
            try resumeTart(name)
            throw error
        }
        do {
            try resumeTart(name)
            try slot.publish(id)
        } catch {
            discardClone(candidate)
            throw error
        }
        if let old { discardClone(old) }
    }

    private func restoreTart(_ name: String, slot: Slot) throws {
        let candidate = "faber-restore-" + UUID().uuidString
        let backup = "faber-original-" + UUID().uuidString
        try cloneSuspended(slot.current(), to: candidate)
        defer { discardClone(candidate) }
        try suspendTart(name)
        do { try run("tart", ["rename", name, backup]) }
        catch {
            try resumeTart(name)
            throw error
        }
        do { try run("tart", ["rename", candidate, name]) }
        catch {
            try run("tart", ["rename", backup, name])
            try resumeTart(name)
            throw error
        }
        do { try resumeTart(name) }
        catch CheckpointFailure.resumeUnverified { throw CheckpointFailure.resumeUnverified }
        catch {
            // Never rename or discard a guest that may already be running.
            if (try? tartState(name)) == "suspended" {
                try run("tart", ["rename", name, candidate])
                try run("tart", ["rename", backup, name])
                try resumeTart(name)
            }
            throw error
        }
        if (try? tartState(backup)) == "suspended" { _ = try? run("tart", ["delete", backup]) }
    }

    // MARK: - Lima

    private struct LimaGuest: Decodable {
        let name, status, vmType: String
    }

    private func limaGuest(_ name: String) throws -> LimaGuest {
        let data = try run("limactl", ["list", "--json", name])
        guard let guest = try? JSONDecoder().decode(LimaGuest.self, from: data),
              faber_resource_lima_state_v1(guest.name == name, ["Running", "Stopped"].contains(guest.status)) else {
            throw JSONRPCError.offline("Lima did not confirm the requested guest and state.")
        }
        return guest
    }

    private func verifyLimaSnapshot(_ tag: String, name: String) throws {
        struct Snapshot: Decodable { let tag: String; let id: String }
        let data = try run("limactl", ["snapshot", "list", name, "--json"])
        let rows = try? data.split(separator: 10).map { try JSONDecoder().decode(Snapshot.self, from: Data($0)) }
        guard let matches = rows?.filter({ $0.tag == tag }), faber_resource_lima_snapshot_v1(matches.count == 1, matches.first?.id.isEmpty == false) else {
            throw JSONRPCError.offline("Lima snapshot is missing or ambiguous.")
        }
    }

    private func checkpointLima(_ operation: CheckpointOperation, name: String, slot: Slot) throws {
        let guest: LimaGuest
        do { guest = try limaGuest(name) }
        catch {
            if operation == .resume { throw CheckpointFailure.resumeUnverified }
            throw error
        }
        let action = faber_resource_lima_action_v1(operation == .resume, guest.status == "Stopped",
                                                  guest.vmType == "qemu", guest.status == "Running")
        if action == 1 { throw CheckpointFailure.resumeUnverified }
        if action == 2 {
            throw JSONRPCError.offline("This Lima driver cannot save live VM state. Use a QEMU-backed instance.")
        }
        guard action == 0 else {
            throw JSONRPCError.offline("Lima guest state changed. Refresh the target before retrying.")
        }
        switch operation {
        case .snapshot, .suspend:
            let old = try? slot.current()
            let id = UUID()
            let tag = slot.tag + "-" + id.uuidString
            try run("limactl", ["snapshot", "create", name, "--tag", tag])
            try verifyLimaSnapshot(tag, name: name)
            guard try limaGuest(name).status == "Running" else {
                throw JSONRPCError.offline("Lima lost the running guest during snapshot creation.")
            }
            try slot.publish(id)
            if let old { _ = try? run("limactl", ["snapshot", "delete", name, "--tag", old]) }
            if operation == .suspend { try stop(platform: .linux, name: name) }
        case .restore, .resume:
            let tag = try slot.current()
            try verifyLimaSnapshot(tag, name: name)
            do {
                // Offline qemu-img restore applies only the disk. Applying to
                // the running QEMU instance restores the saved guest RAM too.
                if operation == .resume {
                    try run("limactl", ["start", "--tty=false", "--timeout", "120s", name])
                }
                guard try limaGuest(name).status == "Running" else {
                    throw JSONRPCError.offline("Lima did not confirm a running guest.")
                }
                try run("limactl", ["snapshot", "apply", name, "--tag", tag])
                guard try limaGuest(name).status == "Running" else {
                    throw JSONRPCError.offline("Lima did not confirm restore.")
                }
            } catch {
                if operation == .resume {
                    do { try stop(platform: .linux, name: name) }
                    catch { throw CheckpointFailure.resumeUnverified }
                }
                throw error
            }
        }
    }
}
#endif
