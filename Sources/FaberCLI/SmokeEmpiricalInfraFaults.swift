import Darwin
import FaberDaemonCore
import FaberProtocol
import FaberRuntime
import FaberRust
import Foundation

/// Empirical real-transport/runtime infrastructure fault injections (5/5 MUST yield `.inconclusive`).
extension SmokeFaultMatrix {
    static func empInc01OfflineDaemonMissingSocket() -> EmpiricalCaseResult {
        // Keep Unix sun_path short (<104 bytes on macOS) so connect() returns ENOENT, never ENAMETOOLONG.
        let dir = URL(fileURLWithPath: "/tmp/fo-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let missingRoot = dir.appendingPathComponent("d", isDirectory: true)
        let client = FaberDaemonClient(paths: DaemonPaths(rootURL: missingRoot), timeout: 1)
        do {
            _ = try client.call("daemon.health", params: .object([:]), autoLaunch: false, timeout: 1)
            return empiricalResult(
                index: 6,
                id: "emp_inc_01_offline_daemon_missing_socket",
                name: "Injected offline daemon / missing Unix control socket",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .pass,
                evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
                errorCode: "MISSING_SOCKET_IGNORED",
                detail: "unexpected success against nonexistent control socket"
            )
        } catch let posix as POSIXError where posix.code == .ENOENT || posix.code == .ECONNREFUSED {
            let presentation = FaberErrorCatalog.describe("daemon socket unavailable: \(posix.localizedDescription)")
            let observed: SmokeVerdict = presentation.code == "DAEMON_OFFLINE" && presentation.isSetupIssue ? .inconclusive : .fail
            return empiricalResult(
                index: 6,
                id: "emp_inc_01_offline_daemon_missing_socket",
                name: "Injected offline daemon / missing Unix control socket",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
                errorCode: presentation.code,
                detail: "posix=\(posix.code.rawValue) catalogCode=\(presentation.code) setupIssue=\(presentation.isSetupIssue)"
            )
        } catch {
            return empiricalResult(
                index: 6,
                id: "emp_inc_01_offline_daemon_missing_socket",
                name: "Injected offline daemon / missing Unix control socket",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .fail,
                evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
                errorCode: "UNEXPECTED_DAEMON_ERROR",
                detail: error.localizedDescription
            )
        }
    }

    static func empInc02MissingToolchainBinary() -> EmpiricalCaseResult {
        let missingBin = "faber-missing-toolchain-\(UUID().uuidString.prefix(8))"
        do {
            let output = try ProcessCommandExecutor().execute(
                RuntimeCommandSpec(executable: missingBin, arguments: ["--version"], timeout: 2)
            )
            let stderrLower = output.stderrString.lowercased()
            let isLaunchENOENT = output.exitCode == 127 && (
                stderrLower.contains("no such file or directory")
                || stderrLower.contains("failed to launch")
            )
            let observed: SmokeVerdict
            if output.exitCode == 0 {
                observed = .pass
            } else if isLaunchENOENT {
                observed = .inconclusive
            } else {
                observed = .fail
            }
            return empiricalResult(
                index: 7,
                id: "emp_inc_02_missing_toolchain_binary",
                name: "Injected missing toolchain binary (ENOENT / exit 127)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "ProcessCommandExecutor.execute",
                errorCode: isLaunchENOENT ? "TOOLCHAIN_ENOENT" : "EXIT_\(output.exitCode)",
                detail: "exitCode=\(output.exitCode) stderr=\(output.stderrString.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))"
            )
        } catch {
            return empiricalResult(
                index: 7,
                id: "emp_inc_02_missing_toolchain_binary",
                name: "Injected missing toolchain binary (ENOENT / exit 127)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .fail,
                evaluator: "ProcessCommandExecutor.execute",
                errorCode: "RUNNER_THREW",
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
                return empiricalResult(
                    index: 8,
                    id: "emp_inc_03_rpc_transport_timeout",
                    name: "Injected RPC / Unix socket transport timeout",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: .pass,
                    evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
                    errorCode: "TIMEOUT_MISSED",
                    detail: "unexpected reply from stalled Unix socket listener"
                )
            } catch let posix as POSIXError where posix.code == .EAGAIN || posix.code == .ETIMEDOUT {
                let presentation = FaberErrorCatalog.describe("RPC request timed out: \(posix.localizedDescription)", code: -32005)
                let observed: SmokeVerdict = presentation.code == "-32005" ? .inconclusive : .fail
                return empiricalResult(
                    index: 8,
                    id: "emp_inc_03_rpc_transport_timeout",
                    name: "Injected RPC / Unix socket transport timeout",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
                    errorCode: "RPC_TIMEOUT",
                    detail: "posix=\(posix.code.rawValue) catalogCode=\(presentation.code) timeoutSec=0.25"
                )
            } catch {
                return empiricalResult(
                    index: 8,
                    id: "emp_inc_03_rpc_transport_timeout",
                    name: "Injected RPC / Unix socket transport timeout",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: .fail,
                    evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
                    errorCode: "UNEXPECTED_TIMEOUT_ERROR",
                    detail: error.localizedDescription
                )
            }
        } catch {
            return empiricalResult(
                index: 8,
                id: "emp_inc_03_rpc_transport_timeout",
                name: "Injected RPC / Unix socket transport timeout",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .fail,
                evaluator: "FaberDaemonClient.call+FaberErrorCatalog.describe",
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
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: .fail,
                    evaluator: "FaberDaemonService+AgentFailure(STALE_REF)",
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
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: .pass,
                    evaluator: "FaberDaemonService+AgentFailure(STALE_REF)",
                    errorCode: "EPOCH_MISMATCH_MISSED",
                    detail: "inspect succeeded with mismatched epoch=\(currentEpoch + 99)"
                )
            } catch let failure as AgentFailure {
                let observed: SmokeVerdict = (failure.code == .staleRef && failure.retry == .inspect && failure.dispatch == .notSent)
                    ? .inconclusive
                    : .fail
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: observed,
                    evaluator: "FaberDaemonService+AgentFailure(STALE_REF)",
                    errorCode: failure.code.rawValue,
                    detail: "sentEpoch=\(currentEpoch + 99) activeEpoch=\(currentEpoch) code=\(failure.code.rawValue) retry=\(failure.retry.rawValue) dispatch=\(failure.dispatch.rawValue)"
                )
            } catch {
                return empiricalResult(
                    index: 9,
                    id: "emp_inc_04_stale_ref_epoch_mismatch",
                    name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                    category: "infra_transport_fault",
                    expected: .inconclusive,
                    observed: .fail,
                    evaluator: "FaberDaemonService+AgentFailure(STALE_REF)",
                    errorCode: "UNEXPECTED_EPOCH_ERROR",
                    detail: error.localizedDescription
                )
            }
        } catch {
            return empiricalResult(
                index: 9,
                id: "emp_inc_04_stale_ref_epoch_mismatch",
                name: "Injected stale element ref / epoch mismatch on live daemon RPC",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .fail,
                evaluator: "FaberDaemonService+AgentFailure(STALE_REF)",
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
            return empiricalResult(
                index: 10,
                id: "emp_inc_05_unprovisioned_target_runtime",
                name: "Injected unprovisioned target runtime (Linux VM missing / Windows unprovisioned route)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .pass,
                evaluator: "LinuxPreview.inventoryState+FaberErrorCatalog.describe+faber_capability_start_route_v1",
                errorCode: "UNPROVISIONED_MISSED",
                detail: "inventoryState succeeded on missing runtime"
            )
        } catch let rpc as JSONRPCError {
            let presentation = FaberErrorCatalog.describe(rpc, platform: .linux)
            let observed: SmokeVerdict = (rpc.code == -32003 && presentation.isSetupIssue && startRoute == 0)
                ? .inconclusive
                : .fail
            return empiricalResult(
                index: 10,
                id: "emp_inc_05_unprovisioned_target_runtime",
                name: "Injected unprovisioned target runtime (Linux VM missing / Windows unprovisioned route)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: observed,
                evaluator: "LinuxPreview.inventoryState+FaberErrorCatalog.describe+faber_capability_start_route_v1",
                errorCode: observed == .inconclusive ? "TARGET_UNPROVISIONED" : presentation.code,
                detail: "rpcCode=\(rpc.code) catalogCode=\(presentation.code) setupIssue=\(presentation.isSetupIssue) windowsStartRoute=\(startRoute)"
            )
        } catch {
            return empiricalResult(
                index: 10,
                id: "emp_inc_05_unprovisioned_target_runtime",
                name: "Injected unprovisioned target runtime (Linux VM missing / Windows unprovisioned route)",
                category: "infra_transport_fault",
                expected: .inconclusive,
                observed: .fail,
                evaluator: "LinuxPreview.inventoryState+FaberErrorCatalog.describe+faber_capability_start_route_v1",
                errorCode: "UNEXPECTED_RUNTIME_ERROR",
                detail: error.localizedDescription
            )
        }
    }
}
