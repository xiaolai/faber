import Darwin
import FaberProtocol
import Foundation

/// The monitor socket is bound to the PID established by the VM owner's
/// listener and pidfile checks. HMP command names and tags are never user input.
package final class QMPCheckpoint {
    private let socket: UnixSocket
    private var input = Data()
    private let deadline: ContinuousClock.Instant

    package convenience init(url: URL, expectedPID: pid_t, timeout: Int = 120) throws {
        let socket = try UnixSocket.connect(to: url, timeout: Double(timeout))
        var pid: pid_t = 0
        var length = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getsockopt(socket.fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
              pid == expectedPID else { throw JSONRPCError.offline("QEMU monitor identity changed.") }
        try self.init(socket: socket, timeout: timeout)
    }

    package init(socket: UnixSocket, timeout: Int = 120) throws {
        deadline = .now + .seconds(timeout)
        self.socket = socket
        guard try read()["QMP"] is [String: Any] else { throw Self.unverified }
        _ = try command("qmp_capabilities")
    }

    private static var unverified: JSONRPCError {
        .offline("QEMU did not confirm the checkpoint. Check the monitor and QCOW2 snapshot support.")
    }

    private func read() throws -> [String: Any] {
        while input.count < 1_048_576 && ContinuousClock.now < deadline {
            if let end = input.firstIndex(of: 10) {
                let line = input[..<end]
                input.removeSubrange(...end)
                guard let response = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    throw Self.unverified
                }
                return response
            }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.recv(socket.fd, &bytes, bytes.count, 0)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Self.unverified }
            input.append(contentsOf: bytes.prefix(count))
        }
        throw Self.unverified
    }

    private func command(_ op: String, hmp: String? = nil, arguments: [String: String]? = nil) throws -> Any {
        let id = UUID().uuidString
        var request: [String: Any] = ["execute": op, "id": id]
        if let arguments { request["arguments"] = arguments }
        if let hmp { request["arguments"] = ["command-line": hmp] }
        try socket.write(JSONSerialization.data(withJSONObject: request) + Data([13, 10]))
        while true {
            let reply = try read()
            if reply["event"] != nil { continue }
            guard reply["id"] as? String == id, reply["error"] == nil, let value = reply["return"]
            else { throw Self.unverified }
            return value
        }
    }

    package func armSharingDisplay(password: String) throws {
        try requireRunning()
        let display = ["protocol": "vnc", "display": "share"]
        // Revoke first. A failed rotation must never extend a prior code.
        var expiry = display
        expiry["time"] = "now"
        _ = try command("expire_password", arguments: expiry)
        var login = display
        login["password"] = password
        _ = try command("set_password", arguments: login)
        expiry["time"] = "+60"
        _ = try command("expire_password", arguments: expiry)
    }

    func requireRunning() throws {
        guard let status = try command("query-status") as? [String: Any],
              let running = status["running"] as? NSNumber,
              CFGetTypeID(running) == CFBooleanGetTypeID(), running.boolValue else { throw Self.unverified }
    }

    func checkpoint(save: Bool, tag: String) throws {
        guard tag.wholeMatch(of: /faber-[0-9a-f]{24}-(snapshot|sleep)/) != nil else { throw Self.unverified }
        let operation = save ? "savevm" : "loadvm"
        guard let result = try command("human-monitor-command", hmp: operation + " " + tag) as? String,
              result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Self.unverified }
        if save {
            guard let snapshots = try command("human-monitor-command", hmp: "info snapshots") as? String,
                  snapshots.split(whereSeparator: \.isWhitespace).contains(Substring(tag)) else { throw Self.unverified }
        }
        try requireRunning()
    }
}
