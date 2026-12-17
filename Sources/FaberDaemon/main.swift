import Darwin
import Foundation
import FaberDaemonCore

#if !FABER_APP_STORE
// Use private modes even before a newly created file has been chmod'ed.
umask(0o077)
do {
    let args = CommandLine.arguments.dropFirst()
    let paths: DaemonPaths
    if args.isEmpty {
        if let home = ProcessInfo.processInfo.environment["FABER_HOME"], home.hasPrefix("/") {
            paths = DaemonPaths(rootURL: URL(fileURLWithPath: home, isDirectory: true))
        } else { paths = .standard }
    } else if args.count == 2, args.first == "--root", let path = args.last, path.hasPrefix("/") {
        paths = DaemonPaths(rootURL: URL(fileURLWithPath: path, isDirectory: true))
    } else {
        FileHandle.standardError.write(Data("Usage: faberd [--root /absolute/path]\n".utf8))
        exit(args.first == "--help" ? 0 : 2)
    }
    // The CLI, runtime adapters and doctor must consult the same mobile installation.
    setenv("FABER_HOME", paths.rootURL.path, 1)
    let daemon = try FaberDaemonService(paths: paths)
    let signals = [SIGTERM, SIGINT].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler {
            daemon.stop()
            exit(0)
        }
        source.resume()
        return source
    }
    try daemon.start()
    withExtendedLifetime(signals) { dispatchMain() }
} catch {
    FileHandle.standardError.write(Data("faberd: \(error.localizedDescription)\n".utf8))
    exit(3)
}
#else
FileHandle.standardError.write(Data("faberd is unavailable in App Store builds.\n".utf8))
exit(3)
#endif
