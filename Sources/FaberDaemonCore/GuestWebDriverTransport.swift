#if !FABER_APP_STORE
import Foundation
import FaberRuntime

/// Bundle inspection and every WebDriver request run in the same managed guest.
/// A localhost endpoint always refers to that guest, including after a restart.
struct GuestWebDriverTransport: WebDriverHTTPTransport {
    let executor: any RuntimeCommandExecutor
    private var guest: String { LocalVMManager.defaultVMName(for: .macos) }

    private func run(_ arguments: [String]) throws -> Data {
        let output = try executor.execute(.init(executable: "tart", arguments: ["exec", guest, "--"] + arguments))
        guard output.exitCode == 0 else {
            throw WebBrowserIdentityError.protocolError("Guest WebDriver command failed. Check Tart guest agent and driver availability.")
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
        let plist = "/Applications/\(app).app/Contents/Info.plist"
        func read(_ key: String) throws -> String {
            let data = try run(["/usr/bin/plutil", "-extract", key, "raw", "-o", "-", plist])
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
        if product == .safari, let output = try? run(["/usr/bin/safaridriver", "--version"]) {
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
        var arguments = ["/usr/bin/curl", "-q", "--silent", "--globoff", "--noproxy", "*", "--max-time", "30",
                         "--write-out", "\\n%{http_code}", "--request", request.method]
        if let body = request.body {
            arguments += ["--header", "Content-Type: application/json", "--data-raw", String(decoding: body, as: UTF8.self)]
        }
        let data = try run(arguments + ["--", request.url.absoluteString])
        guard let separator = data.lastIndex(of: 10),
              let code = Int(String(decoding: data[(separator + 1)...], as: UTF8.self)), (100...599).contains(code)
        else { throw WebBrowserIdentityError.protocolError("Invalid guest WebDriver HTTP response.") }
        return .init(statusCode: code, body: data.prefix(upTo: separator))
    }
}
#endif
