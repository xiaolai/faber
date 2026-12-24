import FaberRust
import Foundation

// MARK: - Official Microsoft Windows 11 ARM64 ISO Resolution Models

/// Machine-readable receipt for a verified official Microsoft Windows 11 ARM64 ISO resolution.
public struct WindowsISOResolution: Codable, Equatable, Hashable, Sendable {
    public let edition: String
    public let architecture: String
    public let locale: String
    public let sourcePageURL: String
    public let fwlinkURL: String
    public let downloadURL: String
    public let fileName: String
    public let contentLength: Int64?
    public let contentType: String?
    public let etag: String?
    public let lastModified: String?
    public let httpStatus: Int
    public let verifiedOfficialMicrosoftHost: Bool

    public init(
        edition: String,
        architecture: String = "arm64",
        locale: String = "en-US",
        sourcePageURL: String,
        fwlinkURL: String,
        downloadURL: String,
        fileName: String,
        contentLength: Int64? = nil,
        contentType: String? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        httpStatus: Int = 200,
        verifiedOfficialMicrosoftHost: Bool = true
    ) {
        self.edition = edition
        self.architecture = architecture
        self.locale = locale
        self.sourcePageURL = sourcePageURL
        self.fwlinkURL = fwlinkURL
        self.downloadURL = downloadURL
        self.fileName = fileName
        self.contentLength = contentLength
        self.contentType = contentType
        self.etag = etag
        self.lastModified = lastModified
        self.httpStatus = httpStatus
        self.verifiedOfficialMicrosoftHost = verifiedOfficialMicrosoftHost
    }
}

/// Minimal HTTP response model used by `WindowsISOHTTPTransport`.
public struct WindowsISOHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let finalURL: URL
    public let headers: [String: String]
    public let body: Data

    public init(
        statusCode: Int,
        finalURL: URL,
        headers: [String: String] = [:],
        body: Data = Data()
    ) {
        self.statusCode = statusCode
        self.finalURL = finalURL
        self.headers = headers
        self.body = body
    }

    public func header(_ name: String) -> String? {
        let target = name.lowercased()
        for (key, value) in headers where key.lowercased() == target {
            return value
        }
        return nil
    }
}

/// Injectable HTTP transport so unit tests can verify resolution, host pinning, and download caching
/// deterministically without hitting the network or downloading 5 GB ISOs.
public protocol WindowsISOHTTPTransport: Sendable {
    func get(url: URL, headers: [String: String]) throws -> WindowsISOHTTPResponse
    func head(url: URL, headers: [String: String]) throws -> WindowsISOHTTPResponse
    func download(url: URL, headers: [String: String], to destinationURL: URL) throws
}

/// Default `URLSession`-backed transport for official Microsoft Windows 11 ARM64 ISO discovery & download.
public struct URLSessionWindowsISOTransport: WindowsISOHTTPTransport {
    public let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = max(5, timeoutSeconds)
    }

    public func get(url: URL, headers: [String: String]) throws -> WindowsISOHTTPResponse {
        try performRequest(url: url, method: "GET", headers: headers)
    }

    public func head(url: URL, headers: [String: String]) throws -> WindowsISOHTTPResponse {
        try performRequest(url: url, method: "HEAD", headers: headers)
    }

    public func download(url: URL, headers: [String: String], to destinationURL: URL) throws {
        let fm = FileManager.default
        let parentDir = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        let partURL = destinationURL.appendingPathExtension("part")
        // Use curl with resume support (-C -) for reliable multi-GB ISO streaming when available;
        // fall back to URLSession downloadTask if /usr/bin/curl is absent.
        if fm.isExecutableFile(atPath: "/usr/bin/curl") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            var args: [String] = [
                "-fSL",
                "--retry", "3",
                "--retry-delay", "2",
                "-C", "-",
                "-o", partURL.path,
            ]
            for (k, v) in headers.sorted(by: { $0.key < $1.key }) {
                args.append(contentsOf: ["-H", "\(k): \(v)"])
            }
            args.append(url.absoluteString)
            process.arguments = args

            let errPipe = Pipe()
            let outPipe = Pipe()
            process.standardError = errPipe
            process.standardOutput = outPipe
            defer {
                try? errPipe.fileHandleForReading.close()
                try? errPipe.fileHandleForWriting.close()
                try? outPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
            }
            do {
                try process.run()
                try? errPipe.fileHandleForWriting.close()
                try? outPipe.fileHandleForWriting.close()
                process.waitUntilExit()
            } catch {
                throw LiveRuntimeError.ioFailed("Failed launching curl to download Windows 11 ARM64 ISO: \(error.localizedDescription)")
            }
            if process.terminationStatus != 0 {
                let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                throw LiveRuntimeError.ioFailed(
                    "Windows 11 ARM64 ISO download failed (curl exit \(process.terminationStatus)): \(stderr)"
                )
            }
            _ = try? fm.removeItem(at: destinationURL)
            try fm.moveItem(at: partURL, to: destinationURL)
            return
        }

        let semaphore = DispatchSemaphore(value: 0)
        final class DownloadBox: @unchecked Sendable {
            var tempURL: URL?
            var response: URLResponse?
            var error: Error?
        }
        let box = DownloadBox()
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3600)
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        let task = URLSession.shared.downloadTask(with: request) { tempURL, response, error in
            box.tempURL = tempURL
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        semaphore.wait()

        if let err = box.error {
            throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO download failed: \(err.localizedDescription)")
        }
        if let http = box.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO download returned HTTP \(http.statusCode).")
        }
        guard let tempURL = box.tempURL else {
            throw LiveRuntimeError.ioFailed("Windows 11 ARM64 ISO download did not produce a temporary file.")
        }
        _ = try? fm.removeItem(at: partURL)
        try fm.moveItem(at: tempURL, to: partURL)

        _ = try? fm.removeItem(at: destinationURL)
        try fm.moveItem(at: partURL, to: destinationURL)
    }

    private func performRequest(
        url: URL,
        method: String,
        headers: [String: String]
    ) throws -> WindowsISOHTTPResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeoutSeconds)
        request.httpMethod = method
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }

        let semaphore = DispatchSemaphore(value: 0)
        final class ResponseBox: @unchecked Sendable {
            var data: Data?
            var response: URLResponse?
            var error: Error?
        }
        let box = ResponseBox()

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        let waitResult = semaphore.wait(timeout: .now() + timeoutSeconds + 5)
        if waitResult == .timedOut {
            task.cancel()
            throw LiveRuntimeError.ioFailed("Timed out contacting official Microsoft download endpoint (\(url.host ?? url.absoluteString)).")
        }
        if let err = box.error {
            throw LiveRuntimeError.ioFailed("Failed contacting Microsoft download endpoint: \(err.localizedDescription)")
        }
        guard let http = box.response as? HTTPURLResponse else {
            throw LiveRuntimeError.ioFailed("Unexpected non-HTTP response from Microsoft download endpoint.")
        }
        var headerMap: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headerMap[String(describing: k)] = String(describing: v)
        }
        return WindowsISOHTTPResponse(
            statusCode: http.statusCode,
            finalURL: http.url ?? url,
            headers: headerMap,
            body: box.data ?? Data()
        )
    }
}

// MARK: - WindowsISOResolver

/// Resolves and downloads official Microsoft Windows 11 ARM64 evaluation ISOs directly from
/// Microsoft's public Evaluation Center (`go.microsoft.com/fwlink` -> `*.download.prss.microsoft.com`)
/// without relying on third-party mirrors or bypassing any anti-bot/CAPTCHA gates.
public struct WindowsISOResolver: Sendable {
    public static let defaultEdition = "Windows 11 IoT Enterprise LTSC Evaluation (ARM64)"
    public static let officialEvalCenterPageURL = URL(
        string: "https://www.microsoft.com/en-us/evalcenter/download-windows-11-iot-enterprise-ltsc-eval"
    )!
    public static let fallbackOfficialARM64FwlinkURL = URL(
        string: "https://go.microsoft.com/fwlink/?linkid=2269595&clcid=0x409&culture=en-us&country=us"
    )!

    public static let defaultRequestHeaders: [String: String] = [
        "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        "Accept-Language": "en-US,en;q=0.9",
    ]

    public let transport: any WindowsISOHTTPTransport

    public init(transport: any WindowsISOHTTPTransport = URLSessionWindowsISOTransport()) {
        self.transport = transport
    }

    /// Strict allowlist of official Microsoft CDN hosts for Windows ISO delivery.
    public static func isTrustedMicrosoftDownloadHost(_ host: String) -> Bool {
        !host.utf8.contains(0) && faber_provision_microsoft_v1(host, 1, true)
    }

    /// Extracts the official ARM64 ISO `go.microsoft.com/fwlink` URL from Microsoft's Evaluation Center HTML.
    public static func parseARM64FwlinkFromEvalCenterHTML(_ html: String) -> URL? {
        // Match <a ...> tags that carry both an ARM64 aria-label/text and a go.microsoft.com/fwlink href.
        let patterns = [
            #"aria-label="([^"]*ARM64[^"]*)"[^>]*href="(https://go\.microsoft\.com/fwlink[^"]+)""#,
            #"href="(https://go\.microsoft\.com/fwlink[^"]+)"[^>]*aria-label="([^"]*ARM64[^"]*)""#,
        ]
        for (idx, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            let matches = regex.matches(in: html, options: [], range: range)
            for match in matches {
                let urlGroup = (idx == 0) ? 2 : 1
                guard let urlRange = Range(match.range(at: urlGroup), in: html) else { continue }
                let raw = String(html[urlRange])
                    .replacingOccurrences(of: "&amp;", with: "&")
                    .replacingOccurrences(of: "&#61;", with: "=")
                if let url = URL(string: raw),
                   let host = url.host,
                   faber_provision_microsoft_v1(host, 2, url.scheme?.lowercased() == "https")
                {
                    return url
                }
            }
        }
        return nil
    }

    /// Resolves Microsoft's official Windows 11 ARM64 ISO URL via live HTTP HEAD verification.
    public func resolveOfficialARM64ISO(locale: String = "en-US") throws -> WindowsISOResolution {
        var fwlinkURL = Self.fallbackOfficialARM64FwlinkURL

        // Best-effort live discovery from Microsoft's official Eval Center page so fwlink rotations
        // are picked up automatically; falls back cleanly to Microsoft's permanent fwlink if needed.
        if let pageResp = try? transport.get(url: Self.officialEvalCenterPageURL, headers: Self.defaultRequestHeaders),
           faber_provision_http_v1(pageResp.statusCode, true),
           let html = String(data: pageResp.body, encoding: .utf8),
           let discovered = Self.parseARM64FwlinkFromEvalCenterHTML(html)
        {
            fwlinkURL = discovered
        }

        let headHeaders = ["User-Agent": Self.defaultRequestHeaders["User-Agent"] ?? "Faber/0.3"]
        let headResp = try transport.head(url: fwlinkURL, headers: headHeaders)
        guard faber_provision_http_v1(headResp.statusCode, false) else {
            throw LiveRuntimeError.ioFailed(
                "Official Microsoft Windows 11 ARM64 ISO HEAD check returned HTTP \(headResp.statusCode) for '\(fwlinkURL.absoluteString)'."
            )
        }

        let resolvedURL = headResp.finalURL
        guard resolvedURL.scheme?.lowercased() == "https",
              let host = resolvedURL.host,
              Self.isTrustedMicrosoftDownloadHost(host)
        else {
            throw LiveRuntimeError.ioFailed(
                "Refusing untrusted Windows ISO redirect host '\(resolvedURL.absoluteString)'; expected official Microsoft CDN (*.download.prss.microsoft.com)."
            )
        }

        let fileName = resolvedURL.lastPathComponent.isEmpty
            ? "Win11_ARM64_Eval.iso"
            : resolvedURL.lastPathComponent
        let contentLength = headResp.header("Content-Length").flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }

        return WindowsISOResolution(
            edition: Self.defaultEdition,
            architecture: "arm64",
            locale: locale,
            sourcePageURL: Self.officialEvalCenterPageURL.absoluteString,
            fwlinkURL: fwlinkURL.absoluteString,
            downloadURL: resolvedURL.absoluteString,
            fileName: fileName,
            contentLength: contentLength,
            contentType: headResp.header("Content-Type"),
            etag: headResp.header("ETag"),
            lastModified: headResp.header("Last-Modified"),
            httpStatus: headResp.statusCode,
            verifiedOfficialMicrosoftHost: true
        )
    }

    /// Downloads the resolved official ISO into `directory`, reusing an already-cached matching file if present.
    public func downloadISO(
        _ resolution: WindowsISOResolution,
        into directory: URL
    ) throws -> URL {
        guard let url = URL(string: resolution.downloadURL),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              Self.isTrustedMicrosoftDownloadHost(host)
        else {
            throw LiveRuntimeError.invalidInput(
                "Refusing to download Windows ISO from untrusted URL '\(resolution.downloadURL)'."
            )
        }

        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeFileName = URL(fileURLWithPath: resolution.fileName).lastPathComponent
        let destURL = directory.appendingPathComponent(safeFileName, isDirectory: false)

        if fm.fileExists(atPath: destURL.path),
           let attrs = try? fm.attributesOfItem(atPath: destURL.path),
           let existingSize = (attrs[.size] as? NSNumber)?.int64Value
        {
            if faber_provision_cached_iso_v1(existingSize, resolution.contentLength ?? 0) { return destURL }
        }

        let headers = ["User-Agent": Self.defaultRequestHeaders["User-Agent"] ?? "Faber/0.3"]
        try transport.download(url: url, headers: headers, to: destURL)
        return destURL
    }
}
