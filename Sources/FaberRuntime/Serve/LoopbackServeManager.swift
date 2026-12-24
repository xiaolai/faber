import Darwin
import FaberProtocol
import Foundation
import Synchronization

public enum LoopbackServeError: Error, LocalizedError, Equatable, Sendable {
    case invalidConfiguration(String)
    case unsafePath(String)
    case executableNotFound(String)
    case bindFailed(Int32)
    case earlyExit(code: Int32, stderr: String)
    case readinessTimeout(url: String, timeoutMs: Int, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration(let msg): return msg
        case .unsafePath(let path): return "Static serve path escapes project root or is invalid: '\(path)'."
        case .executableNotFound(let name): return "Serve executable '\(name)' was not found on PATH."
        case .bindFailed(let code): return "Failed to bind loopback server on 127.0.0.1 (errno \(code))."
        case .earlyExit(let code, let stderr):
            return stderr.isEmpty
                ? "Serve process exited early with code \(code)."
                : "Serve process exited early with code \(code): \(stderr)"
        case .readinessTimeout(let url, let timeoutMs, let stderr):
            return stderr.isEmpty
                ? "Loopback server did not respond at \(url) within \(timeoutMs)ms."
                : "Loopback server did not respond at \(url) within \(timeoutMs)ms: \(stderr)"
        }
    }
}

public struct ManagedServeHandle: Equatable, Sendable {
    public let targetID: String
    public let url: String
    public let host: String
    public let port: Int
    public let pid: Int32?
    public let isStatic: Bool
    public let stopOnClose: Bool
}

/// Strictly loopback-bound (`127.0.0.1`) HTTP static server + managed argv subprocess lifecycle helper.
/// Zero `/bin/sh -c` execution; path containment enforced via `realpath`; deterministic teardown on `stop`/`stopAll`.
public final class LoopbackServeManager: Sendable {
    private enum Entry {
        case staticServer(StaticLoopbackServer, ManagedServeHandle)
        case processServer(Process, ManagedServeHandle)
    }

    private final class StderrBuffer: Sendable {
        private let data = Mutex<Data>(Data())

        func append(_ chunk: Data) {
            data.withLock { buf in
                buf.append(chunk)
                if buf.count > 2048 {
                    buf = Data(buf.suffix(2048))
                }
            }
        }

        func snapshot() -> Data {
            data.withLock { $0 }
        }
    }

    private let entries = Mutex<[String: Entry]>([:])

    public init() {}

    deinit {
        stopAll()
    }

    public func activeHandles() -> [ManagedServeHandle] {
        entries.withLock { map in
            map.values.map { entry in
                switch entry {
                case .staticServer(_, let handle), .processServer(_, let handle):
                    return handle
                }
            }.sorted { $0.targetID < $1.targetID }
        }
    }

    /// Starts a declared `FaberManifest.Serve` hook bound strictly to `127.0.0.1`.
    public func start(
        targetID: String,
        serve: FaberManifest.Serve,
        repoRoot: URL,
        preferredPort: Int? = nil
    ) throws -> ManagedServeHandle {
        stop(targetID: targetID)
        let resolvedRoot = repoRoot.resolvingSymlinksInPath().standardizedFileURL
        guard let executable = serve.argv.first, !executable.isEmpty else {
            throw LoopbackServeError.invalidConfiguration("serve.argv must not be empty.")
        }
        if let ready = serve.readyUrl, !Self.isLoopbackHTTPURL(ready) {
            throw LoopbackServeError.invalidConfiguration("serve.readyUrl must be an http:// loopback URL (127.0.0.1, localhost, or [::1]).")
        }

        let stopOnClose = serve.stopOnClose ?? true
        if executable == FaberManifest.Serve.staticSentinel {
            guard serve.argv.count == 2 else {
                throw LoopbackServeError.invalidConfiguration("Static serve requires [\"__faber_static__\", \"<relative-dir>\"].")
            }
            let dirURL = try Self.resolveContainedDirectory(relativePath: serve.argv[1], under: resolvedRoot)
            let requestedPort = preferredPort ?? Self.portFromURL(serve.readyUrl) ?? 0
            let server = try StaticLoopbackServer(rootDirectory: dirURL, requestedPort: requestedPort)
            let url = "http://127.0.0.1:\(server.port)"
            let handle = ManagedServeHandle(
                targetID: targetID,
                url: url,
                host: "127.0.0.1",
                port: server.port,
                pid: nil,
                isStatic: true,
                stopOnClose: stopOnClose
            )
            entries.withLock { $0[targetID] = .staticServer(server, handle) }
            return handle
        }

        let workingDir: URL
        if let cwd = serve.cwd, !cwd.isEmpty {
            workingDir = try Self.resolveContainedDirectory(relativePath: cwd, under: resolvedRoot)
        } else {
            workingDir = resolvedRoot
        }
        guard let resolvedExecutable = Self.resolveExecutable(executable, workingDir: workingDir) else {
            throw LoopbackServeError.executableNotFound(executable)
        }
        let process = Process()
        let stderrPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: resolvedExecutable)
        process.arguments = Array(serve.argv.dropFirst())
        process.currentDirectoryURL = workingDir
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderrPipe
        let stderrTail = StderrBuffer()
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            stderrTail.append(chunk)
        }
        do {
            try process.run()
        } catch {
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            throw LoopbackServeError.invalidConfiguration("Failed to launch '\(executable)': \(error.localizedDescription)")
        }
        try? stderrPipe.fileHandleForWriting.close()

        let timeoutMs = serve.startupTimeoutMs ?? 15_000
        let targetURL = serve.readyUrl ?? preferredPort.map { "http://127.0.0.1:\($0)/" }
        if let targetURL {
            do {
                try Self.waitForLoopbackReady(
                    urlString: targetURL,
                    process: process,
                    timeoutMs: timeoutMs,
                    stderrTail: stderrTail
                )
            } catch {
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                try? stderrPipe.fileHandleForReading.close()
                Self.terminateProcess(process)
                throw error
            }
        }

        let port = Self.portFromURL(targetURL) ?? preferredPort ?? 0
        let canonicalURL = targetURL ?? "http://127.0.0.1:\(port)"
        let handle = ManagedServeHandle(
            targetID: targetID,
            url: canonicalURL,
            host: "127.0.0.1",
            port: port,
            pid: process.processIdentifier,
            isStatic: false,
            stopOnClose: stopOnClose
        )
        entries.withLock { $0[targetID] = .processServer(process, handle) }
        return handle
    }

    public func stop(targetID: String) {
        let removed = entries.withLock { $0.removeValue(forKey: targetID) }
        guard let removed else { return }
        switch removed {
        case .staticServer(let server, _):
            server.stop()
        case .processServer(let process, _):
            Self.terminateProcess(process)
        }
    }

    public func stopAll() {
        let snapshot = entries.withLock { map -> [Entry] in
            let all = Array(map.values)
            map.removeAll()
            return all
        }
        for entry in snapshot {
            switch entry {
            case .staticServer(let server, _):
                server.stop()
            case .processServer(let process, _):
                Self.terminateProcess(process)
            }
        }
    }

    // MARK: - Helpers

    public static func isLoopbackHTTPURL(_ raw: String) -> Bool {
        guard let components = URLComponents(string: raw),
              components.scheme?.lowercased() == "http",
              let host = components.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased() else {
            return false
        }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    static func resolveContainedDirectory(relativePath: String, under root: URL) throws -> URL {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.contains("\\"),
              !relativePath.contains("\0") else {
            throw LoopbackServeError.unsafePath(relativePath)
        }
        let segments = relativePath.split(separator: "/").map(String.init)
        guard !segments.contains("..") else {
            throw LoopbackServeError.unsafePath(relativePath)
        }
        let candidate = root.appendingPathComponent(relativePath, isDirectory: true)
        guard let realRootCStr = realpath(root.path, nil) else {
            throw LoopbackServeError.unsafePath(relativePath)
        }
        defer { free(realRootCStr) }
        let realRoot = String(cString: realRootCStr)
        guard let realTargetCStr = realpath(candidate.path, nil) else {
            throw LoopbackServeError.unsafePath(relativePath)
        }
        defer { free(realTargetCStr) }
        let realTarget = String(cString: realTargetCStr)
        guard realTarget == realRoot || realTarget.hasPrefix(realRoot + "/") else {
            throw LoopbackServeError.unsafePath(relativePath)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: realTarget, isDirectory: &isDir), isDir.boolValue else {
            throw LoopbackServeError.unsafePath(relativePath)
        }
        return URL(fileURLWithPath: realTarget, isDirectory: true)
    }

    private static func resolveExecutable(_ raw: String, workingDir: URL) -> String? {
        let fm = FileManager.default
        if raw.hasPrefix("/") {
            return fm.isExecutableFile(atPath: raw) ? raw : nil
        }
        if raw.contains("/") {
            let candidate = workingDir.appendingPathComponent(raw).standardizedFileURL.path
            return fm.isExecutableFile(atPath: candidate) ? candidate : nil
        }
        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        for dir in pathEnv.split(separator: ":") {
            let candidate = "\(dir)/\(raw)"
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    private static func portFromURL(_ raw: String?) -> Int? {
        guard let raw, let components = URLComponents(string: raw), let port = components.port, (1...65535).contains(port) else {
            return nil
        }
        return port
    }

    private static func waitForLoopbackReady(
        urlString: String,
        process: Process,
        timeoutMs: Int,
        stderrTail: StderrBuffer
    ) throws {
        guard let url = URL(string: urlString) else {
            throw LoopbackServeError.invalidConfiguration("Invalid readyUrl: \(urlString)")
        }
        let deadline = Date().addingTimeInterval(Double(max(100, timeoutMs)) / 1000.0)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 0.4
        config.timeoutIntervalForResource = 0.5
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        while Date() < deadline {
            if !process.isRunning {
                let err = redactedTail(stderrTail)
                throw LoopbackServeError.earlyExit(code: process.terminationStatus, stderr: err)
            }
            let sem = DispatchSemaphore(value: 0)
            final class StatusBox: @unchecked Sendable { var ready = false }
            let box = StatusBox()
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 0.4)
            request.httpMethod = "GET"
            let task = session.dataTask(with: request) { _, response, error in
                defer { sem.signal() }
                if error == nil, let http = response as? HTTPURLResponse, (200..<500).contains(http.statusCode) {
                    box.ready = true
                }
            }
            task.resume()
            if sem.wait(timeout: .now() + 0.5) != .success {
                task.cancel()
            }
            if box.ready { return }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw LoopbackServeError.readinessTimeout(
            url: urlString,
            timeoutMs: timeoutMs,
            stderr: redactedTail(stderrTail)
        )
    }

    private static func redactedTail(_ buffer: StderrBuffer) -> String {
        let data = buffer.snapshot()
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }
        return FaberLogRedactor().logField(raw, maxBytes: 1024)
    }

    private static func terminateProcess(_ process: Process) {
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(1.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if process.isRunning {
            _ = kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
    }
}

/// Pure POSIX loopback-only (`127.0.0.1`) static file HTTP server (zero external Node dependency).
final class StaticLoopbackServer: Sendable {
    let port: Int
    private let listenFD: Int32
    private let rootPath: String
    private let stopped = Mutex(false)
    private let queue = DispatchQueue(label: "faber.static-loopback-serve", attributes: .concurrent)

    init(rootDirectory: URL, requestedPort: Int = 0) throws {
        guard let real = realpath(rootDirectory.path, nil) else {
            throw LoopbackServeError.unsafePath(rootDirectory.path)
        }
        defer { free(real) }
        self.rootPath = String(cString: real)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw LoopbackServeError.bindFailed(errno)
        }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: requestedPort)).bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw LoopbackServeError.bindFailed(err)
        }
        guard Darwin.listen(fd, 32) == 0 else {
            let err = errno
            Darwin.close(fd)
            throw LoopbackServeError.bindFailed(err)
        }

        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameOK = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &boundLen)
            }
        }
        guard nameOK == 0 else {
            let err = errno
            Darwin.close(fd)
            throw LoopbackServeError.bindFailed(err)
        }
        self.listenFD = fd
        self.port = Int(UInt16(bigEndian: bound.sin_port))
        startAcceptLoop()
    }

    deinit {
        stop()
    }

    func stop() {
        let shouldClose = stopped.withLock { flag -> Bool in
            if flag { return false }
            flag = true
            return true
        }
        guard shouldClose else { return }
        _ = Darwin.shutdown(listenFD, SHUT_RDWR)
        _ = Darwin.close(listenFD)
    }

    private func startAcceptLoop() {
        let fd = listenFD
        let root = rootPath
        queue.async { [weak self] in
            while let self, !self.stopped.withLock({ $0 }) {
                var clientAddr = sockaddr_storage()
                var clientLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.accept(fd, $0, &clientLen)
                    }
                }
                if clientFD < 0 {
                    if self.stopped.withLock({ $0 }) { break }
                    if errno == EINTR { continue }
                    break
                }
                Self.handleClient(fd: clientFD, rootPath: root)
            }
        }
    }

    private static func handleClient(fd: Int32, rootPath: String) {
        defer { Darwin.close(fd) }
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var buf = [UInt8](repeating: 0, count: 4096)
        let received = Darwin.recv(fd, &buf, buf.count, 0)
        guard received > 0 else { return }
        let requestText = String(decoding: buf.prefix(received), as: UTF8.self)
        guard let firstLine = requestText.split(separator: "\r\n", maxSplits: 1).first else {
            sendResponse(fd: fd, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8), headOnly: false)
            return
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(fd: fd, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Bad Request".utf8), headOnly: false)
            return
        }
        let method = String(parts[0])
        guard method == "GET" || method == "HEAD" else {
            sendResponse(fd: fd, status: "405 Method Not Allowed", contentType: "text/plain; charset=utf-8", body: Data("Method Not Allowed".utf8), headOnly: false)
            return
        }
        let rawTarget = String(parts[1])
        let pathOnly = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? "/"
        guard let decoded = pathOnly.removingPercentEncoding else {
            sendResponse(fd: fd, status: "400 Bad Request", contentType: "text/plain; charset=utf-8", body: Data("Invalid URL".utf8), headOnly: method == "HEAD")
            return
        }
        guard !decoded.contains("\0"), !decoded.contains("\\") else {
            sendResponse(fd: fd, status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Forbidden".utf8), headOnly: method == "HEAD")
            return
        }
        let relative = decoded == "/" ? "index.html" : String(decoded.drop(while: { $0 == "/" }))
        if relative.split(separator: "/").contains("..") {
            sendResponse(fd: fd, status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Forbidden".utf8), headOnly: method == "HEAD")
            return
        }

        let resolved = resolveFile(relative: relative, under: rootPath)
            ?? (relative.contains(".") ? nil : resolveFile(relative: "index.html", under: rootPath))
        guard let filePath = resolved,
              let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)) else {
            sendResponse(fd: fd, status: "404 Not Found", contentType: "text/plain; charset=utf-8", body: Data("Not Found".utf8), headOnly: method == "HEAD")
            return
        }
        let mime = contentType(for: URL(fileURLWithPath: filePath).pathExtension.lowercased())
        sendResponse(fd: fd, status: "200 OK", contentType: mime, body: data, headOnly: method == "HEAD")
    }

    private static func resolveFile(relative: String, under rootPath: String) -> String? {
        let candidate = (rootPath as NSString).appendingPathComponent(relative)
        guard let real = realpath(candidate, nil) else { return nil }
        defer { free(real) }
        var resolved = String(cString: real)
        guard resolved == rootPath || resolved.hasPrefix(rootPath + "/") else { return nil }
        var st = stat()
        guard stat(resolved, &st) == 0 else { return nil }
        if (st.st_mode & S_IFMT) == S_IFDIR {
            let indexPath = (resolved as NSString).appendingPathComponent("index.html")
            guard let realIndex = realpath(indexPath, nil) else { return nil }
            defer { free(realIndex) }
            resolved = String(cString: realIndex)
            guard resolved.hasPrefix(rootPath + "/"), stat(resolved, &st) == 0 else { return nil }
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return resolved
    }

    private static func sendResponse(fd: Int32, status: String, contentType: String, body: Data, headOnly: Bool) {
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n\r\n"
        let headerData = Data(header.utf8)
        writeAll(fd: fd, data: headerData)
        if !headOnly && !body.isEmpty {
            writeAll(fd: fd, data: body)
        }
    }

    private static func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = Darwin.send(fd, base.advanced(by: sent), raw.count - sent, MSG_NOSIGNAL_COMPAT)
                if n > 0 { sent += n }
                else if n < 0 && errno == EINTR { continue }
                else { break }
            }
        }
    }

    private static let MSG_NOSIGNAL_COMPAT: Int32 = 0

    private static func contentType(for ext: String) -> String {
        switch ext {
        case "html", "htm": "text/html; charset=utf-8"
        case "css": "text/css; charset=utf-8"
        case "js", "mjs": "application/javascript; charset=utf-8"
        case "json": "application/json; charset=utf-8"
        case "svg": "image/svg+xml"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "webp": "image/webp"
        case "ico": "image/x-icon"
        case "woff2": "font/woff2"
        case "wasm": "application/wasm"
        default: "application/octet-stream"
        }
    }
}
