import Darwin
import Foundation
import FaberProtocol

public struct DaemonPaths: Sendable, Equatable {
    public static let standard = DaemonPaths(rootURL: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".faber", isDirectory: true))
    public let rootURL: URL
    private let customControlURL: URL?
    private let customMediaURL: URL?
    public var directory: URL { rootURL.appendingPathComponent("daemon", isDirectory: true) }
    public var controlURL: URL { customControlURL ?? directory.appendingPathComponent("control.sock") }
    public var mediaURL: URL { customMediaURL ?? directory.appendingPathComponent("media.sock") }
    public var databaseURL: URL { rootURL.appendingPathComponent("state/faber.db") }
    public var artifactsURL: URL { rootURL.appendingPathComponent("artifacts/sha256", isDirectory: true) }

    public init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
        self.customControlURL = nil
        self.customMediaURL = nil
    }

    public init(controlURL: URL, mediaURL: URL, rootURL: URL? = nil) {
        let cleanControl = controlURL.standardizedFileURL
        let cleanMedia = mediaURL.standardizedFileURL
        self.rootURL = (rootURL ?? cleanControl.deletingLastPathComponent()).standardizedFileURL
        self.customControlURL = cleanControl
        self.customMediaURL = cleanMedia
    }
}

/// Blocking RPCs use independent connections. Call from a background task,
/// including when reading a media stream. A call is never retransmitted.
public struct FaberDaemonClient: Sendable {
    public let paths: DaemonPaths
    public let timeout: TimeInterval
    private let launch: @Sendable () throws -> Void

    public init(paths: DaemonPaths = .standard, timeout: TimeInterval = 30) {
        self.init(paths: paths, timeout: timeout) {
            #if !FABER_APP_STORE
            guard paths == .standard else { throw POSIXError(.ENOENT) }
            try DaemonLaunchAgent.start()
            #else
            throw POSIXError(.ENOTSUP)
            #endif
        }
    }

    init(paths: DaemonPaths, timeout: TimeInterval, launch: @escaping @Sendable () throws -> Void) {
        self.paths = paths
        self.timeout = timeout
        self.launch = launch
    }

    private func connection() throws -> UnixSocket {
        do {
            return try UnixSocket.connect(to: paths.controlURL, timeout: timeout)
        } catch let error as POSIXError where error.code == .ENOENT || error.code == .ECONNREFUSED {
            // Only a failed connect is safe to retry. Never retry a write or a read.
            try launch()
            let deadline = ContinuousClock.now + .seconds(min(5, timeout))
            while true {
                do {
                    return try UnixSocket.connect(to: paths.controlURL, timeout: timeout)
                } catch let failure as POSIXError where failure.code == .ENOENT || failure.code == .ECONNREFUSED {
                    guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
                    Thread.sleep(forTimeInterval: 0.025)
                }
            }
        }
    }

    public func ensureDaemonRunning() throws {
        guard case .object(let health) = try call("daemon.health"),
              case .integer(let pid) = health["pid"], pid > 0 else { throw POSIXError(.EPROTO) }
    }

    public func call(_ method: String, params: JSONValue? = nil) throws -> JSONValue {
        let id: JSONValue = .string(UUID().uuidString)
        let data = try JSONRPCCodec.encode(.request(id: id, method: method, params: params))
        let socket = try connection()
        do {
            try socket.write(data)
            switch try socket.readRPC() {
            case .result(id, let result): return result
            case .error(id, let error):
                if let failure = try? error.data?.decode(AgentFailure.self) { throw failure }
                throw error
            default: throw POSIXError(.EPROTO)
            }
        } catch let error as JSONRPCError { throw error }
          catch let error as AgentFailure { throw error }
          catch {
            guard method == "act" else { throw error }
            var actionId: String?
            if case .object(let fields) = params, case .string(let value) = fields["actionId"] { actionId = value }
            throw AgentFailure(code: .outcomeUnknown, message: "No valid reply after dispatch.", actionId: actionId)
        }
    }

    public func subscribe(session: String, codecPref: String? = nil, maxFps: Int? = nil) throws -> MediaStream {
        var params: [String: JSONValue] = ["session": .string(session), "binding": .string("token")]
        params["codecPref"] = codecPref.map(JSONValue.string)
        params["maxFps"] = maxFps.map { .integer(Int64($0)) }
        struct Subscription: Decodable { let streamToken: String; let generation: UInt64 }
        let ticket = try call("media.subscribe", params: .object(params)).decode(Subscription.self)
        let socket = try UnixSocket.connect(to: paths.mediaURL, timeout: timeout)
        try socket.sendToken(ticket.streamToken)
        // A settled surface can legitimately be idle until its next interaction.
        try socket.setTimeout(0)
        return MediaStream(socket: socket, session: session, generation: ticket.generation)
    }
}

public final class MediaStream: Sendable {
    private let socket: UnixSocket
    private let hash: UInt64
    public let generation: UInt64

    fileprivate init(socket: UnixSocket, session: String, generation: UInt64) {
        self.socket = socket
        self.hash = MediaFrameHeader.sessionHash(session)
        self.generation = generation
    }

    /// Read from one consumer. close() may be called from any thread to interrupt it.
    public func readFrame() throws -> MediaFrame {
        let frame = try socket.readFrame()
        guard frame.header.sessionHash == hash, frame.header.generation >= generation
        else { throw WireCodecError.invalidMediaHeader }
        return frame
    }

    public func close() { socket.close() }
}
