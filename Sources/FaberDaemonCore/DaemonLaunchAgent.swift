#if !FABER_APP_STORE
import Darwin
import Foundation

enum DaemonLaunchAgent {
    static let label = "review.faber.daemon"
    static let legacyLabels = ["com.lixiaolai.faber.daemon"]

    static func job(executable: String) -> [String: Any] {
        ["Label": label, "ProgramArguments": [executable], "ProcessType": "Interactive",
         "RunAtLoad": false, "Umask": 0o077, "ThrottleInterval": 1]
    }

    /// One-time cleanup of legacy LaunchAgent labels/plists so migrated machines
    /// never run duplicate daemons alongside `review.faber.daemon`.
    static func cleanupLegacyAgents(
        domain: String = "gui/\(geteuid())",
        daemonDirectory: URL = DaemonPaths.standard.directory,
        userLaunchAgentsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents", isDirectory: true),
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
        var candidates = [URL]()
        if let binary = Bundle.main.executableURL {
            let directory = binary.deletingLastPathComponent()
            candidates.append(directory.appendingPathComponent("faberd"))
            candidates.append(directory.deletingLastPathComponent().appendingPathComponent("Helpers/faberd"))
        }
        candidates.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/faberd"))
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
        else { throw POSIXError(.ENOENT) }

        // A job bootstrapped from this private directory lasts for the login
        // session. It does not modify the user's login items or run at login.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let plist = directory.appendingPathComponent(label + ".plist")
        let data = try PropertyListSerialization.data(fromPropertyList: job(executable: executable.path),
                                                       format: .xml, options: 0)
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
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
#endif
