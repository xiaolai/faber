#if !FABER_APP_STORE
import Darwin
import Foundation

enum DaemonLaunchAgent {
    static let label = "com.lixiaolai.faber.daemon"

    static func job(executable: String) -> [String: Any] {
        ["Label": label, "ProgramArguments": [executable], "ProcessType": "Interactive",
         "RunAtLoad": false, "Umask": 0o077, "ThrottleInterval": 1]
    }

    static func start() throws {
        let domain = "gui/\(geteuid())"
        let service = "\(domain)/\(label)"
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
        let directory = DaemonPaths.standard.directory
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
