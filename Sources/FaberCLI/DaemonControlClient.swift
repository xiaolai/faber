import Darwin
import FaberProtocol
import Foundation

/// 4-byte big-endian length prefix plus one JSON-RPC 2.0 body, matching `faberd` `control.sock`.
enum DaemonControlClient {
    static func exchange(socketPath: String, request: Data, timeoutMs: Int = 30_000, actionId: String? = nil) throws -> Data {
        guard request.count > 0, request.count <= 16 * 1024 * 1024 else {
            throw CLIError.infra("control request exceeds the 16 MiB frame limit")
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw CLIError.infra("unable to open a control socket") }
        defer { _ = Darwin.close(fd) }
        var addr = sockaddr_un()
        memset(&addr, 0, MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard socketPath.utf8.count < 104 else {
            throw CLIError.infra("control socket path is too long")
        }
        withUnsafeMutablePointer(to: &addr.sun_path.0) { dest in
            socketPath.withCString { src in _ = strncpy(dest, src, 103) }
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            throw CLIError.infra("control socket is not accepting connections")
        }
        var frame = Data()
        var length = UInt32(request.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(request)
        var suppressSignal: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &suppressSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw CLIError.infra("unable to configure the control socket")
        }
        do {
            try writeAll(fd, frame, timeoutMs: timeoutMs)
            let prefix = try readExact(fd, 4, timeoutMs: timeoutMs)
            let size = prefix.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
            guard size > 0, size <= 16 * 1024 * 1024 else {
                throw CLIError.infra("control response length is invalid")
            }
            let body = try readExact(fd, Int(size), timeoutMs: timeoutMs)
            if let actionId {
                switch try JSONDecoder().decode(JSONRPCMessage.self, from: body) {
                case .error(.integer(1), _): break
                case .result(.integer(1), .object(let receipt)) where receipt["actionId"] == .string(actionId): break
                default: throw CLIError.infra("invalid action acknowledgement")
                }
            }
            return body
        } catch {
            guard let actionId else { throw error }
            throw AgentFailure(code: .outcomeUnknown, message: "No valid reply after dispatch.", actionId: actionId)
        }
    }

    private static func writeAll(_ fd: Int32, _ data: Data, timeoutMs: Int) throws {
        var offset = 0
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < data.count {
                try wait(fd, events: Int16(POLLOUT), timeoutMs: timeoutMs)
                let wrote = Darwin.write(fd, base.advanced(by: offset), data.count - offset)
                if wrote > 0 {
                    offset += wrote
                } else if wrote < 0 && errno != EINTR {
                    throw CLIError.infra("control socket write failed")
                }
            }
        }
    }

    private static func readExact(_ fd: Int32, _ count: Int, timeoutMs: Int) throws -> Data {
        var data = Data()
        data.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < count {
            try wait(fd, events: Int16(POLLIN), timeoutMs: timeoutMs)
            let chunk = min(buffer.count, count - data.count)
            let readCount = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base, chunk)
            }
            if readCount > 0 {
                data.append(buffer, count: readCount)
            } else if readCount == 0 {
                throw CLIError.infra("control socket closed before a full frame")
            } else if errno != EINTR {
                throw CLIError.infra("control socket read failed")
            }
        }
        return data
    }

    private static func wait(_ fd: Int32, events: Int16, timeoutMs: Int) throws {
        var pollfd = pollfd(fd: fd, events: events, revents: 0)
        let ready = Darwin.poll(&pollfd, 1, Int32(timeoutMs))
        if ready == 0 { throw CLIError.infra("control socket timed out") }
        if ready < 0 && errno != EINTR { throw CLIError.infra("control socket poll failed") }
    }
}

enum ControlRouter {
    static func mode(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let mode = environment["FABER_CONTROL_MODE"]?.trimmingCharacters(in: .whitespacesAndNewlines), !mode.isEmpty {
            return mode.lowercased()
        }
        // One source of truth whenever faberd owns the session. Do not retry a
        // failed RPC in local mode, even if the socket disappears mid-command.
        var info = stat()
        return lstat(socketPath(environment: environment), &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK
            && info.st_uid == geteuid() ? "daemon" : "local"
    }

    static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let raw = environment["FABER_CONTROL_SOCK"]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        if let dir = environment["FABER_DAEMON_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines), !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("control.sock").path
        }
        if let home = environment["FABER_HOME"], home.hasPrefix("/") {
            return URL(fileURLWithPath: home).appending(path: "daemon/control.sock").path
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".faber/daemon/control.sock").path
    }

    static func roundTrip(
        method: String,
        params: [String: Any],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeoutMs: Int = 30_000
    ) throws -> Data {
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": method,
            "params": params,
        ]
        let request = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return try DaemonControlClient.exchange(
            socketPath: socketPath(environment: environment),
            request: request,
            timeoutMs: timeoutMs,
            actionId: method == "act" ? params["actionId"] as? String : nil
        )
    }

    static func callResult(
        method: String,
        params: [String: Any],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        timeoutMs: Int = 30_000
    ) throws -> (data: Data, exitCode: Int32) {
        let raw = try roundTrip(method: method, params: params, environment: environment, timeoutMs: timeoutMs)
        guard let object = try? JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            return (raw, 1)
        }
        if let err = object["error"] as? [String: Any] {
            if var failure = err["data"] as? [String: Any] {
                // Preserve AgentFailure contracts (STALE_REF, OUTCOME_UNKNOWN) intact.
                if failure["dispatch"] != nil || failure["retry"] != nil {
                    let encoded = try JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys])
                    return (encoded, 1)
                }
                if let code = failure["exitCode"] as? Int32 {
                    let msg = (failure["error"] as? String) ?? (err["message"] as? String) ?? "Daemon request failed."
                    failure["ok"] = false
                    failure["error"] = [
                        "code": code == 3 ? "INFRA_UNAVAILABLE" : (code == 2 ? "USAGE_ERROR" : "DAEMON_ERROR"),
                        "message": msg,
                        "hint": code == 3
                            ? "Check daemon and runtime readiness with 'faber status --json' or 'faber doctor --json'."
                            : "Inspect the error details and adjust request parameters.",
                        "retryable": code == 3,
                    ]
                    return (try JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys]), code)
                }
                let encoded = try JSONSerialization.data(withJSONObject: failure, options: [.sortedKeys])
                return (encoded, 1)
            }
            let rpcCode = err["code"] as? Int ?? -32000
            let message = (err["message"] as? String) ?? "Daemon RPC error."
            let exitCode: Int32
            let errorCode: String
            let hint: String
            let retryable: Bool
            switch rpcCode {
            case -32602:
                exitCode = 2
                errorCode = "INVALID_PARAMS"
                hint = "Check required arguments and valid enum values for this command."
                retryable = false
            case -32601:
                exitCode = 2
                errorCode = "METHOD_NOT_FOUND"
                hint = "Verify faberd version matches faber CLI ('faber status --json')."
                retryable = false
            case -32001:
                exitCode = 3
                errorCode = "INFRA_UNAVAILABLE"
                hint = "Check daemon and runtime readiness with 'faber status --json' or 'faber doctor --json'."
                retryable = true
            default:
                exitCode = 1
                errorCode = "DAEMON_ERROR"
                hint = "Inspect the error message and retry after correcting the target state."
                retryable = false
            }
            let envelope: [String: Any] = [
                "ok": false,
                "exitCode": Int(exitCode),
                "error": [
                    "code": errorCode,
                    "message": message,
                    "hint": hint,
                    "retryable": retryable,
                ],
            ]
            let encoded = try JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])
            return (encoded, exitCode)
        }
        guard let result = object["result"] else {
            return (raw, 1)
        }
        let encoded = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        var exitCode: Int32 = 0
        if let dict = result as? [String: Any] {
            if let explicit = dict["exitCode"] as? Int {
                exitCode = (0...5).contains(explicit) ? Int32(explicit) : 1
            } else if let ok = dict["ok"] as? Bool, !ok {
                exitCode = 1
            } else if let effect = dict["effect"] as? String, effect == "failed" {
                exitCode = 1
            }
        }
        return (encoded, exitCode)
    }
}
