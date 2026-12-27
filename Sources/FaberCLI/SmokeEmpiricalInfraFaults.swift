import Darwin
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

/// Empirical real-transport/runtime infrastructure fault injections (5/5 MUST classify `.inconclusive`
/// directly via the production `WorkbenchSmoke.classifyInfraErrorCode` + `classifyVerdict` path).
extension SmokeFaultMatrix {
    private static func classifySmokeFailure(
        method: String,
        sessionStarted: Bool,
        errorCode: String?,
        detail: String
    ) -> SmokeVerdict {
        var steps: [WorkbenchSmoke.Step] = []
        if sessionStarted {
            steps.append(WorkbenchSmoke.Step(
                method: "session.start",
                routeId: nil,
                ok: true,
                detail: "session active",
                nextAction: nil
            ))
        }
        steps.append(WorkbenchSmoke.Step(
            method: method,
            routeId: nil,
            ok: false,
            detail: detail,
            nextAction: nil,
            errorCode: errorCode
        ))
        return WorkbenchSmoke.classifyVerdict(traceOK: false, scope: .fullParity, steps: steps)
    }

    static func empInc01OfflineDaemonMissingSocket() -> EmpiricalCaseResult {
        // Keep Unix sun_path short (<104 bytes on macOS) so connect() returns ENOENT, never ENAMETOOLONG.
        // Never create or remove this path to avoid colliding with unrelated /tmp contents.
        let dir = URL(fileURLWithPath: "/tmp/fo-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let missingRoot = dir.appendingPathComponent("d", isDirectory: true)
        let client = FaberDaemonClient(paths: DaemonPaths(rootURL: missingRoot), timeout: 1)
        do {
            _ = try client.call("daemon.health", params: .object([:]), autoLaunch: false, timeout: 1)
            let observed = WorkbenchSmoke.classifyVerdict(
                traceOK: true,
                scope: .fullParity,
                steps: [WorkbenchSmoke.Step(method: "daemon.health", routeId: nil, ok: true, detail: "unexpected reply", nextAction: nil)]
            )
            return empiricalResult(
                index: 6,
                id: "emp_inc_01_offline_daemon_missing_socket",
                name: "Injected offline daemon / missing Unix control socket",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "FaberDaemonClient.call+WorkbenchSmoke.classifyVerdict",
                errorCode: "MISSING_SOCKET_IGNORED",
                detail: "unexpected success against nonexistent control socket"
            )
        } catch {
            let infraCode = WorkbenchSmoke.classifyInfraErrorCode(error)
            let observed = classifySmokeFailure(
                method: "daemon.health",
                sessionStarted: false,
                errorCode: infraCode ?? "UNEXPECTED_DAEMON_ERROR",
                detail: error.localizedDescription
            )
            let posixRaw = (error as? POSIXError)?.code.rawValue
            return empiricalResult(
                index: 6,
                id: "emp_inc_01_offline_daemon_missing_socket",
                name: "Injected offline daemon / missing Unix control socket",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "FaberDaemonClient.call+WorkbenchSmoke.classifyVerdict",
                errorCode: infraCode ?? "UNEXPECTED_DAEMON_ERROR",
                detail: "posix=\(posixRaw.map(String.init) ?? "none") infraCode=\(infraCode ?? "nil") smokeVerdict=\(observed.rawValue)"
            )
        }
    }

    static func empInc02MissingToolchainBinary() -> EmpiricalCaseResult {
        let missingBin = "faber-missing-toolchain-\(UUID().uuidString.prefix(8))"
        do {
            let output = try ProcessCommandExecutor().execute(
                RuntimeCommandSpec(executable: missingBin, arguments: ["--version"], timeout: 2)
            )
            if output.exitCode == 0 {
                let observed = WorkbenchSmoke.classifyVerdict(
                    traceOK: true,
                    scope: .fullParity,
                    steps: [WorkbenchSmoke.Step(method: "toolchain.probe", routeId: nil, ok: true, detail: "unexpected exit 0", nextAction: nil)]
                )
                return empiricalResult(
                    index: 7,
                    id: "emp_inc_02_missing_toolchain_binary",
                    name: "Injected missing toolchain binary (ENOENT / exit 127)",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "ProcessCommandExecutor.execute+WorkbenchSmoke.classifyVerdict",
                    errorCode: "EXIT_0",
                    detail: "unexpected exitCode=0 for missing binary"
                )
            }
            let infraCode = WorkbenchSmoke.classifyToolchainErrorCode(
                exitCode: output.exitCode,
                stderr: output.stderrString
            )
            let observed = classifySmokeFailure(
                method: "toolchain.probe",
                sessionStarted: true,
                errorCode: infraCode ?? "EXIT_\(output.exitCode)",
                detail: output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            return empiricalResult(
                index: 7,
                id: "emp_inc_02_missing_toolchain_binary",
                name: "Injected missing toolchain binary (ENOENT / exit 127)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "ProcessCommandExecutor.execute+WorkbenchSmoke.classifyVerdict",
                errorCode: infraCode ?? "EXIT_\(output.exitCode)",
                detail: "exitCode=\(output.exitCode) infraCode=\(infraCode ?? "nil") smokeVerdict=\(observed.rawValue) stderr=\(output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))"
            )
        } catch {
            let infraCode = WorkbenchSmoke.classifyInfraErrorCode(error)
            let observed = classifySmokeFailure(
                method: "toolchain.probe",
                sessionStarted: true,
                errorCode: infraCode ?? "RUNNER_THREW",
                detail: error.localizedDescription
            )
            return empiricalResult(
                index: 7,
                id: "emp_inc_02_missing_toolchain_binary",
                name: "Injected missing toolchain binary (ENOENT / exit 127)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "ProcessCommandExecutor.execute+WorkbenchSmoke.classifyVerdict",
                errorCode: infraCode ?? "RUNNER_THREW",
                detail: error.localizedDescription
            )
        }
    }

    static func empInc03RPCTransportTimeout() -> EmpiricalCaseResult {
        let tempDir = URL(fileURLWithPath: "/tmp/ft-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }
            let sockURL = tempDir.appendingPathComponent("c.sock")
            let mediaURL = tempDir.appendingPathComponent("m.sock")
            let listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard listenFD >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = Array(sockURL.path.utf8)
            guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
                Darwin.close(listenFD)
                throw POSIXError(.ENAMETOOLONG)
            }
            withUnsafeMutableBytes(of: &addr.sun_path) { buf in
                buf.copyBytes(from: pathBytes)
                buf[pathBytes.count] = 0
            }
            let bindRC = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bindRC == 0, Darwin.listen(listenFD, 1) == 0 else {
                let bindErr = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
                Darwin.close(listenFD)
                throw bindErr
            }

            let release = DispatchSemaphore(value: 0)
            let serverDone = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                defer { serverDone.signal() }
                var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
                guard Darwin.poll(&pfd, 1, 2_000) > 0, (pfd.revents & Int16(POLLIN)) != 0 else {
                    return
                }
                let connFD = Darwin.accept(listenFD, nil, nil)
                if connFD >= 0 {
                    _ = release.wait(timeout: .now() + 5)
                    Darwin.close(connFD)
                }
            }
            defer {
                release.signal()
                _ = serverDone.wait(timeout: .now() + 3)
                Darwin.close(listenFD)
            }

            let paths = DaemonPaths(controlURL: sockURL, mediaURL: mediaURL, rootURL: tempDir)
            let client = FaberDaemonClient(paths: paths, timeout: 0.25)
            do {
                _ = try client.call("inspect", params: .object([:]), autoLaunch: false, timeout: 0.25)
                let observed = WorkbenchSmoke.classifyVerdict(
                    traceOK: true,
                    scope: .fullParity,
                    steps: [WorkbenchSmoke.Step(method: "inspect", routeId: nil, ok: true, detail: "unexpected reply", nextAction: nil)]
                )
                return empiricalResult(
                    index: 8,
                    id: "emp_inc_03_rpc_transport_timeout",
                    name: "Injected RPC / Unix socket transport timeout",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonClient.call+WorkbenchSmoke.classifyVerdict",
                    errorCode: "TIMEOUT_MISSED",
                    detail: "unexpected reply from stalled Unix socket listener"
                )
            } catch {
                let infraCode = WorkbenchSmoke.classifyInfraErrorCode(error)
                let observed = classifySmokeFailure(
                    method: "inspect",
                    sessionStarted: true,
                    errorCode: infraCode ?? "UNEXPECTED_TIMEOUT_ERROR",
                    detail: error.localizedDescription
                )
                let posixRaw = (error as? POSIXError)?.code.rawValue
                return empiricalResult(
                    index: 8,
                    id: "emp_inc_03_rpc_transport_timeout",
                    name: "Injected RPC / Unix socket transport timeout",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonClient.call+WorkbenchSmoke.classifyVerdict",
                    errorCode: infraCode ?? "UNEXPECTED_TIMEOUT_ERROR",
                    detail: "posix=\(posixRaw.map(String.init) ?? "none") infraCode=\(infraCode ?? "nil") timeoutSec=0.25 smokeVerdict=\(observed.rawValue)"
                )
            }
        } catch {
            let observed = classifySmokeFailure(
                method: "inspect",
                sessionStarted: true,
                errorCode: "SOCKET_SETUP_ERROR",
                detail: error.localizedDescription
            )
            return empiricalResult(
                index: 8,
                id: "emp_inc_03_rpc_transport_timeout",
                name: "Injected RPC / Unix socket transport timeout",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "FaberDaemonClient.call+WorkbenchSmoke.classifyVerdict",
                errorCode: "SOCKET_SETUP_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empInc04StaleRefEpochMismatch() -> EmpiricalCaseResult {
        let tempDir = URL(fileURLWithPath: "/tmp/fe-\(UUID().uuidString.prefix(8))", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tempDir) }

            let paths = DaemonPaths(rootURL: tempDir.appendingPathComponent("d", isDirectory: true))
            let service = try FaberDaemonService.makeInMemoryParityService(paths: paths)
            try service.start()
            defer { service.stop() }

            let client = FaberDaemonClient(paths: paths, timeout: 15)
            let started = try client.call("session.start", params: .object([
                "targetId": .string("web"),
                "platform": .string("web"),
                "baseURL": .string("http://parity.local"),
                "viewport": .array([.integer(800), .integer(600)]),
            ]), autoLaunch: false, timeout: 15)
            guard case .object(let fields) = started,
                  case .string(let sessionID) = fields["session"] else {
                let observed = classifySmokeFailure(
                    method: "session.start",
                    sessionStarted: false,
                    errorCode: "SESSION_START_INVALID",
                    detail: "missing session id from session.start"
                )
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonService+WorkbenchSmoke.classifyVerdict",
                    errorCode: "SESSION_START_INVALID",
                    detail: "missing session id from session.start"
                )
            }
            defer {
                _ = try? client.call("session.stop", params: .object(["session": .string(sessionID)]), autoLaunch: false, timeout: 10)
            }
            let currentEpoch: UInt64
            if case .unsigned(let u) = fields["epoch"] {
                currentEpoch = u
            } else if case .integer(let i) = fields["epoch"], i >= 0 {
                currentEpoch = UInt64(i)
            } else {
                currentEpoch = 1
            }

            do {
                _ = try client.call("inspect", params: .object([
                    "session": .string(sessionID),
                    "epoch": .unsigned(currentEpoch + 99),
                    "timeoutMs": .unsigned(5_000),
                ]), autoLaunch: false, timeout: 10)
                let observed = WorkbenchSmoke.classifyVerdict(
                    traceOK: true,
                    scope: .fullParity,
                    steps: [
                        WorkbenchSmoke.Step(method: "session.start", routeId: nil, ok: true, detail: "started", nextAction: nil),
                        WorkbenchSmoke.Step(method: "inspect", routeId: nil, ok: true, detail: "unexpected epoch pass", nextAction: nil),
                    ]
                )
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonService+WorkbenchSmoke.classifyVerdict",
                    errorCode: "EPOCH_MISMATCH_MISSED",
                    detail: "inspect succeeded with mismatched epoch=\(currentEpoch + 99)"
                )
            } catch {
                let infraCode = WorkbenchSmoke.classifyInfraErrorCode(error)
                let observed = classifySmokeFailure(
                    method: "inspect",
                    sessionStarted: true,
                    errorCode: infraCode ?? "UNEXPECTED_EPOCH_ERROR",
                    detail: error.localizedDescription
                )
                let retry = (error as? AgentFailure)?.retry.rawValue ?? "none"
                let dispatch = (error as? AgentFailure)?.dispatch.rawValue ?? "none"
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonService+WorkbenchSmoke.classifyVerdict",
                    errorCode: infraCode ?? "UNEXPECTED_EPOCH_ERROR",
                    detail: "sentEpoch=\(currentEpoch + 99) activeEpoch=\(currentEpoch) infraCode=\(infraCode ?? "nil") retry=\(retry) dispatch=\(dispatch) smokeVerdict=\(observed.rawValue)"
                )
            }
        } catch {
            let observed = classifySmokeFailure(
                method: "session.start",
                sessionStarted: false,
                errorCode: "DAEMON_SETUP_ERROR",
                detail: error.localizedDescription
            )
            return empiricalResult(
                index: 9,
                id: "emp_inc_04_stale_ref_epoch_mismatch",
                name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "FaberDaemonService+WorkbenchSmoke.classifyVerdict",
                errorCode: "DAEMON_SETUP_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empInc05UnprovisionedTargetRuntime() -> EmpiricalCaseResult {
        struct UnprovisionedExecutor: RuntimeCommandExecutor {
            func execute(_ command: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
                RuntimeCommandOutput(
                    exitCode: 1,
                    stdout: Data(),
                    stderr: Data("instance \"faber-linux-gnome\" not found".utf8)
                )
            }
        }
        let winID = ProjectTargetPolicy.platformID(.windows)
        let startRoute = faber_capability_start_route_v1(winID, true, false, false, false, false)
        do {
            _ = try LinuxPreview.inventoryState(
                name: "faber-linux-gnome",
                executor: UnprovisionedExecutor(),
                console: true
            )
            let observed = WorkbenchSmoke.classifyVerdict(
                traceOK: true,
                scope: .fullParity,
                steps: [WorkbenchSmoke.Step(method: "session.start", routeId: nil, ok: true, detail: "unexpected pass", nextAction: nil)]
            )
            return empiricalResult(
                index: 10,
                id: "emp_inc_05_unprovisioned_target_runtime",
                name: "Injected unprovisioned target runtime (Linux VM missing / Windows unprovisioned route)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "LinuxPreview.inventoryState+WorkbenchSmoke.classifyVerdict+faber_capability_start_route_v1",
                errorCode: "UNPROVISIONED_MISSED",
                detail: "inventoryState succeeded on missing runtime"
            )
        } catch {
            let infraCode = startRoute == 0 ? WorkbenchSmoke.classifyInfraErrorCode(error) : nil
            let rpcCode = (error as? JSONRPCError)?.code
            let presentation = FaberErrorCatalog.describe(error, platform: .linux)
            let observed = classifySmokeFailure(
                method: "session.start",
                sessionStarted: false,
                errorCode: infraCode ?? "UNEXPECTED_RUNTIME_ERROR",
                detail: error.localizedDescription
            )
            return empiricalResult(
                index: 10,
                id: "emp_inc_05_unprovisioned_target_runtime",
                name: "Injected unprovisioned target runtime (Linux VM missing / Windows unprovisioned route)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "LinuxPreview.inventoryState+WorkbenchSmoke.classifyVerdict+faber_capability_start_route_v1",
                errorCode: infraCode ?? "UNEXPECTED_RUNTIME_ERROR",
                detail: "rpcCode=\(rpcCode.map(String.init) ?? "none") catalogCode=\(presentation.code) setupIssue=\(presentation.isSetupIssue) windowsStartRoute=\(startRoute) smokeVerdict=\(observed.rawValue)"
            )
        }
    }
}
