#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

/// Each column owns its own client. Session IDs returned by different WebDriver
/// servers can overlap, and a failed open must only tear down its own session.
actor ParityWebDriver {
    private let guest: GuestWebDriverTransport
    private let endpoints: [WebBrowserProduct: URL]
    private var clients: [String: W3CWebDriverClient] = [:]

    init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        guest = GuestWebDriverTransport(executor: executor)
        var endpoints = [WebBrowserProduct: URL]()
        for product in WebBrowserProduct.allCases {
            endpoints[product] = environment[Self.endpointKey(product)].flatMap(URL.init(string:))
        }
        self.endpoints = endpoints
    }

    private static func endpointKey(_ product: WebBrowserProduct) -> String {
        "FABER_W3C_\(product.rawValue.uppercased())_URL"
    }

    func perform(_ command: ParityCommand) async throws -> ParitySurface? {
        let product: WebBrowserProduct = switch command.browser {
        case .webkit: .safari
        case .chromium: .chrome
        case .firefox: .firefox
        }
        let key = command.session
        if command.action == .close {
            try await close(key)
            return nil
        }
        if command.action == .open {
            guard clients[key] == nil else { throw WebBrowserIdentityError.protocolError("Column already open.") }
            guard let endpoint = endpoints[product],
                  (try? W3CWebDriverClient.validateLoopbackEndpoint(endpoint)) != nil else {
                throw WebBrowserIdentityError.driverUnavailable(product: product, driver: product.driverName,
                    remediation: "Set \(Self.endpointKey(product)) to a loopback URL inside the macOS guest. \(product.remediationHint)")
            }
            let client = W3CWebDriverClient(transport: guest)
            clients[key] = client
            do {
                let bundle = try await Self.probe(guest, product, endpoint)
                let session = try await client.createSession(product: product, endpoint: endpoint,
                    guestBundle: bundle, expectedBrowserVersion: bundle.bundleVersion)
                return try await Self.capture(command, client, session.sessionId, session.proof)
            } catch {
                try await close(key)
                throw error
            }
        }
        guard let client = clients[key], let id = await client.activeSessionIds().first else {
            throw WebBrowserIdentityError.protocolError("No WebDriver session for this column. Reopen the comparison.")
        }
        let proof = try await client.sessionProof(sessionId: id)
        guard proof.product == product else { throw WebBrowserIdentityError.protocolError("Wrong browser for column.") }
        return try await Self.capture(command, client, id, proof)
    }

    private func close(_ key: String) async throws {
        guard let client = clients[key] else { return }
        // Retain ownership on a failed DELETE so a later close can retry.
        for id in await client.activeSessionIds() {
            try await client.deleteSession(sessionId: id)
        }
        clients[key] = nil
    }

    // Guest probing performs blocking Tart commands. Keep it off the shared actor.
    @concurrent private static func probe(_ guest: GuestWebDriverTransport, _ product: WebBrowserProduct,
                                          _ endpoint: URL) async throws -> WebGuestBundleInfo {
        do {
            return try guest.probe(product, endpoint: endpoint)
        } catch {
            throw WebBrowserIdentityError.driverUnavailable(product: product, driver: product.driverName,
                remediation: "Check the managed macOS guest, installed bundle and driver /status. \(product.remediationHint)")
        }
    }

    private static func capture(_ command: ParityCommand, _ client: W3CWebDriverClient, _ id: String,
                                _ proof: WebProductIdentityProof) async throws -> ParitySurface {
        guard proof.verified, proof.driverVersion.lowercased() != "unknown" else {
            throw WebBrowserIdentityError.identityMismatch(product: proof.product,
                reason: "Missing WebDriver identity or version.", remediation: proof.product.remediationHint)
        }
        switch command.action {
        case .open, .navigate:
            try await client.navigate(sessionId: id, url: command.url)
        case .reload:
            try await client.refresh(sessionId: id)
        case .scroll, .capture, .close:
            break
        }
        _ = try await client.calibrateViewport(sessionId: id, targetCSSWidth: command.width, targetCSSHeight: command.height)
        if command.action == .scroll {
            guard let fraction = command.scroll else { throw WebBrowserIdentityError.protocolError("Missing scroll fraction.") }
            try await client.scroll(sessionId: id, fraction: fraction)
        }
        let (png, page) = try await client.parityCapture(sessionId: id)
        guard page.width == command.width, page.height == command.height,
              let pixels = ReviewEvidenceAvailability.validateDecodablePNG(png),
              ReviewEvidenceAvailability.matchesViewport(width: pixels.width, height: pixels.height,
                  viewport: [page.width, page.height], dpr: page.dpr) else {
            throw WebBrowserIdentityError.protocolError("Screenshot dimensions disagree with the calibrated viewport or DPR.")
        }
        var warnings: [String] = []
        if command.theme != "system" {
            warnings.append("WebDriver cannot force \(command.theme) mode. The guest reports \(page.theme) mode.")
        }
        if command.locale != "system" {
            warnings.append("WebDriver cannot force \(command.locale). The guest reports \(page.locale).")
        }
        if command.action == .scroll, let fraction = command.scroll, !ParityComparison.scrollAligned(fraction, page.scroll) {
            warnings.append("The page could not reach the requested scroll position.")
        }
        let version = "\(proof.browserVersion) (\(proof.driver) \(proof.driverVersion), \(proof.bundleIdentifier))"
        return ParitySurface(png: png, version: version, url: page.url, width: page.width, height: page.height,
                             scroll: page.scroll, elements: page.elements, warnings: warnings)
    }
}
#endif
