import Darwin
import FaberProtocol
import Foundation
import Synchronization

// MARK: - Resumable Download Models

public enum DownloadState: String, Codable, Equatable, Sendable {
    case planned
    case downloading
    case paused
    case verifying
    case completed
    case failed
    case cancelled
}

public struct DownloadProgress: Codable, Equatable, Sendable {
    public let id: String
    public let platform: String
    public let url: String
    public let destinationPath: String
    public let partPath: String
    public let state: DownloadState
    public let bytesDownloaded: UInt64
    public let totalBytes: UInt64?
    public let speedBps: UInt64?
    public let etaSec: UInt64?
    public let resumedFromOffset: UInt64
    public let sha256: String?
    public let cacheHit: Bool
    public let error: String?

    public init(
        id: String,
        platform: String,
        url: String,
        destinationPath: String,
        partPath: String,
        state: DownloadState,
        bytesDownloaded: UInt64,
        totalBytes: UInt64? = nil,
        speedBps: UInt64? = nil,
        etaSec: UInt64? = nil,
        resumedFromOffset: UInt64 = 0,
        sha256: String? = nil,
        cacheHit: Bool = false,
        error: String? = nil
    ) {
        self.id = id
        self.platform = platform
        self.url = url
        self.destinationPath = destinationPath
        self.partPath = partPath
        self.state = state
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.speedBps = speedBps
        self.etaSec = etaSec
        self.resumedFromOffset = resumedFromOffset
        self.sha256 = sha256
        self.cacheHit = cacheHit
        self.error = error
    }

    public func asOnboardingDownloadState() -> OnboardingDownloadState {
        OnboardingDownloadState(
            id: id,
            platform: platform,
            state: state.rawValue,
            bytesDownloaded: bytesDownloaded,
            totalBytes: totalBytes,
            speedBps: speedBps,
            etaSec: etaSec,
            partPath: partPath,
            sha256: sha256
        )
    }
}

public struct DownloadRequest: Equatable, Sendable {
    public let id: String
    public let platform: String
    public let url: URL
    public let destinationURL: URL
    public let partDirectory: URL?
    public let expectedSHA256: String
    public let expectedTotalBytes: UInt64?
    public let minimumFreeBytes: UInt64
    public let resume: Bool
    public let dryRun: Bool
    public let allowedHosts: Set<String>?

    public init(
        id: String,
        platform: String,
        url: URL,
        destinationURL: URL,
        partDirectory: URL? = nil,
        expectedSHA256: String,
        expectedTotalBytes: UInt64? = nil,
        minimumFreeBytes: UInt64 = UInt64(TargetProvisioner.baselineHeadroomBytes),
        resume: Bool = true,
        dryRun: Bool = false,
        allowedHosts: Set<String>? = nil
    ) {
        self.id = id
        self.platform = platform
        self.url = url
        self.destinationURL = destinationURL.standardizedFileURL
        self.partDirectory = partDirectory?.standardizedFileURL
        self.expectedSHA256 = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.expectedTotalBytes = expectedTotalBytes
        self.minimumFreeBytes = minimumFreeBytes
        self.resume = resume
        self.dryRun = dryRun
        self.allowedHosts = allowedHosts.map { Set($0.map { $0.lowercased() }) }
    }
}

public enum DownloadError: Error, LocalizedError, Equatable, Sendable {
    case invalidID(String)
    case invalidSHA256(String)
    case insecureURL(String)
    case untrustedHost(String)
    case symlinkRefused(String)
    case insufficientDiskSpace(available: UInt64, required: UInt64)
    case checksumMismatch(expected: String, actual: String)
    case httpStatus(Int)
    case cancelled
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID(let id):
            "Invalid download identifier '\(id)'."
        case .invalidSHA256(let sha):
            "Expected a valid 64-character hex SHA-256 digest before downloading (got '\(sha)')."
        case .insecureURL(let url):
            "Refusing non-HTTPS download URL '\(url)'."
        case .untrustedHost(let host):
            "Refusing download from untrusted host '\(host)'."
        case .symlinkRefused(let path):
            "Refusing symlink path '\(path)'."
        case .insufficientDiskSpace(let available, let required):
            "Insufficient free disk space: \(available) bytes available, \(required) bytes required."
        case .checksumMismatch(let expected, let actual):
            "SHA-256 verification failed: expected \(expected), got \(actual). Corrupted .part file deleted."
        case .httpStatus(let code):
            "Download server returned HTTP \(code)."
        case .cancelled:
            "Download cancelled; partial .part file preserved for resume."
        case .ioFailed(let detail):
            "Download I/O failed: \(detail)"
        }
    }
}

/// Thread-safe cooperative cancellation token for resumable downloads.
public final class DownloadCancellationToken: Sendable {
    private let cancelled = Mutex(false)

    public init() {}

    public func cancel() {
        cancelled.withLock { $0 = true }
    }

    public var isCancelled: Bool {
        cancelled.withLock { $0 }
    }
}

public struct HTTPDownloadResponse: Equatable, Sendable {
    public let statusCode: Int
    public let contentLength: UInt64?
    public let contentRangeStart: UInt64?
    public let contentRangeTotal: UInt64?

    public init(
        statusCode: Int,
        contentLength: UInt64? = nil,
        contentRangeStart: UInt64? = nil,
        contentRangeTotal: UInt64? = nil
    ) {
        self.statusCode = statusCode
        self.contentLength = contentLength
        self.contentRangeStart = contentRangeStart
        self.contentRangeTotal = contentRangeTotal
    }

    /// Parses `bytes <start>-<end>/<total|*>`.
    public static func parseContentRange(_ header: String?) -> (start: UInt64?, total: UInt64?) {
        guard let header else { return (nil, nil) }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return (nil, nil) }
        let body = trimmed.dropFirst(6)
        let parts = body.split(separator: "/", maxSplits: 1).map(String.init)
        guard let rangePart = parts.first else { return (nil, nil) }
        let start = rangePart.split(separator: "-", maxSplits: 1).first.flatMap { UInt64($0) }
        let total = parts.count > 1 && parts[1] != "*" ? UInt64(parts[1]) : nil
        return (start, total)
    }
}

public protocol DownloadTransport: Sendable {
    func stream(
        url: URL,
        rangeStart: UInt64,
        cancellation: DownloadCancellationToken,
        onResponse: @escaping @Sendable (HTTPDownloadResponse) throws -> Void,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) throws
}

// MARK: - Default URLSession Streaming Range Transport

public final class URLSessionDownloadTransport: NSObject, DownloadTransport, @unchecked Sendable {
    public let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = timeoutSeconds
    }

    public func stream(
        url: URL,
        rangeStart: UInt64,
        cancellation: DownloadCancellationToken,
        onResponse: @escaping @Sendable (HTTPDownloadResponse) throws -> Void,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) throws {
        if cancellation.isCancelled { throw DownloadError.cancelled }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
        request.httpMethod = "GET"
        if rangeStart > 0 {
            request.setValue("bytes=\(rangeStart)-", forHTTPHeaderField: "Range")
        }

        let delegate = StreamDelegate(
            cancellation: cancellation,
            onResponse: onResponse,
            onChunk: onChunk
        )
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()
        defer { session.finishTasksAndInvalidate() }

        while delegate.semaphore.wait(timeout: .now() + 0.1) == .timedOut {
            if cancellation.isCancelled {
                delegate.recordError(DownloadError.cancelled)
                task.cancel()
            }
        }
        if let error = delegate.recordedError() {
            throw error
        }
    }

    private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        private let cancellation: DownloadCancellationToken
        private let onResponse: @Sendable (HTTPDownloadResponse) throws -> Void
        private let onChunk: @Sendable (Data) throws -> Void
        private let lock = NSLock()
        private var storedError: Error?

        init(
            cancellation: DownloadCancellationToken,
            onResponse: @escaping @Sendable (HTTPDownloadResponse) throws -> Void,
            onChunk: @escaping @Sendable (Data) throws -> Void
        ) {
            self.cancellation = cancellation
            self.onResponse = onResponse
            self.onChunk = onChunk
        }

        func recordError(_ error: Error) {
            lock.withLock {
                if storedError == nil { storedError = error }
            }
        }

        func recordedError() -> Error? {
            lock.withLock { storedError }
        }

        func urlSession(
            _ session: URLSession,
            dataTask: URLSessionDataTask,
            didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            if cancellation.isCancelled {
                recordError(DownloadError.cancelled)
                completionHandler(.cancel)
                return
            }
            guard let http = response as? HTTPURLResponse else {
                recordError(DownloadError.ioFailed("Expected HTTP response."))
                completionHandler(.cancel)
                return
            }
            let contentLength = http.value(forHTTPHeaderField: "Content-Length").flatMap { UInt64($0) }
            let range = HTTPDownloadResponse.parseContentRange(http.value(forHTTPHeaderField: "Content-Range"))
            let parsed = HTTPDownloadResponse(
                statusCode: http.statusCode,
                contentLength: contentLength,
                contentRangeStart: range.start,
                contentRangeTotal: range.total
            )
            do {
                try onResponse(parsed)
                completionHandler(.allow)
            } catch {
                recordError(error)
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if cancellation.isCancelled {
                recordError(DownloadError.cancelled)
                dataTask.cancel()
                return
            }
            do {
                try onChunk(data)
            } catch {
                recordError(error)
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                recordError(cancellation.isCancelled ? DownloadError.cancelled : error)
            }
            semaphore.signal()
        }
    }
}

// MARK: - Resumable Download Manager

/// Resumable HTTP `Range` downloader with `.part` staging, free-disk headroom check,
/// cooperative cancellation, detect-before-download SHA-256 short-circuit, and fail-closed
/// SHA-256 verification prior to atomic rename.
public struct ResumableDownloadManager: Sendable {
    public let transport: any DownloadTransport
    public let availableBytes: @Sendable (URL) -> UInt64

    public init(
        transport: any DownloadTransport = URLSessionDownloadTransport(),
        availableBytes: (@Sendable (URL) -> UInt64)? = nil
    ) {
        self.transport = transport
        self.availableBytes = availableBytes ?? { url in
            ResourceGovernor.availableCapacity(at: url) ?? 0
        }
    }

    public static func partURL(for request: DownloadRequest) -> URL {
        let dir = request.partDirectory
            ?? request.destinationURL.deletingLastPathComponent().appendingPathComponent(".downloads", isDirectory: true)
        return dir.appendingPathComponent("\(request.id).part", isDirectory: false)
    }

    public func download(
        _ request: DownloadRequest,
        cancellation: DownloadCancellationToken = DownloadCancellationToken(),
        onProgress: (@Sendable (DownloadProgress) -> Void)? = nil
    ) throws -> DownloadProgress {
        let id = request.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty,
              !id.hasPrefix("."),
              id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
            throw DownloadError.invalidID(request.id)
        }
        guard request.expectedSHA256.count == 64, request.expectedSHA256.allSatisfy(\.isHexDigit) else {
            throw DownloadError.invalidSHA256(request.expectedSHA256)
        }
        try Self.validateURL(request.url, allowedHosts: request.allowedHosts)

        let destination = request.destinationURL
        let part = Self.partURL(for: request)
        guard !Self.isSymlink(destination) else { throw DownloadError.symlinkRefused(destination.path) }
        guard !Self.isSymlink(part) else { throw DownloadError.symlinkRefused(part.path) }

        // Detect-before-download: short-circuit when destination already matches verified SHA-256.
        if FileManager.default.fileExists(atPath: destination.path),
           let existingDigest = try? TargetProvisioner.sha256File(destination),
           existingDigest == request.expectedSHA256 {
            let size = Self.fileSize(destination) ?? 0
            let progress = DownloadProgress(
                id: id,
                platform: request.platform,
                url: request.url.absoluteString,
                destinationPath: destination.path,
                partPath: part.path,
                state: .completed,
                bytesDownloaded: size,
                totalBytes: size,
                resumedFromOffset: size,
                sha256: existingDigest,
                cacheHit: true
            )
            onProgress?(progress)
            return progress
        }

        let existingPartSize = request.resume ? (Self.fileSize(part) ?? 0) : 0
        let effectiveResumeOffset: UInt64
        if let expected = request.expectedTotalBytes, existingPartSize > expected {
            effectiveResumeOffset = 0
        } else {
            effectiveResumeOffset = existingPartSize
        }

        // Preflight free disk space before creating or modifying files.
        let remaining = request.expectedTotalBytes.map { $0 > effectiveResumeOffset ? $0 - effectiveResumeOffset : 0 } ?? 0
        let requiredFree = remaining.addingReportingOverflow(request.minimumFreeBytes)
        let requiredBytes = requiredFree.overflow ? UInt64.max : requiredFree.partialValue
        let free = availableBytes(destination.deletingLastPathComponent())
        if free < requiredBytes {
            throw DownloadError.insufficientDiskSpace(available: free, required: requiredBytes)
        }

        if request.dryRun {
            let planned = DownloadProgress(
                id: id,
                platform: request.platform,
                url: request.url.absoluteString,
                destinationPath: destination.path,
                partPath: part.path,
                state: .planned,
                bytesDownloaded: effectiveResumeOffset,
                totalBytes: request.expectedTotalBytes,
                resumedFromOffset: effectiveResumeOffset
            )
            onProgress?(planned)
            return planned
        }

        if cancellation.isCancelled {
            let cancelled = DownloadProgress(
                id: id,
                platform: request.platform,
                url: request.url.absoluteString,
                destinationPath: destination.path,
                partPath: part.path,
                state: .cancelled,
                bytesDownloaded: effectiveResumeOffset,
                totalBytes: request.expectedTotalBytes,
                resumedFromOffset: effectiveResumeOffset,
                error: DownloadError.cancelled.localizedDescription
            )
            onProgress?(cancelled)
            throw DownloadError.cancelled
        }

        let fm = FileManager.default
        try fm.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)

        final class TransferState: @unchecked Sendable {
            let lock = NSLock()
            var handle: FileHandle?
            var bytesWritten: UInt64
            var totalBytes: UInt64?
            var resumedFrom: UInt64
            var skipBody = false
            let startedAt = ContinuousClock.now
            init(initialBytes: UInt64, totalBytes: UInt64?) {
                self.bytesWritten = initialBytes
                self.totalBytes = totalBytes
                self.resumedFrom = initialBytes
            }
        }
        let state = TransferState(initialBytes: effectiveResumeOffset, totalBytes: request.expectedTotalBytes)
        defer {
            state.lock.withLock {
                try? state.handle?.close()
                state.handle = nil
            }
        }

        do {
            try transport.stream(
                url: request.url,
                rangeStart: effectiveResumeOffset,
                cancellation: cancellation,
                onResponse: { response in
                    if cancellation.isCancelled { throw DownloadError.cancelled }
                    try state.lock.withLock {
                        let localFM = FileManager.default
                        switch response.statusCode {
                        case 200:
                            // Server ignored Range or starting fresh: truncate and write from offset 0.
                            localFM.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600])
                            state.handle = try FileHandle(forWritingTo: part)
                            state.bytesWritten = 0
                            state.resumedFrom = 0
                            state.totalBytes = response.contentLength ?? request.expectedTotalBytes
                        case 206:
                            if let rangeStart = response.contentRangeStart, rangeStart != effectiveResumeOffset {
                                throw DownloadError.ioFailed("Server Content-Range start \(rangeStart) did not match requested offset \(effectiveResumeOffset).")
                            }
                            if !localFM.fileExists(atPath: part.path) {
                                localFM.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600])
                            }
                            let fh = try FileHandle(forWritingTo: part)
                            try fh.seekToEnd()
                            state.handle = fh
                            state.bytesWritten = effectiveResumeOffset
                            state.resumedFrom = effectiveResumeOffset
                            state.totalBytes = response.contentRangeTotal
                                ?? response.contentLength.map { effectiveResumeOffset + $0 }
                                ?? request.expectedTotalBytes
                        case 416:
                            // Already complete if existing .part size matches expected total; verify SHA below.
                            if let expected = request.expectedTotalBytes, effectiveResumeOffset == expected {
                                state.skipBody = true
                            } else {
                                throw DownloadError.httpStatus(416)
                            }
                        default:
                            throw DownloadError.httpStatus(response.statusCode)
                        }
                    }
                    let snapshot = state.lock.withLock { (state.bytesWritten, state.totalBytes, state.resumedFrom) }
                    onProgress?(DownloadProgress(
                        id: id,
                        platform: request.platform,
                        url: request.url.absoluteString,
                        destinationPath: destination.path,
                        partPath: part.path,
                        state: .downloading,
                        bytesDownloaded: snapshot.0,
                        totalBytes: snapshot.1,
                        resumedFromOffset: snapshot.2
                    ))
                },
                onChunk: { chunk in
                    if cancellation.isCancelled { throw DownloadError.cancelled }
                    guard !chunk.isEmpty else { return }
                    let metrics: (UInt64, UInt64?, UInt64, UInt64?, UInt64?) = try state.lock.withLock {
                        if state.skipBody { return (state.bytesWritten, state.totalBytes, state.resumedFrom, nil, nil) }
                        guard let fh = state.handle else {
                            throw DownloadError.ioFailed("Download stream delivered bytes before HTTP response headers.")
                        }
                        try fh.write(contentsOf: chunk)
                        state.bytesWritten += UInt64(chunk.count)
                        let elapsed = state.startedAt.duration(to: .now)
                        let seconds = max(0.001, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
                        let delta = state.bytesWritten > state.resumedFrom ? state.bytesWritten - state.resumedFrom : 0
                        let bps = UInt64(Double(delta) / seconds)
                        let eta: UInt64? = state.totalBytes.flatMap { total in
                            guard bps > 0, total > state.bytesWritten else { return nil }
                            return (total - state.bytesWritten) / bps
                        }
                        return (state.bytesWritten, state.totalBytes, state.resumedFrom, bps, eta)
                    }
                    onProgress?(DownloadProgress(
                        id: id,
                        platform: request.platform,
                        url: request.url.absoluteString,
                        destinationPath: destination.path,
                        partPath: part.path,
                        state: .downloading,
                        bytesDownloaded: metrics.0,
                        totalBytes: metrics.1,
                        speedBps: metrics.3,
                        etaSec: metrics.4,
                        resumedFromOffset: metrics.2
                    ))
                }
            )
        } catch DownloadError.cancelled {
            let snapshot = state.lock.withLock { (state.bytesWritten, state.totalBytes, state.resumedFrom) }
            onProgress?(DownloadProgress(
                id: id,
                platform: request.platform,
                url: request.url.absoluteString,
                destinationPath: destination.path,
                partPath: part.path,
                state: .cancelled,
                bytesDownloaded: snapshot.0,
                totalBytes: snapshot.1,
                resumedFromOffset: snapshot.2,
                error: DownloadError.cancelled.localizedDescription
            ))
            throw DownloadError.cancelled
        }

        state.lock.withLock {
            try? state.handle?.synchronize()
            try? state.handle?.close()
            state.handle = nil
        }

        if cancellation.isCancelled {
            throw DownloadError.cancelled
        }

        let finalSnapshot = state.lock.withLock { (state.bytesWritten, state.totalBytes, state.resumedFrom) }
        onProgress?(DownloadProgress(
            id: id,
            platform: request.platform,
            url: request.url.absoluteString,
            destinationPath: destination.path,
            partPath: part.path,
            state: .verifying,
            bytesDownloaded: finalSnapshot.0,
            totalBytes: finalSnapshot.1,
            resumedFromOffset: finalSnapshot.2
        ))

        // Fail-closed SHA-256 verification before promoting .part into destination.
        let actualSHA = try TargetProvisioner.sha256File(part)
        guard actualSHA == request.expectedSHA256 else {
            try? fm.removeItem(at: part)
            let err = DownloadError.checksumMismatch(expected: request.expectedSHA256, actual: actualSHA)
            onProgress?(DownloadProgress(
                id: id,
                platform: request.platform,
                url: request.url.absoluteString,
                destinationPath: destination.path,
                partPath: part.path,
                state: .failed,
                bytesDownloaded: finalSnapshot.0,
                totalBytes: finalSnapshot.1,
                resumedFromOffset: finalSnapshot.2,
                error: err.localizedDescription
            ))
            throw err
        }

        // Atomic move into destination + write sidecar digest.
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: part)
        } else {
            try fm.moveItem(at: part, to: destination)
        }
        _ = chmod(destination.path, 0o644)
        let sidecarURL = URL(fileURLWithPath: destination.path + ".sha256")
        try Data("\(actualSHA)  \(destination.lastPathComponent)\n".utf8).write(to: sidecarURL, options: .atomic)
        _ = chmod(sidecarURL.path, 0o644)

        let completedSize = Self.fileSize(destination) ?? finalSnapshot.0
        let completed = DownloadProgress(
            id: id,
            platform: request.platform,
            url: request.url.absoluteString,
            destinationPath: destination.path,
            partPath: part.path,
            state: .completed,
            bytesDownloaded: completedSize,
            totalBytes: completedSize,
            resumedFromOffset: finalSnapshot.2,
            sha256: actualSHA
        )
        onProgress?(completed)
        return completed
    }

    // MARK: - Helpers

    private static func validateURL(_ url: URL, allowedHosts: Set<String>?) throws {
        guard let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased(), !host.isEmpty else {
            throw DownloadError.insecureURL(url.absoluteString)
        }
        let isLoopback = WarmGuestPOSIX.isLoopbackHost(host)
        if scheme != "https" && !(scheme == "http" && isLoopback) {
            throw DownloadError.insecureURL(url.absoluteString)
        }
        if let allowedHosts, !allowedHosts.contains(host) {
            throw DownloadError.untrustedHost(host)
        }
    }

    private static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func fileSize(_ url: URL) -> UInt64? {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }
        return st.st_size >= 0 ? UInt64(st.st_size) : nil
    }
}
