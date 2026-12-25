import FaberProtocol
import FaberRust
import Foundation

struct MobileGuestLaunchHandle {
    let pid: pid_t?
    let stop: () -> Bool
}

/// A launcher can roll back only the child it created. Neither a matching AVD
/// name nor a new ADB/HDC inventory entry proves ownership of a process.
protocol MobileGuestLaunching: RuntimeCommandExecutor {
    func launchMobileGuest(_ command: RuntimeCommandSpec) throws -> () -> Bool
    func launchMobileGuestHandle(_ command: RuntimeCommandSpec) throws -> MobileGuestLaunchHandle
}

extension MobileGuestLaunching {
    func launchMobileGuestHandle(_ command: RuntimeCommandSpec) throws -> MobileGuestLaunchHandle {
        MobileGuestLaunchHandle(pid: nil, stop: try launchMobileGuest(command))
    }
}

extension ProcessCommandExecutor: MobileGuestLaunching {
    func launchMobileGuest(_ command: RuntimeCommandSpec) throws -> () -> Bool {
        try launchMobileGuestHandle(command).stop
    }

    func launchMobileGuestHandle(_ command: RuntimeCommandSpec) throws -> MobileGuestLaunchHandle {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = [command.executable] + command.arguments
        let keys = ["PATH", "HOME", "USER", "TMPDIR", "LANG", "ANDROID_HOME", "ANDROID_SDK_ROOT",
                    "ANDROID_AVD_HOME", "ANDROID_USER_HOME", "ANDROID_EMULATOR_HOME", "HOS_SDK_HOME"]
        var env = ProcessInfo.processInfo.environment.filter { keys.contains($0.key) }
        env["PATH"] = Self.augmentedPATH(existing: env["PATH"])
        env.merge(command.environment) { _, value in value }
        child.environment = env
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        let pid = child.processIdentifier
        return MobileGuestLaunchHandle(pid: pid, stop: {
            // A vendor launcher that has already detached its child can no
            // longer prove ownership. Never substitute a name-based stop.
            guard child.isRunning else { return false }
            _ = SafeSubprocess.terminateAndReap(child, gracePeriod: 10.0)
            return !child.isRunning
        })
    }
}

protocol MobileStartupAdapter {
    func start(options: LiveStartOptions, startup: MobileGuestStartup) throws -> LiveSession
}

/// Only the owner of the launch handle can attest to a completed rollback.
/// The scheduler consumes this proof before exposing the original error.
package struct VerifiedGuestRollback: LocalizedError {
    package let failure: any Error
    fileprivate init(_ failure: any Error) { self.failure = failure }
    package var errorDescription: String? { failure.localizedDescription }
}

/// One transaction per start call. Attach-only paths leave rollback empty.
final class MobileGuestStartup {
    private var stopOwnedChild: (() -> Bool)?
    private(set) var launchedProcessIdentifier: pid_t?

    /// simctl owns the Simulator process. A successful, UDID-scoped boot
    /// establishes rollback authority even though the command exits at once.
    func simulatorBooted(shutdown: @escaping () -> Bool) {
        launchedProcessIdentifier = nil
        stopOwnedChild = shutdown
    }

    func launch(_ command: RuntimeCommandSpec, detached: RuntimeCommandSpec,
                host: String?, executor: any RuntimeCommandExecutor) throws {
        let launcher = executor as? any MobileGuestLaunching
        if faber_observe_guest_launch_v1(host == nil, launcher != nil), let launcher {
            let handle = try launcher.launchMobileGuestHandle(command)
            launchedProcessIdentifier = handle.pid
            stopOwnedChild = handle.stop
        } else {
            // A detached remote shell has no transferable Process handle.
            try executor.executeChecked(detached)
            launchedProcessIdentifier = nil
            stopOwnedChild = { false }
        }
    }

    func rollback(_ failure: any Error, reportStop: Bool = false) -> any Error {
        let stop = stopOwnedChild
        stopOwnedChild = nil
        launchedProcessIdentifier = nil
        guard let stop else { return failure }
        guard faber_observe_guest_rollback_v1(true, stop()) else {
            return reportStop ? VerifiedGuestRollback(failure) : failure
        }
        return LiveRuntimeError.ioFailed("Mobile startup failed. Shutdown of the newly launched guest could not be verified. \(failure.localizedDescription)")
    }
}
