import Darwin
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import Foundation
import os

enum ScreenSharingCommand: Equatable, Sendable {
    case machine(
        String,
        Int?,
        sshTunnel: Bool,
        sshPort: Int?,
        proto: ScreenSharingProtocol,
        probeOnly: Bool,
        username: String?,
        json: Bool
    )
    case savedMachine(
        String,
        remotePortOverride: Int?,
        sshTunnel: Bool,
        sshPort: Int?,
        proto: ScreenSharingProtocol,
        probeOnly: Bool,
        username: String?,
        json: Bool
    )
    case guest(LivePlatform, String, session: String?, epoch: UInt64?, json: Bool)

    static func parse(_ args: [String]) throws -> CLICommand {
        if args.contains("--help") || args.contains("-h") || args.isEmpty {
            return .help(subcommand: "screen-sharing")
        }
        let usage = CLIError.usage(
            "Choose --host <host>, --machine <id-or-platform>, or --guest windows|linux --name <local-vm>."
        )
        var values: [String: String] = [:]
        var json = false
        var sshTunnel = false
        var probeOnly = false
        let valueFlags: Set<String> = [
            "--host", "--machine", "--port", "--remote-port", "--ssh-port",
            "--protocol", "--username", "--guest", "--name", "--session", "--epoch",
        ]
        var cursor = args.makeIterator()
        while let flag = cursor.next() {
            switch flag {
            case "--json":
                guard !json else { throw usage }
                json = true
            case "--ssh-tunnel":
                guard !sshTunnel else { throw usage }
                sshTunnel = true
            case "--probe":
                guard !probeOnly else { throw usage }
                probeOnly = true
            default:
                guard valueFlags.contains(flag), values[flag] == nil,
                      let value = cursor.next(), !value.isEmpty, !value.hasPrefix("-") else {
                    throw usage
                }
                values[flag] = value
            }
        }

        let proto: ScreenSharingProtocol
        if let rawProto = values["--protocol"] {
            guard let parsed = ScreenSharingProtocol(rawValue: rawProto.lowercased()) else {
                throw CLIError.usage("--protocol must be auto, vnc, or rdp.")
            }
            proto = parsed
        } else {
            proto = .auto
        }

        let parsedPort: Int? = try values["--port"].map { raw in
            guard let p = UInt16(raw), p > 0 else { throw usage }
            return Int(p)
        }
        let parsedRemotePort: Int? = try values["--remote-port"].map { raw in
            guard let p = UInt16(raw), p > 0 else { throw usage }
            return Int(p)
        }
        let parsedSSHPort: Int? = try values["--ssh-port"].map { raw in
            guard let p = UInt16(raw), p > 0 else { throw usage }
            return Int(p)
        }

        if let machine = values["--machine"] {
            guard values["--host"] == nil, values["--guest"] == nil, values["--name"] == nil,
                  values["--session"] == nil, values["--epoch"] == nil else {
                throw usage
            }
            return .screenSharing(.savedMachine(
                machine,
                remotePortOverride: parsedRemotePort ?? parsedPort,
                sshTunnel: sshTunnel,
                sshPort: parsedSSHPort,
                proto: proto,
                probeOnly: probeOnly,
                username: values["--username"],
                json: json
            ))
        }

        if let host = values["--host"] {
            guard values["--guest"] == nil, values["--name"] == nil,
                  values["--session"] == nil, values["--epoch"] == nil else {
                throw usage
            }
            return .screenSharing(.machine(
                host,
                parsedRemotePort ?? parsedPort,
                sshTunnel: sshTunnel,
                sshPort: parsedSSHPort,
                proto: proto,
                probeOnly: probeOnly,
                username: values["--username"],
                json: json
            ))
        }

        guard !sshTunnel, !probeOnly, parsedPort == nil, parsedRemotePort == nil, parsedSSHPort == nil,
              values["--protocol"] == nil, values["--username"] == nil,
              let name = values["--name"],
              let guest = values["--guest"], let platform = LivePlatform(rawValue: guest),
              platform == .windows || platform == .linux else {
            throw usage
        }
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
        case .savedMachine(let identifier, let portOverride, let sshTunnel, let sshPort, let proto, let probeOnly, let username, let json):
            let resolved = try ScreenSharingMachineResolver.resolve(identifier: identifier)
            if resolved.kind == .localVM {
                let cmd = "faber screen-sharing --guest \(resolved.platform.rawValue) --name \(resolved.vmName ?? resolved.id)"
                if json {
                    return Self.jsonOutput([
                        "ok": .bool(false),
                        "machineId": .string(resolved.id),
                        "kind": .string(resolved.kind.rawValue),
                        "platform": .string(resolved.platform.rawValue),
                        "status": .string("local_vm"),
                        "vncPort": .integer(Int64(resolved.vncPort)),
                        "rdpPort": .integer(Int64(resolved.rdpPort)),
                        "remediation": .string("Use '\(cmd)' for local QEMU guests."),
                    ], exitCode: 3)
                }
                return CLIOutput(
                    stdout: "",
                    stderr: "Machine '\(resolved.id)' is a local VM. Use '\(cmd)' instead.\n",
                    exitCode: 3
                )
            }
            guard let host = resolved.host, !host.isEmpty else {
                throw CLIError.usage("Machine '\(resolved.id)' has no configured host in ~/.faber/machines.json.")
            }
            return try Self.executeRemote(
                host: host,
                machineId: resolved.id,
                kind: resolved.kind.rawValue,
                platform: resolved.platform,
                vncPort: portOverride ?? resolved.vncPort,
                rdpPort: (proto == .rdp ? portOverride : nil) ?? resolved.rdpPort,
                sshTunnel: sshTunnel,
                sshPort: sshPort,
                proto: proto,
                probeOnly: probeOnly,
                username: username,
                json: json
            )

        case .machine(let host, let explicitPort, let sshTunnel, let sshPort, let proto, let probeOnly, let username, let json):
            let vncPort = (proto == .rdp ? nil : explicitPort) ?? ScreenSharingMachineResolver.defaultVNCPort
            let rdpPort = (proto == .rdp ? explicitPort : nil) ?? ScreenSharingMachineResolver.defaultRDPPort
            return try Self.executeRemote(
                host: host,
                machineId: nil,
                kind: nil,
                platform: nil,
                vncPort: vncPort,
                rdpPort: rdpPort,
                sshTunnel: sshTunnel,
                sshPort: sshPort,
                proto: proto,
                probeOnly: probeOnly,
                username: username,
                json: json
            )

        case .guest(let platform, let name, let session, let epoch, let json):
            return try Self.runGuest(platform: platform, name: name, session: session, epoch: epoch, json: json)
        }
    }

    static func executeRemote(
        host: String,
        machineId: String?,
        kind: String?,
        platform: LivePlatform?,
        vncPort: Int,
        rdpPort: Int,
        sshTunnel: Bool,
        sshPort: Int?,
        proto: ScreenSharingProtocol,
        probeOnly: Bool,
        username: String?,
        json: Bool,
        findRDPApp: () -> URL? = { ScreenSharing.findRDPApp() },
        openTunnel: (_ host: String, _ remotePort: Int, _ sshPort: Int?, _ startupTimeout: TimeInterval) throws -> SSHPortTunnelLease = { host, remotePort, sshPort, timeout in
            try SSHPortTunnelLease.open(host: host, remotePort: remotePort, sshPort: sshPort, startupTimeout: timeout)
        },
        probeRDP: (_ host: String, _ port: Int, _ timeoutSeconds: TimeInterval) -> Bool = { host, port, timeout in
            ScreenSharingPreflight.probeRDPOverTCP(host: host, port: port, timeoutSeconds: timeout)
        },
        launchRDP: (_ host: String, _ port: Int, _ username: String?, _ rdpAppURL: URL) throws -> URL = { host, port, username, rdpAppURL in
            try ScreenSharing.openRDP(host: host, port: port, username: username, rdpAppURL: rdpAppURL)
        }
    ) throws -> CLIOutput {
        // Validate host before any probe/error formatting so embedded credentials never echo back.
        let safeHost: String
        if sshTunnel {
            guard let spec = try? SSHConnectionSpec.parse(host, explicitPort: sshPort) else {
                throw CLIError.usage("Enter a valid SSH host alias or user@host without flags, passwords, or URL schemes.")
            }
            safeHost = spec.canonicalHostString
        } else {
            guard let canonical = RealMachineRFBEndpoint.canonicalHost(host) else {
                throw CLIError.usage("Enter a computer name or IP address and port 1–65535. Omit credentials and URL schemes.")
            }
            safeHost = canonical
        }
        // Explicit RDP flow (Microsoft Windows App)
        if proto == .rdp {
            let rdpApp = findRDPApp()
            if probeOnly {
                var rdpOpen = false
                var detail: String?
                if sshTunnel {
                    do {
                        let lease = try openTunnel(safeHost, rdpPort, sshPort, 10.0)
                        defer { lease.close() }
                        rdpOpen = probeRDP(lease.localHost, lease.localPort, 2.0)
                    } catch {
                        detail = error.localizedDescription
                    }
                } else {
                    rdpOpen = probeRDP(safeHost, rdpPort, 2.5)
                }
                let ok = rdpOpen && rdpApp != nil
                var payload: [String: JSONValue] = [
                    "ok": .bool(ok),
                    "protocol": .string("rdp"),
                    "host": .string(safeHost),
                    "rdpPort": .integer(Int64(rdpPort)),
                    "rdpPortOpen": .bool(rdpOpen),
                    "rdpAppInstalled": .bool(rdpApp != nil),
                    "viaSSHTunnel": .bool(sshTunnel),
                ]
                if let machineId { payload["machineId"] = .string(machineId) }
                if let kind { payload["kind"] = .string(kind) }
                if let platform { payload["platform"] = .string(platform.rawValue) }
                if let rdpApp { payload["rdpAppPath"] = .string(rdpApp.path) }
                if let detail { payload["error"] = .string(detail) }
                if !rdpOpen {
                    payload["summary"] = .string("No RDP server answered on \(safeHost):\(rdpPort)\(sshTunnel ? " via SSH tunnel" : "").")
                } else if rdpApp == nil {
                    payload["remediation"] = .string("Install Microsoft 'Windows App' from the Mac App Store to connect over RDP.")
                } else {
                    payload["summary"] = .string("RDP server \(safeHost):\(rdpPort) is reachable (\(rdpApp?.lastPathComponent ?? "Windows App") ready).")
                }
                if json {
                    return jsonOutput(payload, exitCode: ok ? 0 : 3)
                }
                let text = ok
                    ? "RDP ready at \(safeHost):\(rdpPort) via \(rdpApp?.lastPathComponent ?? "Windows App").\n"
                    : (payload["summary"].flatMap { if case .string(let s) = $0 { return s }; return nil }
                        ?? payload["remediation"].flatMap { if case .string(let s) = $0 { return s }; return nil }
                        ?? "RDP unavailable.") + "\n"
                return CLIOutput(stdout: ok ? text : "", stderr: ok ? "" : text, exitCode: ok ? 0 : 3)
            }

            guard let rdpApp else {
                let msg = "Install Microsoft 'Windows App' from the Mac App Store to connect over RDP."
                if json {
                    return jsonOutput([
                        "ok": .bool(false),
                        "protocol": .string("rdp"),
                        "host": .string(safeHost),
                        "rdpPort": .integer(Int64(rdpPort)),
                        "error": .string(msg),
                    ], exitCode: 3)
                }
                throw CLIError.usage(msg)
            }
            if sshTunnel {
                let lease = try openTunnel(safeHost, rdpPort, sshPort, 10.0)
                defer { lease.close() }
                _ = try launchRDP("127.0.0.1", lease.localPort, username, rdpApp)
                var announced: [String: JSONValue] = [
                    "ok": .bool(true),
                    "status": .string("tunnelActive"),
                    "protocol": .string("rdp"),
                    "localHost": .string(lease.localHost),
                    "localPort": .integer(Int64(lease.localPort)),
                    "remoteHost": .string(safeHost),
                    "remotePort": .integer(Int64(rdpPort)),
                ]
                if let machineId { announced["machineId"] = .string(machineId) }
                if json {
                    emitLine(announced)
                } else {
                    emitText("Opened Windows App via SSH tunnel \(lease.displayAddress) -> \(safeHost):\(rdpPort). Press Return to close tunnel.\n")
                }
                waitForDisconnect { lease.isActive }
                return json
                    ? jsonOutput(["ok": .bool(true), "status": .string("tunnelClosed"), "protocol": .string("rdp")], exitCode: 0)
                    : CLIOutput(stdout: "SSH RDP tunnel closed.\n", stderr: "", exitCode: 0)
            } else {
                _ = try launchRDP(safeHost, rdpPort, username, rdpApp)
                var result: [String: JSONValue] = [
                    "ok": .bool(true),
                    "status": .string("launched"),
                    "protocol": .string("rdp"),
                    "host": .string(safeHost),
                    "rdpPort": .integer(Int64(rdpPort)),
                ]
                if let machineId { result["machineId"] = .string(machineId) }
                return json
                    ? jsonOutput(result, exitCode: 0)
                    : CLIOutput(stdout: "Opened Microsoft Windows App (RDP).\n", stderr: "", exitCode: 0)
            }
        }

        // VNC or Auto mode
        let rdpApp = findRDPApp()
        var vncLease: SSHPortTunnelLease?
        var rdpLease: SSHPortTunnelLease?
        defer {
            vncLease?.close()
            rdpLease?.close()
        }

        let probeHost: String
        let probePort: Int
        if sshTunnel {
            let lease = try openTunnel(safeHost, vncPort, sshPort, 10.0)
            vncLease = lease
            probeHost = lease.localHost
            probePort = lease.localPort
        } else {
            probeHost = safeHost
            probePort = vncPort
        }

        let checkRDP = (proto == .auto || platform == .windows || platform == .linux || platform == nil)
        let report: ScreenSharingPreflightReport
        if sshTunnel && checkRDP {
            report = withoutActuallyEscaping(openTunnel) { escOpen in
                withoutActuallyEscaping(probeRDP) { escProbe in
                    ScreenSharingPreflight.probe(
                        host: probeHost,
                        port: probePort,
                        displayHost: safeHost,
                        displayPort: vncPort,
                        platform: platform,
                        viaSSHTunnel: true,
                        checkRDP: true,
                        rdpPort: rdpPort,
                        rdpProbe: {
                            if let candidate = try? escOpen(safeHost, rdpPort, sshPort, 4.0) {
                                if escProbe(candidate.localHost, candidate.localPort, 2.0) {
                                    rdpLease = candidate
                                    return true
                                }
                                candidate.close()
                            }
                            return false
                        }
                    )
                }
            }
        } else {
            report = ScreenSharingPreflight.probe(
                host: probeHost,
                port: probePort,
                displayHost: safeHost,
                displayPort: vncPort,
                platform: platform,
                viaSSHTunnel: sshTunnel,
                checkRDP: checkRDP,
                rdpPort: rdpPort,
                rdpProbe: nil
            )
        }

        if probeOnly {
            let rdpViewerMissing = report.status == .rdpOnly && rdpApp == nil
            let probeOK: Bool
            if proto == .vnc {
                probeOK = report.canOpenScreenSharing
            } else {
                probeOK = report.canOpenScreenSharing || (report.status == .rdpOnly && rdpApp != nil)
            }
            let preflightJSON = (try? JSONValue(encoding: report)) ?? .object([:])
            var payload: [String: JSONValue] = [
                "ok": .bool(probeOK),
                "host": .string(safeHost),
                "vncPort": .integer(Int64(vncPort)),
                "rdpPort": .integer(Int64(rdpPort)),
                "viaSSHTunnel": .bool(sshTunnel),
                "rdpAppInstalled": .bool(rdpApp != nil),
                "preflight": preflightJSON,
            ]
            if let machineId { payload["machineId"] = .string(machineId) }
            if let kind { payload["kind"] = .string(kind) }
            if let platform { payload["platform"] = .string(platform.rawValue) }
            if let preferred = report.preferredProtocol {
                payload["preferredProtocol"] = .string(preferred.rawValue)
            }
            let missingAppRemediation = "Install Microsoft 'Windows App' from the Mac App Store to connect over RDP."
            if rdpViewerMissing {
                payload["remediation"] = .string(missingAppRemediation)
            }
            if json {
                return jsonOutput(payload, exitCode: probeOK ? 0 : 3)
            }
            var lines = [report.summary]
            if rdpViewerMissing {
                lines.append(missingAppRemediation)
            } else if let remediation = report.remediation {
                lines.append(remediation)
            }
            let joined = lines.joined(separator: "\n") + "\n"
            return CLIOutput(stdout: probeOK ? joined : "", stderr: probeOK ? "" : joined, exitCode: probeOK ? 0 : 3)
        }

        // Auto fallback to RDP when VNC is absent and RDP :3389 is open.
        if proto == .auto, report.status == .rdpOnly {
            vncLease?.close()
            vncLease = nil
            guard let rdpApp else {
                throw ScreenSharingPreflightError.rejected(report)
            }
            if sshTunnel {
                let lease: SSHPortTunnelLease
                if let reused = rdpLease, reused.isActive {
                    lease = reused
                } else {
                    rdpLease?.close()
                    let opened = try openTunnel(safeHost, rdpPort, sshPort, 10.0)
                    rdpLease = opened
                    lease = opened
                }
                _ = try launchRDP("127.0.0.1", lease.localPort, username, rdpApp)
                if json {
                    emitLine([
                        "ok": .bool(true),
                        "status": .string("tunnelActive"),
                        "protocol": .string("rdp"),
                        "autoSelected": .bool(true),
                        "localHost": .string(lease.localHost),
                        "localPort": .integer(Int64(lease.localPort)),
                        "remoteHost": .string(safeHost),
                        "remotePort": .integer(Int64(rdpPort)),
                    ])
                } else {
                    emitText("No VNC on :\(vncPort); detected RDP on :\(rdpPort). Opened Windows App via SSH tunnel \(lease.displayAddress). Press Return to disconnect.\n")
                }
                waitForDisconnect { lease.isActive }
                return json
                    ? jsonOutput(["ok": .bool(true), "status": .string("tunnelClosed"), "protocol": .string("rdp")], exitCode: 0)
                    : CLIOutput(stdout: "SSH RDP tunnel closed.\n", stderr: "", exitCode: 0)
            }
            _ = try launchRDP(safeHost, rdpPort, username, rdpApp)
            var result: [String: JSONValue] = [
                "ok": .bool(true),
                "status": .string("launched"),
                "protocol": .string("rdp"),
                "autoSelected": .bool(true),
                "host": .string(safeHost),
                "rdpPort": .integer(Int64(rdpPort)),
            ]
            if let machineId { result["machineId"] = .string(machineId) }
            return json
                ? jsonOutput(result, exitCode: 0)
                : CLIOutput(stdout: "No VNC on :\(vncPort); detected RDP on :\(rdpPort). Opened Microsoft Windows App.\n", stderr: "", exitCode: 0)
        }

        // Release any speculative RDP probe tunnel before continuing on VNC or throwing.
        rdpLease?.close()
        rdpLease = nil

        guard report.canOpenScreenSharing else {
            throw ScreenSharingPreflightError.rejected(report)
        }

        try ScreenSharing.openMachine(
            host: probeHost,
            port: probePort,
            platform: platform,
            viaSSHTunnel: sshTunnel,
            preflight: false
        )

        if let vncLease {
            if json {
                emitLine([
                    "ok": .bool(true),
                    "status": .string("tunnelActive"),
                    "protocol": .string("vnc"),
                    "localHost": .string(vncLease.localHost),
                    "localPort": .integer(Int64(vncLease.localPort)),
                    "remoteHost": .string(safeHost),
                    "remotePort": .integer(Int64(vncPort)),
                ])
            } else {
                emitText("Opened Screen Sharing via SSH tunnel \(vncLease.displayAddress) -> \(safeHost):\(vncPort). Press Return to disconnect.\n")
            }
            waitForDisconnect { vncLease.isActive }
            return json
                ? jsonOutput(["ok": .bool(true), "status": .string("tunnelClosed"), "protocol": .string("vnc")], exitCode: 0)
                : CLIOutput(stdout: "SSH VNC tunnel closed.\n", stderr: "", exitCode: 0)
        }

        var result: [String: JSONValue] = [
            "ok": .bool(true),
            "status": .string("launched"),
            "protocol": .string("vnc"),
            "host": .string(safeHost),
            "vncPort": .integer(Int64(vncPort)),
        ]
        if let machineId { result["machineId"] = .string(machineId) }
        return json
            ? jsonOutput(result, exitCode: 0)
            : CLIOutput(stdout: "Opened Screen Sharing.\n", stderr: "", exitCode: 0)
    }

    private static func runGuest(platform: LivePlatform, name: String, session: String?, epoch: UInt64?, json: Bool) throws -> CLIOutput {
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
        waitForDisconnect(fd: fd, isActive: { lease.isActive }) {
            if ContinuousClock.now >= hideAfter { hideCode() }
        }
        hideCode()
        guard lease.authenticated else {
            throw CLIError.usage("Screen Sharing ended before QEMU confirmed authentication.")
        }
        return CLIOutput(stdout: json ? #"{"ok":true,"status":"leaseClosed","authenticated":true}"# + "\n" : "Screen sharing ended.\n",
                         stderr: "", exitCode: 0)
    }

    private static func waitForDisconnect(
        fd explicitFD: Int32? = nil,
        isActive: () -> Bool,
        onTick: (() -> Void)? = nil
    ) {
        var ownedTTY: Int32 = -1
        let watchFD: Int32
        if let explicitFD {
            watchFD = explicitFD
        } else {
            let tty = open("/dev/tty", O_RDONLY | O_CLOEXEC | O_NOCTTY)
            if tty >= 0, isatty(tty) == 1, tcgetpgrp(tty) == getpgrp() {
                ownedTTY = tty
                watchFD = tty
            } else {
                if tty >= 0 { Darwin.close(tty) }
                watchFD = STDIN_FILENO
            }
        }
        defer {
            if ownedTTY >= 0 { Darwin.close(ownedTTY) }
        }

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
        let input = DispatchSource.makeReadSource(fileDescriptor: watchFD, queue: .global())
        input.setEventHandler { ready.signal() }
        input.setCancelHandler { cancelled.signal() }
        input.activate()
        defer { input.cancel(); cancelled.wait() }
        while isActive() {
            onTick?()
            if ready.wait(timeout: .now() + .milliseconds(250)) == .timedOut { continue }
            if interrupted.withLock({ $0 }) { break }
            _ = readSingleChunk(fd: watchFD)
            break
        }
    }

    private static func jsonOutput(_ fields: [String: JSONValue], exitCode: Int32) -> CLIOutput {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        let line = (try? enc.encode(JSONValue.object(fields))).map { String(decoding: $0, as: UTF8.self) + "\n" } ?? "{}\n"
        return CLIOutput(stdout: line, stderr: "", exitCode: exitCode)
    }

    private static func emitLine(_ fields: [String: JSONValue]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(JSONValue.object(fields)) {
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        }
    }

    private static func emitText(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }
}
