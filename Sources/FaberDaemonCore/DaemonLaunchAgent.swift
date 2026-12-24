import Darwin
import FaberProtocol
import Foundation

enum DaemonLaunchAgent {
    static var label: String { FaberRuntimeProfile.current.daemonLabel }
    static var legacyLabels: [String] { FaberRuntimeProfile.current.legacyDaemonLabels }

    static func job(
        executable: String,
        logsDirectoryPath: String = FaberErrorLog.defaultLogsDirectory.path
    ) -> [String: Any] {
        let base = logsDirectoryPath.hasSuffix("/") ? String(logsDirectoryPath.dropLast()) : logsDirectoryPath
        var plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "ProcessType": "Interactive",
            "RunAtLoad": false,
            "Umask": 0o077,
            "ThrottleInterval": 1,
            "StandardOutPath": "\(base)/\(FaberErrorLog.daemonStdoutFileName)",
            "StandardErrorPath": "\(base)/\(FaberErrorLog.daemonStderrFileName)",
        ]
        if FaberRuntimeProfile.current.isDev {
            plist["EnvironmentVariables"] = ["FABER_PROFILE": FaberRuntimeProfile.Kind.dev.rawValue]
        }
        return plist
    }

    static func job(
        executable: String,
        logsDirectory: URL
    ) -> [String: Any] {
        job(executable: executable, logsDirectoryPath: logsDirectory.standardizedFileURL.path)
    }

    /// One-time cleanup of legacy LaunchAgent labels/plists so migrated machines
    /// never run duplicate daemons alongside `review.faber.daemon`.
    static func cleanupLegacyAgents(
        domain: String = "gui/\(geteuid())",
        daemonDirectory: URL = DaemonPaths.standard.directory,
        userLaunchAgentsDirectory: URL = FaberEnvironment.userLaunchAgentsDirectory,
        runLaunchctl: ([String]) throws -> Bool = launchctl
    ) {
        let fm = FileManager.default
        for legacyLabel in legacyLabels {
            let legacyService = "\(domain)/\(legacyLabel)"
            _ = try? runLaunchctl(["bootout", legacyService])
            for dir in [daemonDirectory, userLaunchAgentsDirectory] {
                let legacyPlist = dir.appendingPathComponent(legacyLabel + ".plist")
                if fm.fileExists(atPath: legacyPlist.path) {
                    try? fm.removeItem(at: legacyPlist)
                }
            }
        }
    }

    static func start() throws {
        let domain = "gui/\(geteuid())"
        let service = "\(domain)/\(label)"
        let directory = DaemonPaths.standard.directory
        cleanupLegacyAgents(domain: domain, daemonDirectory: directory)
        if try launchctl(["kickstart", service]) { return }
        let daemonName = FaberRuntimeProfile.current.daemonName
        var candidates = [URL]()
        if let binary = Bundle.main.executableURL {
            let directory = binary.deletingLastPathComponent()
            candidates.append(directory.appendingPathComponent(daemonName))
            candidates.append(directory.deletingLastPathComponent().appendingPathComponent("Helpers/\(daemonName)"))
        }
        candidates.append(FaberEnvironment.userLocalBinDirectory.appendingPathComponent(daemonName))
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else { throw POSIXError(.ENOENT) }

        // A job bootstrapped from this private directory lasts for the login
        // session. It does not modify the user's login items or run at login.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let logsDirectory = try FaberErrorLog.ensureLogsDirectory()
        let plist = directory.appendingPathComponent(label + ".plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: job(executable: executable.path, logsDirectory: logsDirectory),
            format: .xml, options: 0
        )
        try data.write(to: plist, options: .atomic)
        // A simultaneous client may have bootstrapped first. Never use -k,
        // which could kill a healthy daemon with in-flight actions.
        _ = try launchctl(["bootstrap", domain, plist.path])
        guard try launchctl(["kickstart", service]) else { throw POSIXError(.ECONNREFUSED) }
    }

    private static func launchctl(_ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let stderrTail = BoundedStderrTail(maxBytes: 1024)
        process.standardError = stderrTail.pipe
        do {
            try process.run()
        } catch {
            stderrTail.cancelBeforeStart()
            throw error
        }
        stderrTail.startDraining()
        process.waitUntilExit()
        if process.terminationStatus != 0, let tail = stderrTail.finishRedacted() {
            FaberErrorLog.log(
                level: .warn,
                source: .daemon,
                component: "daemon.launchctl",
                errorCode: "LAUNCHCTL_EXIT_\(process.terminationStatus)",
                message: "launchctl \(arguments.first ?? "") exited \(process.terminationStatus): \(tail)"
            )
        } else {
            _ = stderrTail.finishRedacted(waitTimeout: .milliseconds(50))
        }
        return process.terminationStatus == 0
    }
}
