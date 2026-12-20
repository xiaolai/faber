import Darwin
import FaberProtocol
import Foundation
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("QEMU checkpoint monitor protocol", .serialized)
struct QMPCheckpointTests {
    @Test func armOnlyDedicatedDisplayWithDeadline() throws {
        let revoke = Exchange(command: "revoke", reply: .result(.object([:])))
        let expiry = Exchange(command: "expire_password", reply: .result(.object([:])))
        let login = Exchange(command: "set_password", reply: .result(.object([:])))
        try exchange([.handshake, .running, revoke, login, expiry], shouldPass: true) {
            try $0.armSharingDisplay(password: "testonly")
        }
        for steps in [[Exchange(command: "revoke", reply: .error)],
                      [revoke, Exchange(command: "set_password", reply: .error)],
                      [revoke, login, Exchange(command: "expire_password", reply: .error)]] {
            try exchange([.handshake, .running] + steps, shouldPass: false) {
                try $0.armSharingDisplay(password: "testonly")
            }
        }
    }

    @Test func stoppedDisplayCannotBeArmed() throws {
        let stopped = Exchange(
            command: "query-status",
            reply: .result(.object(["running": .bool(false), "status": .string("paused")]))
        )
        try exchange([.handshake, stopped], shouldPass: false) {
            try $0.armSharingDisplay(password: "testonly")
        }
        try exchange([.handshake, Exchange(command: "query-status", reply: .error)], shouldPass: false) {
            try $0.armSharingDisplay(password: "testonly")
        }
    }

    @Test func externalViewerAndFrozenOverlayAreExclusive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let display = root.appendingPathComponent("one.qmp")
        let first = try ScreenSharing.reserveDisplay(display)
        #expect(throws: (any Error).self) { try ScreenSharing.reserveDisplay(display) }
        try ScreenSharing.reserveDisplay(root.appendingPathComponent("two.qmp")).close()
        try first.close()
        try ScreenSharing.reserveDisplay(display).close()
    }

    @Test func physicalMachineURL() throws {
        #expect(try ScreenSharing.destination(host: "Host.local", port: 5950) == "vnc://host.local:5950")
        #expect(try ScreenSharing.destination(host: "::1", port: 5900) == "vnc://[::1]:5900")
        #expect(throws: (any Error).self) { try ScreenSharing.destination(host: "user@machine", port: 5900) }
        #expect(throws: (any Error).self) { try ScreenSharing.destination(host: "machine", port: Int.max) }
    }

    private static let snapshot = "faber-0123456789abcdef01234567-snapshot"
    private static let sleep = "faber-0123456789abcdef01234567-sleep"

    private enum Reply: Sendable {
        case result(JSONValue)
        case error, missingID, wrongID
    }

    private struct Exchange: Sendable {
        let command: String
        let reply: Reply

        static let handshake = Exchange(command: "qmp_capabilities", reply: .result(.object([:])))
        static let running = Exchange(command: "query-status", reply: .result(.object(["running": .bool(true)])))
        static func hmp(_ command: String, returning text: String = "") -> Self {
            Self(command: command, reply: .result(.string(text)))
        }
    }

    /// A real stream peer validates the complete exchange. A broken fixture
    /// or an unexpected request must not count as a successful refusal.
    private static func serve(_ socket: UnixSocket, greeting: Bool, script: [Exchange]) throws {
        try socket.write(Data((greeting ? "{\"QMP\":{\"capabilities\":[]}}\r\n" : "{}\r\n").utf8))
        var ids = Set<String>()
        for step in script {
            var line = Data()
            while line.last != 10, line.count < 4096 { line.append(try socket.readExactly(1)) }
            let request = try JSONDecoder().decode([String: JSONValue].self, from: line)
            guard line.suffix(2) == Data([13, 10]), case .string(let id) = request["id"],
                  UUID(uuidString: id) != nil, ids.insert(id).inserted else { throw POSIXError(.EPROTO) }
            if ["query-status", "qmp_capabilities"].contains(step.command) {
                guard request["execute"] == .string(step.command), request["arguments"] == nil else {
                    throw POSIXError(.EPROTO)
                }
            } else if ["revoke", "expire_password", "set_password"].contains(step.command) {
                var arguments: [String: JSONValue] = ["protocol": .string("vnc"), "display": .string("share")]
                if step.command == "revoke" { arguments["time"] = .string("now") }
                else if step.command == "expire_password" { arguments["time"] = .string("+60") }
                else { arguments["password"] = .string("testonly") }
                guard request["execute"] == .string(step.command == "revoke" ? "expire_password" : step.command), request["arguments"] == .object(arguments)
                else { throw POSIXError(.EPROTO) }
            } else {
                guard request["execute"] == .string("human-monitor-command"),
                      request["arguments"] == .object(["command-line": .string(step.command)]) else {
                    throw POSIXError(.EPROTO)
                }
            }
            var reply: [String: JSONValue] = ["id": .string(id)]
            switch step.reply {
            case .result(let value): reply["return"] = value
            case .error: reply["error"] = .object(["class": .string("GenericError"), "desc": .string("failed")])
            case .missingID: reply = ["return": .string("")]
            case .wrongID: reply = ["id": .string(UUID().uuidString), "return": .string("")]
            }
            // Coalesce an unrelated asynchronous event with the first part
            // of the reply, then split the line across two stream writes.
            let data = try JSONEncoder().encode(reply)
            try socket.write(Data("{\"event\":\"RESUME\"}\r\n".utf8) + data.prefix(3))
            try socket.write(data.dropFirst(3) + Data([13, 10]))
        }
        // Refused requests must never dispatch another command or retry.
        var extra: UInt8 = 0
        guard Darwin.recv(socket.fd, &extra, 1, 0) == 0 else { throw POSIXError(.EPROTO) }
    }

    private func exchange(_ script: [Exchange], greeting: Bool = true, shouldPass: Bool,
                          _ operation: (QMPCheckpoint) throws -> Void) throws {
        var descriptors: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0)
        let client = try UnixSocket(descriptor: descriptors[0], timeout: 3)
        let peer = try UnixSocket(descriptor: descriptors[1], timeout: 3)
        let done = DispatchSemaphore(value: 0)
        let failure = Mutex<(any Error)?>(nil)
        // A blocking socket peer must be ready even when every shared worker
        // is waiting for a reply in another daemon test.
        Thread.detachNewThread {
            defer { peer.close(); done.signal() }
            do { try Self.serve(peer, greeting: greeting, script: script) }
            catch { failure.withLock { $0 = error } }
        }
        let result = Result { try operation(QMPCheckpoint(socket: client)) }
        client.close()
        try #require(done.wait(timeout: .now() + 5) == .success)
        if let error = failure.withLock({ $0 }) { throw error }
        if shouldPass {
            try result.get()
        } else {
            guard case .failure(let error as JSONRPCError) = result else {
                Issue.record("Expected the monitor to reject unverified evidence, got \(result)")
                return
            }
            #expect(error.code == -32003)
        }
    }

    @Test func saveConfirmsExactSnapshotThenRunningGuest() throws {
        let tag = Self.snapshot
        try exchange([.handshake, .hmp("savevm \(tag)", returning: "\r\n"),
                      .hmp("info snapshots", returning: "ID TAG VM SIZE\r\n1 \(tag) 345 MiB\r\n"),
                      .running], shouldPass: true) {
            try $0.checkpoint(save: true, tag: tag)
        }
    }

    @Test func loadRequiresRunningGuestWithoutListingSnapshots() throws {
        try exchange([.handshake, .hmp("loadvm \(Self.sleep)"), .running], shouldPass: true) {
            try $0.checkpoint(save: false, tag: Self.sleep)
        }
    }

    @Test func refusesBadHandshakeAndMonitorErrors() throws {
        try exchange([], greeting: false, shouldPass: false) { _ in }
        try exchange([.init(command: "qmp_capabilities", reply: .error)], shouldPass: false) { _ in }
        for reply in [Reply.error, .wrongID, .missingID, .result(.string("Error: Snapshot not found"))] {
            try exchange([.handshake, .init(command: "loadvm \(Self.snapshot)", reply: reply)],
                         shouldPass: false) { try $0.checkpoint(save: false, tag: Self.snapshot) }
        }
    }

    @Test func refusesMissingOrPartialSnapshotTags() throws {
        for listing in ["", "1 \(Self.snapshot)-other 38 MiB", "2 prefix-\(Self.snapshot) 10 MiB"] {
            try exchange([.handshake, .hmp("savevm \(Self.snapshot)"),
                          .hmp("info snapshots", returning: listing)], shouldPass: false) {
                try $0.checkpoint(save: true, tag: Self.snapshot)
            }
        }
    }

    @Test func neverTreatsMissingOrStoppedStatusAsRunning() throws {
        let invalid: [JSONValue] = [
            .object([:]), .object(["running": .bool(false)]),
            .object(["running": .string("true")]), .object(["running": .integer(1)])
        ]
        for status in invalid {
            try exchange([.handshake, .hmp("loadvm \(Self.sleep)"),
                          .init(command: "query-status", reply: .result(status))], shouldPass: false) {
                try $0.checkpoint(save: false, tag: Self.sleep)
            }
        }
    }

    @Test func rejectsNonCanonicalHMPArgumentsBeforeDispatch() throws {
        try exchange([.handshake], shouldPass: false) {
            try $0.checkpoint(save: true, tag: Self.snapshot + "\nquit")
        }
    }
}
