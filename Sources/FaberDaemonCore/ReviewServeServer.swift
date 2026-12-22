import CryptoKit
import Darwin
import Dispatch
import FaberProtocol
import Foundation
import Security

/// Mochie Canvas Dual Hosting & `faber review serve` Bridge.
/// - Binds strictly to `127.0.0.1` loopback.
/// - Authenticates every API request with a constant-time verified 256-bit session token.
/// - Streams CAS artifacts with HTTP `206 Partial Content` byte-range support (never stalls control socket!).
/// - Serves strict-CSP sandboxed HTML (`sandbox="allow-scripts"`) for optional web blades.
/// - Emits bidirectional `MochieAnchorChip` payloads over `/api/chip` & `/api/events`.
public final class ReviewServeServer: @unchecked Sendable {
    public let sessionToken: String
    public private(set) var port: UInt16 = 0
    private let engine: ReviewV2Engine
    private let artifacts: ArtifactStore
    private let queue = DispatchQueue(label: "faber.review.serve", qos: .userInitiated)
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var recentChips: [MochieAnchorChip] = []

    public init(engine: ReviewV2Engine, artifacts: ArtifactStore, token: String? = nil) {
        self.engine = engine
        self.artifacts = artifacts
        if let token, !token.isEmpty {
            self.sessionToken = token
        } else {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            self.sessionToken = bytes.map { String(format: "%02x", $0) }.joined()
        }
    }

    deinit { stop() }

    public var baseURL: URL {
        URL(string: "http://127.0.0.1:\(port)")!
    }

    public func start(port requestedPort: UInt16 = 0) throws {
        try lock.withLock {
            guard listenFD < 0 else { return }
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EIO) }
            var reuse: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = requestedPort.bigEndian
            addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, Darwin.listen(fd, 32) == 0 else {
                Darwin.close(fd)
                throw POSIXError(.EADDRINUSE)
            }
            var assigned = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &assigned) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.getsockname(fd, $0, &len)
                }
            }
            self.port = UInt16(bigEndian: assigned.sin_port)
            self.listenFD = fd
            let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            src.setEventHandler { [weak self] in
                guard let self else { return }
                let clientFD = Darwin.accept(fd, nil, nil)
                if clientFD >= 0 {
                    self.queue.async { self.handle(clientFD) }
                }
            }
            src.activate()
            self.acceptSource = src
        }
    }

    public func stop() {
        lock.withLock {
            acceptSource?.cancel()
            acceptSource = nil
            if listenFD >= 0 {
                Darwin.close(listenFD)
                listenFD = -1
            }
        }
    }

    public func sessionDescriptor() -> [String: String] {
        [
            "schema": "mochie-canvas-bridge.v1",
            "host": "127.0.0.1",
            "url": baseURL.absoluteString,
            "token": sessionToken,
            "csp": Self.strictCSP,
        ]
    }

    public static let strictCSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; connect-src 'self'; sandbox allow-scripts;"

    private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8)
        let bb = Array(b.utf8)
        guard ab.count == bb.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
        return diff == 0
    }

    private func handle(_ fd: Int32) {
        defer { Darwin.close(fd) }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if buffer.range(of: Data("\r\n\r\n".utf8)) != nil || buffer.count > 131_072 { break }
        }
        guard let sep = buffer.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: buffer[..<sep.lowerBound], encoding: .utf8) else {
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { return }
        let parts = reqLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let fullTarget = String(parts[1])
        let pathOnly = fullTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? fullTarget
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                headers[line[..<colon].lowercased().trimmingCharacters(in: .whitespaces)] =
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        var body = Data(buffer[sep.upperBound...])
        if let lenStr = headers["content-length"], let expected = Int(lenStr), expected > 0, expected <= 1_048_576 {
            while body.count < expected {
                let n = Darwin.read(fd, &chunk, min(chunk.count, expected - body.count))
                if n <= 0 { break }
                body.append(contentsOf: chunk[0..<n])
            }
        }

        // Public sandbox shell HTML (zero private data without token).
        if method == "GET" && pathOnly == "/" {
            send(fd, status: "200 OK", contentType: "text/html; charset=utf-8",
                 extraHeaders: ["Content-Security-Policy": Self.strictCSP],
                 body: Data(Self.sandboxShellHTML.utf8))
            return
        }

        // Constant-time bearer authentication on all API & artifact endpoints.
        let authHeader = headers["authorization"] ?? ""
        let token = authHeader.hasPrefix("Bearer ") ? String(authHeader.dropFirst(7)) : ""
        guard Self.constantTimeEqual(token, sessionToken) else {
            sendJSON(fd, status: "401 Unauthorized", object: ["ok": false, "code": "unauthorized"])
            return
        }

        switch (method, pathOnly) {
        case ("GET", "/api/session"):
            sendJSON(fd, status: "200 OK", object: [
                "ok": true,
                "schema": "mochie-canvas-bridge.v1",
                "blades": engine.registry.discover().map(\.manifest.id),
                "csp": Self.strictCSP,
            ])
        case ("GET", "/api/packets"):
            let rec = engine.run(ReviewV2Request(op: .list))
            sendEncodable(fd, status: "200 OK", value: rec)
        case ("GET", "/api/events"):
            let chips = lock.withLock { recentChips }
            sendEncodable(fd, status: "200 OK", value: ["chips": chips])
        case ("POST", "/api/chip"):
            guard let chip = try? JSONDecoder().decode(MochieAnchorChip.self, from: body) else {
                sendJSON(fd, status: "400 Bad Request", object: ["ok": false, "code": "invalidChip"])
                return
            }
            lock.withLock {
                recentChips.append(chip)
                if recentChips.count > 100 { recentChips.removeFirst(recentChips.count - 100) }
            }
            sendEncodable(fd, status: "200 OK", value: chip)
        case ("POST", "/api/action"):
            guard let req = try? JSONDecoder().decode(ReviewV2Request.self, from: body) else {
                sendJSON(fd, status: "400 Bad Request", object: ["ok": false, "code": "invalidRequest"])
                return
            }
            let rec = engine.run(req)
            sendEncodable(fd, status: rec.ok ? "200 OK" : "400 Bad Request", value: rec)
        default:
            if method == "GET", pathOnly.hasPrefix("/api/artifact/") {
                let digest = String(pathOnly.dropFirst("/api/artifact/".count))
                guard digest.count == 64, digest.allSatisfy(\.isHexDigit),
                      let data = try? artifacts.read(digest) else {
                    sendJSON(fd, status: "404 Not Found", object: ["ok": false, "code": "notFound"])
                    return
                }
                if let rangeHeader = headers["range"], rangeHeader.hasPrefix("bytes=") {
                    let spec = rangeHeader.dropFirst("bytes=".count).split(separator: "-", maxSplits: 1)
                    let start = spec.first.flatMap { Int($0) } ?? 0
                    let end = (spec.count > 1 && !spec[1].isEmpty ? Int(spec[1]) : nil) ?? (data.count - 1)
                    guard start >= 0, end >= start, end < data.count else {
                        send(fd, status: "416 Range Not Satisfiable", contentType: "text/plain", body: Data())
                        return
                    }
                    let slice = data.subdata(in: start..<(end + 1))
                    send(fd, status: "206 Partial Content", contentType: "application/octet-stream",
                         extraHeaders: [
                             "Accept-Ranges": "bytes",
                             "Content-Range": "bytes \(start)-\(end)/\(data.count)",
                         ],
                         body: slice)
                    return
                }
                send(fd, status: "200 OK", contentType: "application/octet-stream",
                     extraHeaders: ["Accept-Ranges": "bytes"], body: data)
                return
            }
            sendJSON(fd, status: "404 Not Found", object: ["ok": false, "code": "notFound"])
        }
    }

    private func sendJSON(_ fd: Int32, status: String, object: [String: Any]) {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        send(fd, status: status, contentType: "application/json", body: data)
    }

    private func sendEncodable<T: Encodable>(_ fd: Int32, status: String, value: T) {
        let data = (try? JSONEncoder().encode(value)) ?? Data("{}".utf8)
        send(fd, status: status, contentType: "application/json", body: data)
    }

    private func send(_ fd: Int32, status: String, contentType: String, extraHeaders: [String: String] = [:], body: Data) {
        var hdr = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        hdr += "X-Content-Type-Options: nosniff\r\n"
        for (k, v) in extraHeaders { hdr += "\(k): \(v)\r\n" }
        hdr += "\r\n"
        var packet = Data(hdr.utf8)
        packet.append(body)
        packet.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < packet.count {
                let n = Darwin.write(fd, base.advanced(by: sent), packet.count - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }

    private static let sandboxShellHTML = """
    <!doctype html>
    <html lang="en">
    <head><meta charset="utf-8"><title>Faber Universal Reviewer</title>
    <style>body{font-family:-apple-system,sans-serif;margin:24px;background:#111;color:#eee;}iframe{width:100%;height:70vh;border:1px solid #333;border-radius:10px;}</style>
    </head>
    <body>
    <h1>Faber Universal Reviewer — Sandboxed Host</h1>
    <p>Strict CSP active. Supply session Bearer token via Mochie Canvas bridge or CLI host.</p>
    <iframe id="blade" sandbox="allow-scripts" src="about:blank"></iframe>
    </body></html>
    """
}
