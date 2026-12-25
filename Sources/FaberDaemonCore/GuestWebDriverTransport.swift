import FaberProtocol
import Foundation
import FaberRuntime

/// Bind bundle inspection and every loopback request to the same execution site.
/// Only the development daemon can opt into an isolated test machine.
struct GuestWebDriverTransport: WebDriverHTTPTransport {
    let executor: any RuntimeCommandExecutor
    enum Site: Equatable {
        case guest
        #if FABER_DEV
        case dedicatedRunner
        #endif

        init(_ environment: [String: String]) {
            #if FABER_DEV
            if environment["FABER_W3C_RUNNER"] == "dedicated-test-machine" {
                self = .dedicatedRunner
                return
            }
            #endif
            self = .guest
        }

        var identity: String {
            switch self {
            case .guest: LocalVMManager.defaultVMName(for: .macos)
            #if FABER_DEV
            case .dedicatedRunner: "dedicated-test-machine"
            #endif
            }
        }

        func command(_ executable: String, _ arguments: [String], timeout: TimeInterval? = nil) -> RuntimeCommandSpec {
            switch self {
            case .guest:
                let guest = LocalVMManager.defaultVMName(for: .macos)
                return .init(executable: "tart", arguments: ["exec", guest, "--", executable] + arguments, timeout: timeout)
            #if FABER_DEV
            case .dedicatedRunner:
                return .init(executable: executable, arguments: arguments, timeout: timeout)
            #endif
            }
        }

        func bundle(_ name: String) -> String {
            let path = "/Applications/\(name).app"
            #if FABER_DEV
            if self == .dedicatedRunner && !FileManager.default.fileExists(atPath: path) {
                return FaberEnvironment.systemHomeDirectory.path + path
            }
            #endif
            return path
        }
    }

    private let site: Site
    var identity: String { site.identity }

    init(executor: any RuntimeCommandExecutor, environment: [String: String] = [:]) {
        self.executor = executor
        site = Site(environment)
    }

    private func run(_ executable: String, _ arguments: [String], timeout: TimeInterval? = nil) throws -> Data {
        let output = try executor.execute(site.command(executable, arguments, timeout: timeout))
        guard output.exitCode == 0 else {
            throw WebBrowserIdentityError.protocolError("WebDriver command failed. Check the configured runner and driver availability.")
        }
        return output.stdout
    }

    func probe(_ product: WebBrowserProduct, endpoint: URL) throws -> WebGuestBundleInfo {
        try W3CWebDriverClient.validateLoopbackEndpoint(endpoint)
        let app: String
        switch product {
        case .safari: app = "Safari"
        case .chrome: app = "Google Chrome"
        case .firefox: app = "Firefox"
        }
        let plist = site.bundle(app) + "/Contents/Info.plist"
        func read(_ key: String) throws -> String {
            let data = try run("/usr/bin/plutil", ["-extract", key, "raw", "-o", "-", plist])
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let identifier = try read("CFBundleIdentifier")
        let version = try read("CFBundleShortVersionString")
        let status = try response(.init(method: "GET", url: endpoint.appendingPathComponent("status")))
        guard product.expectedBundleIdentifiers.contains(identifier), !version.isEmpty,
              status.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: status.body) as? [String: Any],
              let value = json["value"] as? [String: Any], value["ready"] as? Bool == true else {
            throw WebBrowserIdentityError.driverUnavailable(product: product, driver: product.driverName,
                                                             remediation: product.remediationHint)
        }
        // Safari permission is not inferred from /status. The handshake must succeed.
        let safariDriverVersion: String?
        if product == .safari, let output = try? run("/usr/bin/safaridriver", ["--version"]) {
            let version = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            safariDriverVersion = version.isEmpty ? nil : version
        } else {
            safariDriverVersion = nil
        }
        return .init(bundleIdentifier: identifier, bundleVersion: version, driverAvailable: true,
                     safariDriverVersion: safariDriverVersion)
    }

    func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
        try response(request)
    }

    private func response(_ request: WebDriverHTTPRequest) throws -> WebDriverHTTPResponse {
        try W3CWebDriverClient.validateLoopbackEndpoint(request.url)
        let effectiveSeconds: TimeInterval = {
            guard let raw = request.timeoutSeconds, raw.isFinite else { return 30.0 }
            return min(3600.0, max(1.0, raw))
        }()
        let maxTime = max(1, Int(ceil(effectiveSeconds)))
        var arguments = ["-q", "--silent", "--globoff", "--noproxy", "*", "--max-time", String(maxTime),
                         "--write-out", "\\n%{http_code}", "--request", request.method]
        if let body = request.body {
            arguments += ["--header", "Content-Type: application/json", "--data-raw", String(decoding: body, as: UTF8.self)]
        }
        let data = try run("/usr/bin/curl", arguments + ["--", request.url.absoluteString], timeout: TimeInterval(maxTime + 5))
        guard let separator = data.lastIndex(of: 10),
              let code = Int(String(decoding: data[(separator + 1)...], as: UTF8.self)), (100...599).contains(code)
        else { throw WebBrowserIdentityError.protocolError("Invalid guest WebDriver HTTP response.") }
        return .init(statusCode: code, body: data.prefix(upTo: separator))
    }
}
