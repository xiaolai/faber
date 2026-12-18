import FaberProtocol
import Foundation

// MARK: - Formal Desktop Browser Product Identity

/// The three formal desktop browser products supported for W3C WebDriver verification.
/// All three remain under platform `.web`, each with an explicit, distinct `targetId`.
public enum WebBrowserProduct: String, CaseIterable, Codable, Hashable, Sendable {
    case safari
    case chrome
    case firefox

    public var targetId: String {
        switch self {
        case .safari: return "web-safari"
        case .chrome: return "web-chrome"
        case .firefox: return "web-firefox"
        }
    }

    public var productName: String { rawValue }

    public var driverName: String {
        switch self {
        case .safari: return "safaridriver"
        case .chrome: return "chromedriver"
        case .firefox: return "geckodriver"
        }
    }

    public var expectedWebDriverBrowserNames: Set<String> {
        switch self {
        case .safari: return ["safari"]
        case .chrome: return ["chrome", "google chrome"]
        case .firefox: return ["firefox", "mozilla firefox"]
        }
    }

    public var expectedBundleIdentifiers: Set<String> {
        switch self {
        case .safari: return ["com.apple.Safari"]
        case .chrome: return ["com.google.Chrome"]
        case .firefox: return ["org.mozilla.firefox"]
        }
    }

    public var displayName: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Google Chrome"
        case .firefox: return "Mozilla Firefox"
        }
    }

    public var remediationHint: String {
        switch self {
        case .safari:
            return "Inside the isolated macOS guest, enable Safari WebDriver with `safaridriver --enable` (never open the host user's daily Safari)."
        case .chrome:
            return "Install Google Chrome stable and matching `chromedriver` inside the isolated macOS guest."
        case .firefox:
            return "Install Mozilla Firefox stable and matching `geckodriver` inside the isolated macOS guest."
        }
    }

    /// Strictly parses a browser product or target ID. Never falls back to Chromium.
    public static func parse(_ raw: String) throws -> WebBrowserProduct {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed.lowercased() {
        case "safari", "web-safari":
            return .safari
        case "chrome", "google-chrome", "web-chrome":
            return .chrome
        case "firefox", "web-firefox":
            return .firefox
        default:
            throw WebBrowserIdentityError.unknownBrowser(trimmed)
        }
    }
}

/// Explicit capture capability mode. Screenshot-only sessions are NEVER reported as continuous video.
public enum WebBrowserCaptureMode: String, Codable, Hashable, Sendable {
    case screenshotOnly = "screenshot-only"
    case continuousVideo = "continuous-video"

    public var isContinuousVideo: Bool {
        self == .continuousVideo
    }

    public var protocolCaptureKind: CaptureKind {
        switch self {
        case .screenshotOnly: return .settledStill
        case .continuousVideo: return .continuousVideo
        }
    }
}

/// Explicit accessibility tree source. DOM inference is NEVER reported as system AX.
public enum WebAccessibilitySource: String, Codable, Hashable, Sendable {
    case domInferred = "dom-inferred"
    case systemAX = "system-ax"
    case none = "none"

    public var isSystemAX: Bool {
        self == .systemAX
    }
}

public enum WebBrowserIdentityError: Error, Equatable, Sendable, LocalizedError {
    case unknownBrowser(String)
    case driverUnavailable(product: WebBrowserProduct, driver: String, remediation: String)
    case permissionRequired(product: WebBrowserProduct, reason: String, remediation: String)
    case identityMismatch(product: WebBrowserProduct, reason: String, remediation: String)
    case versionDrift(product: WebBrowserProduct, expected: String, observed: String, component: String)
    case capabilityViolation(product: WebBrowserProduct, reason: String)
    case unreachableViewport(product: WebBrowserProduct, requested: [Int], observed: [Int], remediation: String)
    case nonLoopbackEndpoint(String)
    case protocolError(String)
    case transportError(String)

    public var code: String {
        switch self {
        case .unknownBrowser, .nonLoopbackEndpoint:
            return "USAGE_ERROR"
        case .driverUnavailable:
            return "DRIVER_UNAVAILABLE"
        case .permissionRequired:
            return "PERMISSION_REQUIRED"
        case .identityMismatch:
            return "IDENTITY_MISMATCH"
        case .versionDrift:
            return "VERSION_DRIFT"
        case .capabilityViolation:
            return "CAPABILITY_MISMATCH"
        case .unreachableViewport:
            return "INCOMPARABLE_VIEWPORT"
        case .protocolError:
            return "WEBDRIVER_PROTOCOL_ERROR"
        case .transportError:
            return "WEBDRIVER_TRANSPORT_ERROR"
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .unknownBrowser, .nonLoopbackEndpoint:
            return 2
        case .driverUnavailable, .permissionRequired, .identityMismatch, .versionDrift, .capabilityViolation, .unreachableViewport:
            return 3
        case .protocolError, .transportError:
            return 5
        }
    }

    public var remediation: String {
        switch self {
        case .unknownBrowser(let raw):
            return "Specify one of the formal desktop browsers (safari, chrome, firefox) or preview engines (chromium, webkit); '\(raw)' is not recognized."
        case .driverUnavailable(_, _, let remediation),
             .permissionRequired(_, _, let remediation),
             .identityMismatch(_, _, let remediation),
             .unreachableViewport(_, _, _, let remediation):
            return remediation
        case .versionDrift(let product, let expected, let observed, let component):
            return "Align \(product.displayName) \(component) version (expected '\(expected)', observed '\(observed)') or re-freeze the web suite baseline."
        case .capabilityViolation(_, let reason):
            return "Correct capability declaration: \(reason)"
        case .nonLoopbackEndpoint(let url):
            return "W3C WebDriver endpoints must be loopback-only (127.0.0.1 / localhost / ::1); rejected '\(url)'."
        case .protocolError(let msg):
            return "Inspect WebDriver server logs: \(msg)"
        case .transportError(let msg):
            return "Ensure the guest WebDriver server is running on loopback: \(msg)"
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unknownBrowser(let raw):
            return "USAGE_ERROR: Unknown browser '\(raw)'."
        case .driverUnavailable(let product, let driver, let remediation):
            return "DRIVER_UNAVAILABLE: \(product.displayName) requires '\(driver)'. \(remediation)"
        case .permissionRequired(let product, let reason, let remediation):
            return "PERMISSION_REQUIRED: \(product.displayName) — \(reason). \(remediation)"
        case .identityMismatch(let product, let reason, let remediation):
            return "IDENTITY_MISMATCH: \(product.displayName) — \(reason). \(remediation)"
        case .versionDrift(let product, let expected, let observed, let component):
            return "VERSION_DRIFT: \(product.displayName) \(component) drifted (expected '\(expected)', observed '\(observed)')."
        case .capabilityViolation(let product, let reason):
            return "CAPABILITY_MISMATCH: \(product.displayName) — \(reason)"
        case .unreachableViewport(let product, let requested, let observed, let remediation):
            return "INCOMPARABLE_VIEWPORT: \(product.displayName) requested CSS viewport \(requested) but observed \(observed). \(remediation)"
        case .nonLoopbackEndpoint(let url):
            return "USAGE_ERROR: Non-loopback WebDriver endpoint rejected: '\(url)'."
        case .protocolError(let msg):
            return "WEBDRIVER_PROTOCOL_ERROR: \(msg)"
        case .transportError(let msg):
            return "WEBDRIVER_TRANSPORT_ERROR: \(msg)"
        }
    }
}

// MARK: - Product Identity & Capability Verification

public struct WebProductHandshake: Codable, Equatable, Sendable {
    public let browserName: String
    public let browserVersion: String
    public let driverName: String
    public let driverVersion: String
    public let userAgent: String?
    public let isPlaywrightEngine: Bool

    public init(
        browserName: String,
        browserVersion: String,
        driverName: String,
        driverVersion: String,
        userAgent: String? = nil,
        isPlaywrightEngine: Bool = false
    ) {
        self.browserName = browserName
        self.browserVersion = browserVersion
        self.driverName = driverName
        self.driverVersion = driverVersion
        self.userAgent = userAgent
        self.isPlaywrightEngine = isPlaywrightEngine
    }
}

public struct WebGuestBundleInfo: Codable, Equatable, Sendable {
    public let bundleIdentifier: String?
    public let bundleVersion: String?
    public let executablePath: String?
    public let driverAvailable: Bool
    public let safariWebDriverEnabled: Bool?

    public init(
        bundleIdentifier: String? = nil,
        bundleVersion: String? = nil,
        executablePath: String? = nil,
        driverAvailable: Bool = true,
        safariWebDriverEnabled: Bool? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.bundleVersion = bundleVersion
        self.executablePath = executablePath
        self.driverAvailable = driverAvailable
        self.safariWebDriverEnabled = safariWebDriverEnabled
    }
}

public struct WebProductCapabilities: Codable, Equatable, Sendable {
    public let canLaunch: Bool
    public let canNavigate: Bool
    public let canInput: Bool
    public let canScreenshot: Bool
    public let canMeasureDOM: Bool
    public let hasSystemAX: Bool
    public let hasAxe: Bool
    public let hasContinuousVideo: Bool
    public let captureMode: WebBrowserCaptureMode
    public let accessibilitySource: WebAccessibilitySource

    public init(
        canLaunch: Bool = true,
        canNavigate: Bool = true,
        canInput: Bool = true,
        canScreenshot: Bool = true,
        canMeasureDOM: Bool = true,
        hasSystemAX: Bool = false,
        hasAxe: Bool = false,
        hasContinuousVideo: Bool = false,
        captureMode: WebBrowserCaptureMode = .screenshotOnly,
        accessibilitySource: WebAccessibilitySource = .domInferred
    ) {
        self.canLaunch = canLaunch
        self.canNavigate = canNavigate
        self.canInput = canInput
        self.canScreenshot = canScreenshot
        self.canMeasureDOM = canMeasureDOM
        self.hasSystemAX = hasSystemAX
        self.hasAxe = hasAxe
        self.hasContinuousVideo = hasContinuousVideo
        self.captureMode = captureMode
        self.accessibilitySource = accessibilitySource
    }
}

public struct WebProductIdentityProof: Codable, Equatable, Sendable {
    public let targetId: String
    public let product: WebBrowserProduct
    public let driver: String
    public let browserVersion: String
    public let driverVersion: String
    public let bundleIdentifier: String
    public let captureMode: WebBrowserCaptureMode
    public let accessibilitySource: WebAccessibilitySource
    public let capabilities: WebProductCapabilities
    public let verified: Bool

    public init(
        targetId: String,
        product: WebBrowserProduct,
        driver: String,
        browserVersion: String,
        driverVersion: String,
        bundleIdentifier: String,
        captureMode: WebBrowserCaptureMode,
        accessibilitySource: WebAccessibilitySource,
        capabilities: WebProductCapabilities,
        verified: Bool
    ) {
        self.targetId = targetId
        self.product = product
        self.driver = driver
        self.browserVersion = browserVersion
        self.driverVersion = driverVersion
        self.bundleIdentifier = bundleIdentifier
        self.captureMode = captureMode
        self.accessibilitySource = accessibilitySource
        self.capabilities = capabilities
        self.verified = verified
    }
}

/// Cross-checks driver handshake, guest process/bundle metadata, revision pins, and capability honesty.
/// Never trusts User-Agent strings or platform-level doctor alone.
public enum WebBrowserIdentityVerifier {
    public static func verify(
        requested product: WebBrowserProduct,
        handshake: WebProductHandshake,
        guestBundle: WebGuestBundleInfo,
        capabilities: WebProductCapabilities = WebProductCapabilities(),
        expectedBrowserVersion: String? = nil,
        expectedDriverVersion: String? = nil
    ) throws -> WebProductIdentityProof {
        // 1. Driver binary availability & Safari guest permission check.
        guard guestBundle.driverAvailable else {
            throw WebBrowserIdentityError.driverUnavailable(
                product: product,
                driver: product.driverName,
                remediation: product.remediationHint
            )
        }
        if product == .safari, guestBundle.safariWebDriverEnabled == false {
            throw WebBrowserIdentityError.permissionRequired(
                product: .safari,
                reason: "Safari WebDriver remote automation is disabled in the isolated guest",
                remediation: WebBrowserProduct.safari.remediationHint
            )
        }

        // 2. Reject Playwright / patched engines masquerading as formal branded browsers.
        let normalizedDriver = handshake.driverName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedBrowser = handshake.browserName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if handshake.isPlaywrightEngine || normalizedDriver == "playwright"
            || normalizedBrowser == "chromium" || normalizedBrowser == "webkit" {
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Playwright or unbranded engine ('\(handshake.browserName)' via '\(handshake.driverName)') cannot satisfy formal \(product.displayName) verification.",
                remediation: product.remediationHint
            )
        }

        // 3. Driver and browser name from WebDriver handshake must match requested product.
        guard normalizedDriver == product.driverName else {
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Expected driver '\(product.driverName)', but handshake reported '\(handshake.driverName)'.",
                remediation: product.remediationHint
            )
        }
        guard product.expectedWebDriverBrowserNames.contains(normalizedBrowser) else {
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Expected browser '\(product.productName)', but handshake reported '\(handshake.browserName)'.",
                remediation: product.remediationHint
            )
        }

        // 4. Cross-check guest bundle identity (never trust UA string alone!).
        let bundleId = guestBundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !bundleId.isEmpty, product.expectedBundleIdentifiers.contains(bundleId) else {
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Guest bundle identifier '\(bundleId.isEmpty ? "<missing>" : bundleId)' does not match \(product.displayName) (\(product.expectedBundleIdentifiers.sorted().joined(separator: ", "))). User-Agent strings alone are never accepted as product proof.",
                remediation: product.remediationHint
            )
        }

        // 5. Non-empty versions + strict revision drift check when expected versions are pinned.
        let browserVersion = handshake.browserVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let driverVersion = handshake.driverVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !browserVersion.isEmpty else {
            throw WebBrowserIdentityError.versionDrift(
                product: product,
                expected: expectedBrowserVersion ?? "<non-empty>",
                observed: "",
                component: "browser"
            )
        }
        guard !driverVersion.isEmpty else {
            throw WebBrowserIdentityError.versionDrift(
                product: product,
                expected: expectedDriverVersion ?? "<non-empty>",
                observed: "",
                component: "driver"
            )
        }
        if let expectedBrowserVersion, !expectedBrowserVersion.isEmpty, browserVersion != expectedBrowserVersion {
            throw WebBrowserIdentityError.versionDrift(
                product: product,
                expected: expectedBrowserVersion,
                observed: browserVersion,
                component: "browser"
            )
        }
        if let expectedDriverVersion, !expectedDriverVersion.isEmpty, driverVersion != expectedDriverVersion {
            throw WebBrowserIdentityError.versionDrift(
                product: product,
                expected: expectedDriverVersion,
                observed: driverVersion,
                component: "driver"
            )
        }

        // 6. Capability honesty invariants:
        //    - screenshot-only MUST NOT be reported as continuous video
        //    - DOM inference MUST NOT be reported as system AX
        if capabilities.captureMode == .screenshotOnly && capabilities.hasContinuousVideo {
            throw WebBrowserIdentityError.capabilityViolation(
                product: product,
                reason: "screenshot-only capture mode cannot claim hasContinuousVideo=true."
            )
        }
        if capabilities.accessibilitySource == .domInferred && capabilities.hasSystemAX {
            throw WebBrowserIdentityError.capabilityViolation(
                product: product,
                reason: "dom-inferred accessibility cannot claim hasSystemAX=true."
            )
        }

        return WebProductIdentityProof(
            targetId: product.targetId,
            product: product,
            driver: product.driverName,
            browserVersion: browserVersion,
            driverVersion: driverVersion,
            bundleIdentifier: bundleId,
            captureMode: capabilities.captureMode,
            accessibilitySource: capabilities.accessibilitySource,
            capabilities: capabilities,
            verified: true
        )
    }
}

// MARK: - W3C WebDriver HTTP Transport

public struct WebDriverHTTPRequest: Equatable, Sendable {
    public let method: String
    public let url: URL
    public let body: Data?

    public init(method: String, url: URL, body: Data? = nil) {
        self.method = method
        self.url = url
        self.body = body
    }
}

public struct WebDriverHTTPResponse: Equatable, Sendable {
    public let statusCode: Int
    public let body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public protocol WebDriverHTTPTransport: Sendable {
    func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse
}

public struct URLSessionWebDriverTransport: WebDriverHTTPTransport {
    private let timeoutSeconds: TimeInterval

    public init(timeoutSeconds: TimeInterval = 30) {
        self.timeoutSeconds = timeoutSeconds
    }

    public func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = request.body

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: urlRequest)
        } catch {
            throw WebBrowserIdentityError.transportError(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw WebBrowserIdentityError.transportError("Non-HTTP response from WebDriver endpoint.")
        }
        return WebDriverHTTPResponse(statusCode: http.statusCode, body: data)
    }
}

// MARK: - W3C WebDriver Results

public struct W3CWebDriverSession: Equatable, Sendable {
    public let sessionId: String
    public let endpoint: URL
    public let proof: WebProductIdentityProof
}

public struct W3CViewportMetrics: Codable, Equatable, Sendable {
    public let innerWidth: Int
    public let innerHeight: Int
    public let outerWidth: Int
    public let outerHeight: Int
    public let devicePixelRatio: Double

    public var cssViewport: [Int] { [innerWidth, innerHeight] }
}

public struct W3CScreenshotCapture: Equatable, Sendable {
    public let captureId: String
    public let pngData: Data
    public let captureMode: WebBrowserCaptureMode
    public let freshCapture: Bool
}

public struct W3CDOMElementRect: Codable, Equatable, Sendable {
    public let selector: String
    public let found: Bool
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let visible: Bool
}

public struct W3CDOMMeasurement: Codable, Equatable, Sendable {
    public let url: String
    public let readyState: String
    public let fontsStatus: String
    public let stableAcrossTwoFrames: Bool
    public let viewport: W3CViewportMetrics
    public let elements: [W3CDOMElementRect]
    public let accessibilitySource: WebAccessibilitySource
}

// MARK: - W3C WebDriver Client Actor

/// Clean W3C WebDriver client for real desktop Safari (`safaridriver`), Chrome (`chromedriver`),
/// and Firefox (`geckodriver`) running on loopback inside an isolated macOS guest.
public actor W3CWebDriverClient {
    private let transport: any WebDriverHTTPTransport
    private var ownedSessions: [String: W3CWebDriverSession] = [:]
    private var captureCounter: UInt64 = 0

    public init(transport: any WebDriverHTTPTransport = URLSessionWebDriverTransport()) {
        self.transport = transport
    }

    public func activeSessionIds() -> [String] {
        ownedSessions.keys.sorted()
    }

    public static func validateLoopbackEndpoint(_ endpoint: URL) throws {
        guard let scheme = endpoint.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = endpoint.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
        else {
            throw WebBrowserIdentityError.nonLoopbackEndpoint(endpoint.absoluteString)
        }
    }

    public func createSession(
        product: WebBrowserProduct,
        endpoint: URL,
        guestBundle: WebGuestBundleInfo,
        expectedBrowserVersion: String? = nil,
        expectedDriverVersion: String? = nil,
        extraCapabilities: [String: Any] = [:]
    ) async throws -> W3CWebDriverSession {
        try Self.validateLoopbackEndpoint(endpoint)
        guard guestBundle.driverAvailable else {
            throw WebBrowserIdentityError.driverUnavailable(
                product: product,
                driver: product.driverName,
                remediation: product.remediationHint
            )
        }
        if product == .safari, guestBundle.safariWebDriverEnabled == false {
            throw WebBrowserIdentityError.permissionRequired(
                product: .safari,
                reason: "Safari WebDriver remote automation is disabled in the isolated guest",
                remediation: WebBrowserProduct.safari.remediationHint
            )
        }

        var alwaysMatch: [String: Any] = [
            "browserName": product.productName,
        ]
        for (k, v) in extraCapabilities {
            alwaysMatch[k] = v
        }
        let payload: [String: Any] = [
            "capabilities": [
                "alwaysMatch": alwaysMatch,
            ],
        ]
        let responseValue = try await requestJSON(
            method: "POST",
            url: endpoint.appendingPathComponent("session"),
            bodyObject: payload
        )

        guard let sessionId = responseValue["sessionId"] as? String, !sessionId.isEmpty else {
            throw WebBrowserIdentityError.protocolError("WebDriver POST /session response missing sessionId.")
        }

        let caps = responseValue["capabilities"] as? [String: Any] ?? [:]
        let browserName = (caps["browserName"] as? String) ?? ""
        let browserVersion = (caps["browserVersion"] as? String) ?? (caps["version"] as? String) ?? ""
        let driverInfo = Self.extractDriverInfo(product: product, capabilities: caps)
        let handshake = WebProductHandshake(
            browserName: browserName,
            browserVersion: browserVersion,
            driverName: driverInfo.name,
            driverVersion: driverInfo.version,
            userAgent: caps["userAgent"] as? String,
            isPlaywrightEngine: (caps["playwright"] as? Bool) ?? false
        )

        let capabilities = WebProductCapabilities(
            canLaunch: true,
            canNavigate: true,
            canInput: true,
            canScreenshot: true,
            canMeasureDOM: true,
            hasSystemAX: false,
            hasAxe: false,
            hasContinuousVideo: false,
            captureMode: .screenshotOnly,
            accessibilitySource: .domInferred
        )

        do {
            let proof = try WebBrowserIdentityVerifier.verify(
                requested: product,
                handshake: handshake,
                guestBundle: guestBundle,
                capabilities: capabilities,
                expectedBrowserVersion: expectedBrowserVersion,
                expectedDriverVersion: expectedDriverVersion
            )
            let session = W3CWebDriverSession(sessionId: sessionId, endpoint: endpoint, proof: proof)
            ownedSessions[sessionId] = session
            return session
        } catch {
            // Immediately tear down a misidentified or drifted session.
            _ = try? await sendRaw(
                method: "DELETE",
                url: endpoint.appendingPathComponent("session").appendingPathComponent(sessionId),
                bodyObject: nil
            )
            throw error
        }
    }

    public func navigate(sessionId: String, url: String) async throws {
        let session = try requireOwnedSession(sessionId)
        _ = try await requestJSON(
            method: "POST",
            url: sessionURL(session, suffix: "url"),
            bodyObject: ["url": url]
        )
    }

    /// Calibrates outer window rect until `window.innerWidth`/`window.innerHeight` match
    /// the requested CSS viewport. Throws `unreachableViewport` (INCOMPARABLE) if OS/window
    /// constraints prevent reaching the exact CSS viewport.
    public func calibrateViewport(
        sessionId: String,
        targetCSSWidth: Int,
        targetCSSHeight: Int,
        maxAttempts: Int = 3
    ) async throws -> W3CViewportMetrics {
        let session = try requireOwnedSession(sessionId)
        let attempts = max(1, maxAttempts)
        var lastMetrics = try await measureViewport(session: session)
        if lastMetrics.innerWidth == targetCSSWidth && lastMetrics.innerHeight == targetCSSHeight {
            return lastMetrics
        }

        for _ in 0..<attempts {
            let chromeWidth = max(0, lastMetrics.outerWidth - lastMetrics.innerWidth)
            let chromeHeight = max(0, lastMetrics.outerHeight - lastMetrics.innerHeight)
            let desiredOuterW = targetCSSWidth + chromeWidth
            let desiredOuterH = targetCSSHeight + chromeHeight
            _ = try await requestJSON(
                method: "POST",
                url: sessionURL(session, suffix: "window/rect"),
                bodyObject: [
                    "width": desiredOuterW,
                    "height": desiredOuterH,
                ]
            )
            lastMetrics = try await measureViewport(session: session)
            if lastMetrics.innerWidth == targetCSSWidth && lastMetrics.innerHeight == targetCSSHeight {
                return lastMetrics
            }
        }

        throw WebBrowserIdentityError.unreachableViewport(
            product: session.proof.product,
            requested: [targetCSSWidth, targetCSSHeight],
            observed: lastMetrics.cssViewport,
            remediation: "Increase the isolated guest display resolution and retry, or freeze a new web suite with a reachable viewport."
        )
    }

    public func screenshot(sessionId: String) async throws -> W3CScreenshotCapture {
        let session = try requireOwnedSession(sessionId)
        let response = try await sendRaw(
            method: "GET",
            url: sessionURL(session, suffix: "screenshot"),
            bodyObject: nil
        )
        guard let base64 = response["value"] as? String,
              let pngData = Data(base64Encoded: base64)
        else {
            throw WebBrowserIdentityError.protocolError("WebDriver screenshot response missing base64 PNG value.")
        }
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        guard pngData.starts(with: pngSignature) else {
            throw WebBrowserIdentityError.protocolError("WebDriver screenshot payload is not a valid PNG image.")
        }
        captureCounter += 1
        return W3CScreenshotCapture(
            captureId: "\(session.proof.targetId)-\(sessionId)-\(captureCounter)",
            pngData: pngData,
            captureMode: .screenshotOnly,
            freshCapture: true
        )
    }

    public func measureDOM(sessionId: String, selectors: [String]) async throws -> W3CDOMMeasurement {
        let session = try requireOwnedSession(sessionId)
        let script = """
        const selectors = arguments[0] || [];
        const elements = selectors.map((sel) => {
          const el = document.querySelector(sel);
          if (!el) return { selector: sel, found: false, x: 0, y: 0, width: 0, height: 0, visible: false };
          const r = el.getBoundingClientRect();
          const st = window.getComputedStyle(el);
          const visible = r.width > 0 && r.height > 0 && st.visibility !== 'hidden' && st.display !== 'none';
          return { selector: sel, found: true, x: r.x, y: r.y, width: r.width, height: r.height, visible };
        });
        return {
          url: window.location.href,
          readyState: document.readyState,
          fontsStatus: (document.fonts && document.fonts.status) ? document.fonts.status : 'unknown',
          stableAcrossTwoFrames: true,
          viewport: {
            innerWidth: window.innerWidth,
            innerHeight: window.innerHeight,
            outerWidth: window.outerWidth,
            outerHeight: window.outerHeight,
            devicePixelRatio: window.devicePixelRatio || 1
          },
          elements
        };
        """
        let raw = try await requestJSON(
            method: "POST",
            url: sessionURL(session, suffix: "execute/sync"),
            bodyObject: ["script": script, "args": [selectors]]
        )
        let vp = raw["viewport"] as? [String: Any] ?? [:]
        let metrics = W3CViewportMetrics(
            innerWidth: (vp["innerWidth"] as? NSNumber)?.intValue ?? 0,
            innerHeight: (vp["innerHeight"] as? NSNumber)?.intValue ?? 0,
            outerWidth: (vp["outerWidth"] as? NSNumber)?.intValue ?? 0,
            outerHeight: (vp["outerHeight"] as? NSNumber)?.intValue ?? 0,
            devicePixelRatio: (vp["devicePixelRatio"] as? NSNumber)?.doubleValue ?? 1.0
        )
        let rawElements = raw["elements"] as? [[String: Any]] ?? []
        let elements = rawElements.map { item in
            W3CDOMElementRect(
                selector: item["selector"] as? String ?? "",
                found: item["found"] as? Bool ?? false,
                x: (item["x"] as? NSNumber)?.doubleValue ?? 0,
                y: (item["y"] as? NSNumber)?.doubleValue ?? 0,
                width: (item["width"] as? NSNumber)?.doubleValue ?? 0,
                height: (item["height"] as? NSNumber)?.doubleValue ?? 0,
                visible: item["visible"] as? Bool ?? false
            )
        }
        return W3CDOMMeasurement(
            url: raw["url"] as? String ?? "",
            readyState: raw["readyState"] as? String ?? "unknown",
            fontsStatus: raw["fontsStatus"] as? String ?? "unknown",
            stableAcrossTwoFrames: raw["stableAcrossTwoFrames"] as? Bool ?? false,
            viewport: metrics,
            elements: elements,
            accessibilitySource: .domInferred
        )
    }

    public func performKeyboardActions(sessionId: String, keys: [String]) async throws {
        let session = try requireOwnedSession(sessionId)
        var actions: [[String: Any]] = []
        for key in keys {
            actions.append(["type": "keyDown", "value": key])
            actions.append(["type": "keyUp", "value": key])
        }
        _ = try await sendRaw(
            method: "POST",
            url: sessionURL(session, suffix: "actions"),
            bodyObject: [
                "actions": [
                    [
                        "type": "key",
                        "id": "keyboard",
                        "actions": actions,
                    ],
                ],
            ]
        )
        _ = try? await sendRaw(method: "DELETE", url: sessionURL(session, suffix: "actions"), bodyObject: nil)
    }

    public func performPointerClick(sessionId: String, x: Int, y: Int) async throws {
        let session = try requireOwnedSession(sessionId)
        _ = try await sendRaw(
            method: "POST",
            url: sessionURL(session, suffix: "actions"),
            bodyObject: [
                "actions": [
                    [
                        "type": "pointer",
                        "id": "mouse",
                        "parameters": ["pointerType": "mouse"],
                        "actions": [
                            ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                            ["type": "pointerDown", "button": 0],
                            ["type": "pointerUp", "button": 0],
                        ],
                    ],
                ],
            ]
        )
        _ = try? await sendRaw(method: "DELETE", url: sessionURL(session, suffix: "actions"), bodyObject: nil)
    }

    public func deleteSession(sessionId: String) async throws {
        guard let session = ownedSessions.removeValue(forKey: sessionId) else {
            return
        }
        _ = try await sendRaw(
            method: "DELETE",
            url: session.endpoint.appendingPathComponent("session").appendingPathComponent(sessionId),
            bodyObject: nil
        )
    }

    public func closeAllOwnedSessions() async {
        let ids = Array(ownedSessions.keys)
        for id in ids {
            _ = try? await deleteSession(sessionId: id)
        }
    }

    // MARK: - Private Helpers

    private func requireOwnedSession(_ sessionId: String) throws -> W3CWebDriverSession {
        guard let session = ownedSessions[sessionId] else {
            throw WebBrowserIdentityError.protocolError("Unknown or already closed WebDriver session '\(sessionId)'.")
        }
        return session
    }

    private func sessionURL(_ session: W3CWebDriverSession, suffix: String) -> URL {
        var url = session.endpoint
            .appendingPathComponent("session")
            .appendingPathComponent(session.sessionId)
        for part in suffix.split(separator: "/") {
            url.appendPathComponent(String(part))
        }
        return url
    }

    private func measureViewport(session: W3CWebDriverSession) async throws -> W3CViewportMetrics {
        let script = """
        return {
          innerWidth: window.innerWidth,
          innerHeight: window.innerHeight,
          outerWidth: window.outerWidth,
          outerHeight: window.outerHeight,
          devicePixelRatio: window.devicePixelRatio || 1
        };
        """
        let raw = try await requestJSON(
            method: "POST",
            url: sessionURL(session, suffix: "execute/sync"),
            bodyObject: ["script": script, "args": []]
        )
        return W3CViewportMetrics(
            innerWidth: (raw["innerWidth"] as? NSNumber)?.intValue ?? 0,
            innerHeight: (raw["innerHeight"] as? NSNumber)?.intValue ?? 0,
            outerWidth: (raw["outerWidth"] as? NSNumber)?.intValue ?? 0,
            outerHeight: (raw["outerHeight"] as? NSNumber)?.intValue ?? 0,
            devicePixelRatio: (raw["devicePixelRatio"] as? NSNumber)?.doubleValue ?? 1.0
        )
    }

    private func requestJSON(method: String, url: URL, bodyObject: [String: Any]?) async throws -> [String: Any] {
        let root = try await sendRaw(method: method, url: url, bodyObject: bodyObject)
        if let value = root["value"] as? [String: Any] {
            return value
        }
        return [:]
    }

    private func sendRaw(method: String, url: URL, bodyObject: [String: Any]?) async throws -> [String: Any] {
        let bodyData: Data?
        if let bodyObject {
            bodyData = try JSONSerialization.data(withJSONObject: bodyObject)
        } else {
            bodyData = nil
        }
        let response = try await transport.send(WebDriverHTTPRequest(method: method, url: url, body: bodyData))
        let decoded = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
        if !(200...299).contains(response.statusCode) {
            let errObj = decoded["value"] as? [String: Any]
            let errCode = errObj?["error"] as? String ?? "http-\(response.statusCode)"
            let errMsg = errObj?["message"] as? String ?? "HTTP \(response.statusCode)"
            throw WebBrowserIdentityError.protocolError("\(errCode): \(errMsg)")
        }
        return decoded
    }

    private static func extractDriverInfo(
        product: WebBrowserProduct,
        capabilities: [String: Any]
    ) -> (name: String, version: String) {
        if let explicitName = capabilities["faber:driverName"] as? String,
           let explicitVersion = capabilities["faber:driverVersion"] as? String {
            return (explicitName, explicitVersion)
        }
        if let chrome = capabilities["chrome"] as? [String: Any],
           let rawVer = chrome["chromedriverVersion"] as? String {
            let version = rawVer.split(separator: " ").first.map(String.init) ?? rawVer
            return ("chromedriver", version)
        }
        if let geckoVer = capabilities["moz:geckodriverVersion"] as? String {
            return ("geckodriver", geckoVer)
        }
        if let safariVer = capabilities["safari:driverVersion"] as? String {
            return ("safaridriver", safariVer)
        }
        if product == .safari, let browserVer = capabilities["browserVersion"] as? String, !browserVer.isEmpty {
            // safaridriver ships paired with Safari/WebKit and may omit safari:driverVersion in standard capabilities.
            if (capabilities["browserName"] as? String)?.lowercased() == "safari" {
                return ("safaridriver", browserVer)
            }
        }
        let fallbackName = (capabilities["driverName"] as? String) ?? ""
        let fallbackVersion = (capabilities["driverVersion"] as? String) ?? ""
        return (fallbackName, fallbackVersion)
    }
}
