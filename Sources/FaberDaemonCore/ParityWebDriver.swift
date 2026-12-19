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
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    // Actors are reentrant across guest RPCs. Keep operations on a single
    // column in order while other columns continue to run independently.
    private func acquire(_ key: String) async {
        if waiters[key] == nil {
            waiters[key] = []
            return
        }
        await withCheckedContinuation { waiters[key, default: []].append($0) }
    }

    private func release(_ key: String) {
        if waiters[key]?.isEmpty == false {
            waiters[key]?.removeFirst().resume()
        } else {
            waiters[key] = nil
        }
    }

    init(executor: any RuntimeCommandExecutor = ProcessCommandExecutor(),
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        guest = GuestWebDriverTransport(executor: executor, environment: environment)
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
        guard let driver = BrowserWorkflow.driver(command.browser) else {
            throw WebBrowserIdentityError.protocolError("No verified driver for this browser.")
        }
        let product: WebBrowserProduct = switch driver {
        case .safari: .safari
        case .chrome: .chrome
        case .firefox: .firefox
        }
        let key = command.session
        await acquire(key)
        defer { release(key) }
        let endpoint = endpoints[product].flatMap { url in
            (try? W3CWebDriverClient.validateLoopbackEndpoint(url)) != nil ? url : nil
        }
        switch BrowserWorkflow.driverStep(command.action, exists: clients[key] != nil, endpoint: endpoint != nil) {
        case .missing:
            throw WebBrowserIdentityError.protocolError("No WebDriver session for this column. Reopen the comparison.")
        case .close:
            try await close(key)
            return nil
        case .duplicate:
            throw WebBrowserIdentityError.protocolError("Column already open.")
        case .unavailable:
            throw WebBrowserIdentityError.driverUnavailable(product: product, driver: product.driverName,
                remediation: "Set \(Self.endpointKey(product)) to a loopback URL inside the macOS guest. \(product.remediationHint)")
        case .resume: break
        case .open:
            guard let endpoint else { throw WebBrowserIdentityError.protocolError("Missing driver endpoint.") }
            let client = W3CWebDriverClient(transport: guest)
            clients[key] = client
            do {
                let bundle = try await Self.probe(guest, product, endpoint)
                let session = try await client.createSession(product: product, endpoint: endpoint,
                    guestBundle: bundle, expectedBrowserVersion: bundle.bundleVersion)
                return try await Self.capture(command, client, session.sessionId, session.proof, product)
            } catch {
                try await close(key)
                throw error
            }
        }
        guard let client = clients[key], let id = await client.activeSessionIds().first else {
            throw WebBrowserIdentityError.protocolError("No WebDriver session for this column. Reopen the comparison.")
        }
        let proof = try await client.sessionProof(sessionId: id)
        return try await Self.capture(command, client, id, proof, product)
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
                                _ proof: WebProductIdentityProof, _ product: WebBrowserProduct) async throws -> ParitySurface {
        let effect = BrowserWorkflow.capture(command.action, verified: proof.verified, version: proof.driverVersion,
                                             same: proof.product == product, scroll: command.scroll)
        switch effect {
        case .reject:
            if command.action == .scroll, command.scroll.map({ (0...1).contains($0) }) != true {
                throw WebBrowserIdentityError.protocolError("Invalid scroll fraction.")
            }
            throw WebBrowserIdentityError.identityMismatch(product: product,
                reason: "Missing or mismatched WebDriver identity or version.", remediation: product.remediationHint)
        case .navigate:
            try await client.navigate(sessionId: id, url: command.url)
        case .reload:
            try await client.refresh(sessionId: id)
        case .scroll, .capture:
            break
        }
        _ = try await client.calibrateViewport(sessionId: id, targetCSSWidth: command.width, targetCSSHeight: command.height)
        if effect == .scroll {
            guard let fraction = command.scroll else { throw WebBrowserIdentityError.protocolError("Missing scroll fraction.") }
            try await client.scroll(sessionId: id, fraction: fraction)
        }
        let (png, page) = try await client.parityCapture(sessionId: id)
        if effect == .navigate && !WebDriver.confirmsURL(command.url, observed: page.url) {
            throw WebBrowserIdentityError.protocolError("The browser reached a different destination. Check redirects and reopen the intended URL.")
        }
        let matches = ReviewEvidenceAvailability.validateDecodablePNG(png).map { pixels in
            ReviewEvidenceAvailability.matchesViewport(width: pixels.width, height: pixels.height,
                viewport: [page.width, page.height], dpr: page.dpr)
        } ?? false
        guard BrowserWorkflow.evidence(width: page.width == command.width,
                                        height: page.height == command.height, pixels: matches) else {
            throw WebBrowserIdentityError.protocolError("Screenshot dimensions disagree with the calibrated viewport or DPR.")
        }
        let notices = BrowserWorkflow.warnings(command, observed: page.scroll)
        var warnings: [String] = []
        if notices.contains(.theme) {
            warnings.append("WebDriver cannot force \(command.theme) mode. The guest reports \(page.theme) mode.")
        }
        if notices.contains(.locale) {
            warnings.append("WebDriver cannot force \(command.locale). The guest reports \(page.locale).")
        }
        if notices.contains(.scroll) {
            warnings.append("The page could not reach the requested scroll position.")
        }
        let version = "\(proof.browserVersion) (\(proof.driver) \(proof.driverVersion), \(proof.bundleIdentifier))"
        return ParitySurface(png: png, version: version, url: page.url, width: page.width, height: page.height,
                             scroll: page.scroll, elements: page.elements, warnings: warnings)
    }
}
#endif
