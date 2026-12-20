import Darwin
import FaberDaemonCore
import FaberRuntime
import Foundation
import os

enum ScreenSharingCommand: Equatable, Sendable {
    case machine(String, Int, json: Bool)
    case guest(LivePlatform, String, session: String?, epoch: UInt64?, json: Bool)

    static func parse(_ args: [String]) throws -> CLICommand {
        if args.contains("--help") || args.contains("-h") || args.isEmpty {
            return .help(subcommand: "screen-sharing")
        }
        let usage = CLIError.usage("Choose --host with optional --port, or --guest windows|linux with --name.")
        var values: [String: String] = [:]
        var json = false
        var cursor = args.makeIterator()
        while let flag = cursor.next() {
            if flag == "--json", !json {
                json = true
                continue
            }
            guard ["--host", "--port", "--guest", "--name", "--session", "--epoch"].contains(flag), values[flag] == nil,
                  let value = cursor.next(), !value.isEmpty, !value.hasPrefix("-") else { throw usage }
            values[flag] = value
        }
        if let host = values["--host"], values["--guest"] == nil, values["--name"] == nil,
           values["--session"] == nil, values["--epoch"] == nil {
            guard let port = UInt16(values["--port"] ?? "5900"), port > 0 else { throw usage }
            return .screenSharing(.machine(host, Int(port), json: json))
        }
        guard values["--host"] == nil, values["--port"] == nil, let name = values["--name"],
              let guest = values["--guest"], let platform = LivePlatform(rawValue: guest),
              platform == .windows || platform == .linux else { throw usage }
        let epoch = values["--epoch"].flatMap(UInt64.init)
        if values["--epoch"] != nil, epoch == nil {
            throw CLIError.usage("--epoch requires an unsigned integer.")
        }
        guard (values["--epoch"] == nil && values["--session"] == nil) ||
              (epoch != nil && values["--session"] != nil) else {
            throw CLIError.usage("Supply --session and --epoch together for a running session.")
        }
        return .screenSharing(.guest(platform, name, session: values["--session"], epoch: epoch, json: json))
    }

    /// Reads at most one POSIX read(2) chunk without looping to fill the buffer.
    /// Avoids Darwin FileHandle.read(upToCount:) blocking until EOF or buffer fill on /dev/tty.
    static func readSingleChunk(fd: Int32) -> Int {
        var buffer = [UInt8](repeating: 0, count: 4096)
        return buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return 0 }
            return Darwin.read(fd, base, raw.count)
        }
    }

    func run() throws -> CLIOutput {
        switch self {
        case .machine(let host, let port, let json):
            try ScreenSharing.openMachine(host: host, port: port)
            return CLIOutput(stdout: json ? #"{"ok":true,"status":"launched"}"# + "\n" : "Opened Screen Sharing.\n",
                             stderr: "", exitCode: 0)
        case .guest(let platform, let name, let session, let epoch, let json):
            let fd = open("/dev/tty", O_RDWR | O_CLOEXEC | O_NOCTTY)
            guard fd >= 0 else { throw CLIError.usage("Guest sharing requires an interactive terminal.") }
            defer { Darwin.close(fd) }
            guard isatty(fd) == 1, tcgetpgrp(fd) == getpgrp() else {
                throw CLIError.usage("Run guest sharing in the foreground.")
            }
            let lease = try ScreenSharing.openGuest(platform: platform, name: name, sessionID: session, epoch: epoch)
            defer { lease.close() }
            let tty = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            try tty.write(contentsOf: Data("Enter this 60-second code in Screen Sharing. Return ends sharing.\n".utf8))
            var original = termios()
            guard tcgetattr(fd, &original) == 0 else { throw CLIError.usage("Cannot inspect terminal settings.") }
            var hidden = original
            hidden.c_lflag &= ~tcflag_t(ECHO | ECHONL)
            guard tcsetattr(fd, TCSANOW, &hidden) == 0 else { throw CLIError.usage("Cannot protect the sharing code.") }
            // Flush unread buffered input (e.g. accidentally pasted sharing code) before restoring ECHO.
            defer { _ = tcsetattr(fd, TCSAFLUSH, &original) }
            try tty.write(contentsOf: Data(lease.password.utf8))
            let hideAfter = ContinuousClock.now + .seconds(60)
            var visible = true
            func hideCode() {
                if visible {
                    try? tty.write(contentsOf: Data("\r\u{1b}[2K\n".utf8))
                    visible = false
                }
            }
            defer { hideCode() }
            // Darwin poll reports POLLNVAL on /dev/tty. Watch the descriptor
            // with Dispatch and keep it alive until cancellation completes.
            // Intercept SIGINT, SIGTERM, and SIGHUP so signals clear the one-time code,
            // flush/restore termios, and close the guest VNC lease.
            let ready = DispatchSemaphore(value: 0)
            let cancelled = DispatchSemaphore(value: 0)
            let interrupted = OSAllocatedUnfairLock(initialState: false)
            let trappedSignals: [Int32] = [SIGINT, SIGTERM, SIGHUP]
            let previousHandlers = trappedSignals.map { ($0, signal($0, SIG_IGN)) }
            defer {
                for (sig, prev) in previousHandlers {
                    _ = signal(sig, prev)
                }
            }
            var signalSources: [(DispatchSourceSignal, DispatchSemaphore)] = []
            for sig in trappedSignals {
                let done = DispatchSemaphore(value: 0)
                let src = DispatchSource.makeSignalSource(signal: sig, queue: .global())
                src.setEventHandler {
                    interrupted.withLock { $0 = true }
                    ready.signal()
                }
                src.setCancelHandler { done.signal() }
                src.activate()
                signalSources.append((src, done))
            }
            defer {
                for (src, done) in signalSources {
                    src.cancel()
                    done.wait()
                }
            }
            let input = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .global())
            input.setEventHandler { ready.signal() }
            input.setCancelHandler { cancelled.signal() }
            input.activate()
            defer { input.cancel(); cancelled.wait() }
            while lease.isActive {
                if ContinuousClock.now >= hideAfter { hideCode() }
                if ready.wait(timeout: .now() + .milliseconds(250)) == .timedOut { continue }
                if interrupted.withLock({ $0 }) {
                    hideCode()
                    break
                }
                _ = Self.readSingleChunk(fd: fd)
                hideCode()
                break
            }
            guard lease.authenticated else {
                throw CLIError.usage("Screen Sharing ended before QEMU confirmed authentication.")
            }
            return CLIOutput(stdout: json ? #"{"ok":true,"status":"leaseClosed","authenticated":true}"# + "\n" : "Screen sharing ended.\n",
                             stderr: "", exitCode: 0)
        }
    }
}
