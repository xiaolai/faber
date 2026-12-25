import FaberRust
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
    case teardownFailed(sessionId: String, underlyingReason: String, teardownError: String)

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
        case .teardownFailed:
            return "TEARDOWN_FAILED"
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .unknownBrowser, .nonLoopbackEndpoint:
            return 2
        case .driverUnavailable, .permissionRequired, .identityMismatch, .versionDrift, .capabilityViolation, .unreachableViewport:
            return 3
        case .protocolError, .transportError, .teardownFailed:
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
        case .teardownFailed(let sessionId, let underlyingReason, let teardownError):
            return "Session '\(sessionId)' failed verification (\(underlyingReason)) and DELETE teardown failed (\(teardownError)). Retry deleteSession to prevent a leaked browser session."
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
        case .teardownFailed(let sessionId, let underlyingReason, let teardownError):
            return "TEARDOWN_FAILED: Session '\(sessionId)' failed verification (\(underlyingReason)) and DELETE teardown failed (\(teardownError))."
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
    public let safariDriverVersion: String?

    public init(
        bundleIdentifier: String? = nil,
        bundleVersion: String? = nil,
        executablePath: String? = nil,
        driverAvailable: Bool = true,
        safariWebDriverEnabled: Bool? = nil,
        safariDriverVersion: String? = nil
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.bundleVersion = bundleVersion
        self.executablePath = executablePath
        self.driverAvailable = driverAvailable
        self.safariWebDriverEnabled = safariWebDriverEnabled
        self.safariDriverVersion = safariDriverVersion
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
    public let capabilitySources: [String: String]

    public init(
        canLaunch: Bool = true,
        canNavigate: Bool = false,
        canInput: Bool = false,
        canScreenshot: Bool = false,
        canMeasureDOM: Bool = false,
        hasSystemAX: Bool = false,
        hasAxe: Bool = false,
        hasContinuousVideo: Bool = false,
        captureMode: WebBrowserCaptureMode = .screenshotOnly,
        accessibilitySource: WebAccessibilitySource = .domInferred,
        capabilitySources: [String: String] = [:]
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
        self.capabilitySources = capabilitySources
    }

    private enum CodingKeys: String, CodingKey {
        case canLaunch, canNavigate, canInput, canScreenshot, canMeasureDOM
        case hasSystemAX, hasAxe, hasContinuousVideo, captureMode, accessibilitySource
        case capabilitySources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.canLaunch = try c.decode(Bool.self, forKey: .canLaunch)
        self.canNavigate = try c.decode(Bool.self, forKey: .canNavigate)
        self.canInput = try c.decode(Bool.self, forKey: .canInput)
        self.canScreenshot = try c.decode(Bool.self, forKey: .canScreenshot)
        self.canMeasureDOM = try c.decode(Bool.self, forKey: .canMeasureDOM)
        self.hasSystemAX = try c.decode(Bool.self, forKey: .hasSystemAX)
        self.hasAxe = try c.decode(Bool.self, forKey: .hasAxe)
        self.hasContinuousVideo = try c.decode(Bool.self, forKey: .hasContinuousVideo)
        self.captureMode = try c.decode(WebBrowserCaptureMode.self, forKey: .captureMode)
        self.accessibilitySource = try c.decode(WebAccessibilitySource.self, forKey: .accessibilitySource)
        self.capabilitySources = try c.decodeIfPresent([String: String].self, forKey: .capabilitySources) ?? [:]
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
    fileprivate static func requireDriver(_ product: WebBrowserProduct, _ guestBundle: WebGuestBundleInfo) throws {
        switch BrowserRuntime.probe(driver: guestBundle.driverAvailable,
                                    permission: product != .safari || guestBundle.safariWebDriverEnabled != false) {
        case .ready: return
        case .missing:
            throw WebBrowserIdentityError.driverUnavailable(
                product: product,
                driver: product.driverName,
                remediation: product.remediationHint
            )
        case .denied:
            throw WebBrowserIdentityError.permissionRequired(
                product: .safari,
                reason: "Safari WebDriver remote automation is disabled in the isolated guest",
                remediation: WebBrowserProduct.safari.remediationHint
            )
        }
    }

    public static func verify(
        requested product: WebBrowserProduct,
        handshake: WebProductHandshake,
        guestBundle: WebGuestBundleInfo,
        capabilities: WebProductCapabilities = WebProductCapabilities(),
        expectedBrowserVersion: String? = nil,
        expectedDriverVersion: String? = nil
    ) throws -> WebProductIdentityProof {
        // 1. Driver binary availability & Safari guest permission check.
        try WebBrowserIdentityVerifier.requireDriver(product, guestBundle)

        // 2. Reject Playwright / patched engines masquerading as formal branded browsers.
        let normalizedDriver = handshake.driverName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedBrowser = handshake.browserName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bundleId = guestBundle.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preview = handshake.isPlaywrightEngine || normalizedDriver == "playwright"
            || normalizedBrowser == "chromium" || normalizedBrowser == "webkit"
        switch BrowserRuntime.identity(preview: preview, driver: normalizedDriver == product.driverName,
                                      browser: product.expectedWebDriverBrowserNames.contains(normalizedBrowser),
                                      bundle: product.expectedBundleIdentifiers.contains(bundleId)) {
        case .verified: break
        case .preview:
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Playwright or unbranded engine ('\(handshake.browserName)' via '\(handshake.driverName)') cannot satisfy formal \(product.displayName) verification.",
                remediation: product.remediationHint
            )
        case .driver:
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Expected driver '\(product.driverName)', but handshake reported '\(handshake.driverName)'.",
                remediation: product.remediationHint
            )
        case .browser:
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Expected browser '\(product.productName)', but handshake reported '\(handshake.browserName)'.",
                remediation: product.remediationHint
            )
        case .bundle:
            throw WebBrowserIdentityError.identityMismatch(
                product: product,
                reason: "Guest bundle identifier '\(bundleId.isEmpty ? "<missing>" : bundleId)' does not match \(product.displayName) (\(product.expectedBundleIdentifiers.sorted().joined(separator: ", "))). User-Agent strings alone are never accepted as product proof.",
                remediation: product.remediationHint
            )
        }

        // 5. Non-empty versions + strict revision drift check when expected versions are pinned.
        let browserVersion = handshake.browserVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let driverVersion = handshake.driverVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let browserPin = LiveWallPolicy.setting(expectedBrowserVersion)
        let driverPin = LiveWallPolicy.setting(expectedDriverVersion)
        switch BrowserRuntime.revision(browser: !browserVersion.isEmpty, driver: !driverVersion.isEmpty,
                                      browserMatch: browserPin == nil || browserPin == browserVersion,
                                      driverMatch: driverPin == nil || driverPin == driverVersion) {
        case .verified: break
        case .missingBrowser, .browser:
            throw WebBrowserIdentityError.versionDrift(product: product, expected: browserPin ?? "<non-empty>",
                                                       observed: browserVersion, component: "browser")
        case .missingDriver, .driver:
            throw WebBrowserIdentityError.versionDrift(product: product, expected: driverPin ?? "<non-empty>",
                                                       observed: driverVersion, component: "driver")
        }

        // 6. Capability honesty invariants:
        //    - screenshot-only MUST NOT be reported as continuous video
        //    - DOM inference MUST NOT be reported as system AX
        switch BrowserRuntime.capability(screenshot: capabilities.captureMode == .screenshotOnly,
                                         video: capabilities.hasContinuousVideo,
                                         dom: capabilities.accessibilitySource == .domInferred,
                                         system: capabilities.hasSystemAX) {
        case .verified: break
        case .video:
            throw WebBrowserIdentityError.capabilityViolation(
                product: product,
                reason: "screenshot-only capture mode cannot claim hasContinuousVideo=true."
            )
        case .accessibility:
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
    public let timeoutSeconds: TimeInterval?

    public init(method: String, url: URL, body: Data? = nil, timeoutSeconds: TimeInterval? = nil) {
        self.method = method
        self.url = url
        self.body = body
        self.timeoutSeconds = timeoutSeconds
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
        urlRequest.timeoutInterval = request.timeoutSeconds ?? timeoutSeconds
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

    public init(sessionId: String, endpoint: URL, proof: WebProductIdentityProof) {
        self.sessionId = sessionId
        self.endpoint = endpoint
        self.proof = proof
    }
}

public struct W3CInteractionState: Codable, Equatable, Sendable {
    public let url: String
    public let activeElementDescriptor: String
    public let keyCount: Int
    public let clickCount: Int
    public let lastClickedDescriptor: String
    public let inputCount: Int

    public init(
        url: String,
        activeElementDescriptor: String,
        keyCount: Int,
        clickCount: Int,
        lastClickedDescriptor: String,
        inputCount: Int = 0
    ) {
        self.url = url
        self.activeElementDescriptor = activeElementDescriptor
        self.keyCount = keyCount
        self.clickCount = clickCount
        self.lastClickedDescriptor = lastClickedDescriptor
        self.inputCount = inputCount
    }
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
    public let measurement: W3CDOMMeasurement?
    public let stableBeforeAndAfter: Bool
    public let fontsStatus: String

    public init(
        captureId: String,
        pngData: Data,
        captureMode: WebBrowserCaptureMode,
        freshCapture: Bool,
        stableBeforeAndAfter: Bool = false,
        fontsStatus: String = "unknown",
        measurement: W3CDOMMeasurement? = nil
    ) {
        self.captureId = captureId
        self.pngData = pngData
        self.captureMode = captureMode
        self.freshCapture = freshCapture
        self.measurement = measurement
        self.stableBeforeAndAfter = stableBeforeAndAfter
        self.fontsStatus = fontsStatus
    }
}

public struct W3CDOMElementRect: Codable, Equatable, Sendable {
    public let selector: String
    public let found: Bool
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public let visible: Bool
    public let elementID: String?
    public let role: String?
    public let interactive: Bool?
    public let enabled: Bool?
}

public struct W3CDOMMeasurement: Codable, Equatable, Sendable {
    public let url: String
    public let readyState: String
    public let fontsStatus: String
    public let stableAcrossTwoFrames: Bool
    public let viewport: W3CViewportMetrics
    public let elements: [W3CDOMElementRect]
    public let build: String?
    public let scene: String?
    public let fixture: String?
    public let observedSettings: [String: String]?
    public let accessibilitySource: WebAccessibilitySource
}

package struct W3CParityMeasurement: Decodable, Equatable, Sendable {
    package let url: String
    package let width: Int
    package let height: Int
    package let scroll: Double
    package let elements: [ParityElement]
    package let theme: String
    package let locale: String
    package let dpr: Double
}

// MARK: - W3C WebDriver Client Actor

/// Clean W3C WebDriver client for real desktop Safari (`safaridriver`), Chrome (`chromedriver`),
/// and Firefox (`geckodriver`) running on loopback inside an isolated macOS guest.
public actor W3CWebDriverClient {
    private let transport: any WebDriverHTTPTransport
    private var ownedSessions: [String: W3CWebDriverSession] = [:]
    // Capability evidence changes after successful input. Only a new ownership
    // lifetime (including reuse of a driver ID) should invalidate the reply.
    private var consoleLifetimes: [String: UUID] = [:]
    private var occludedSafari: Set<UUID> = []
    // Safari uses the difference from the previous W3C wheel coordinates.
    // Release Actions resets the source to zero and emits an inverse scroll.
    private var safariWheels: [UUID: (Int32, Int32)] = [:]
    private var uncertainWheels: Set<UUID> = []

    public init(transport: any WebDriverHTTPTransport = URLSessionWebDriverTransport()) {
        self.transport = transport
    }

    public func activeSessionIds() -> [String] {
        ownedSessions.keys.sorted()
    }

    public static func validateLoopbackEndpoint(_ endpoint: URL) throws {
        guard endpoint.user == nil, endpoint.password == nil, endpoint.query == nil, endpoint.fragment == nil,
              let scheme = endpoint.scheme?.lowercased(), scheme == "http" || scheme == "https",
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
        try WebBrowserIdentityVerifier.requireDriver(product, guestBundle)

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
            driverVersion: product == .safari && driverInfo.version == "unknown"
                ? (guestBundle.safariDriverVersion ?? "unknown") : driverInfo.version,
            userAgent: caps["userAgent"] as? String,
            isPlaywrightEngine: (caps["playwright"] as? Bool) ?? false
        )

        // Handshake alone only proves session launch. Navigation, input, screenshot,
        // and DOM measurement MUST be probed individually before claiming support.
        let capabilities = WebProductCapabilities(
            canLaunch: true,
            canNavigate: false,
            canInput: false,
            canScreenshot: false,
            canMeasureDOM: false,
            hasSystemAX: false,
            hasAxe: false,
            hasContinuousVideo: false,
            captureMode: .screenshotOnly,
            accessibilitySource: .domInferred,
            capabilitySources: [
                "launch": "webdriver-session-handshake",
                "navigate": "unprobed",
                "input": "unprobed",
                "screenshot": "unprobed",
                "measureDOM": "unprobed",
            ]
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
            consoleLifetimes[sessionId] = UUID()
            return session
        } catch {
            // Immediately tear down a misidentified or drifted session.
            // Never silently discard DELETE failure: track the leaked session in ownedSessions
            // and surface the teardown error so callers can retry cleanup and preserve accounting.
            do {
                _ = try await sendRaw(
                    method: "DELETE",
                    url: endpoint.appendingPathComponent("session").appendingPathComponent(sessionId),
                    bodyObject: nil,
                    deletingSession: true
                )
            } catch let teardownError {
                let unverifiedProof = WebProductIdentityProof(
                    targetId: product.targetId,
                    product: product,
                    driver: handshake.driverName,
                    browserVersion: handshake.browserVersion,
                    driverVersion: handshake.driverVersion,
                    bundleIdentifier: guestBundle.bundleIdentifier ?? "unknown",
                    captureMode: capabilities.captureMode,
                    accessibilitySource: capabilities.accessibilitySource,
                    capabilities: capabilities,
                    verified: false
                )
                ownedSessions[sessionId] = W3CWebDriverSession(
                    sessionId: sessionId,
                    endpoint: endpoint,
                    proof: unverifiedProof
                )
                consoleLifetimes[sessionId] = UUID()
                throw WebBrowserIdentityError.teardownFailed(
                    sessionId: sessionId,
                    underlyingReason: error.localizedDescription,
                    teardownError: teardownError.localizedDescription
                )
            }
            throw error
        }
    }

    /// Re-attaches a previously persisted W3C session (e.g., after a daemon restart) so
    /// subsequent navigate, inspect, act, and deleteSession calls operate on the live session.
    public func reattachPersistedSession(_ session: W3CWebDriverSession) throws {
        try Self.validateLoopbackEndpoint(session.endpoint)
        let existing = ownedSessions[session.sessionId]
        switch AdapterWorkflow.driverOwner(
            verified: session.proof.verified && !session.sessionId.isEmpty,
            exists: existing != nil, same: existing == session
        ) {
        case .reject: throw WebBrowserIdentityError.protocolError("WebDriver session identity conflict.")
        case .attach:
            ownedSessions[session.sessionId] = session
            consoleLifetimes[session.sessionId] = UUID()
        case .reuse: break
        }
    }

    /// Probes the current page's focus, keyboard, and pointer click state via synchronous script execution.
    /// Installs lightweight passive capture listeners once per document so subsequent keyboard/pointer actions
    /// can be verified by actual state change rather than assumed from transport success.
    public func probeInteractionState(sessionId: String) async throws -> W3CInteractionState {
        let session = try requireOwnedSession(sessionId)
        let script = """
        if (!window.__faberInteractionProbeInstalled) {
          window.__faberInteractionProbeInstalled = true;
          window.__faberKeyCount = 0;
          window.__faberClickCount = 0;
          window.__faberInputCount = 0;
          document.addEventListener('input', () => { window.__faberInputCount += 1; }, true);
          window.__faberLastClicked = '';
          const describe = (el) => {
            if (!el) return '';
            const tag = (el.tagName || '').toLowerCase();
            const id = el.id ? '#' + el.id : '';
            const role = el.getAttribute && el.getAttribute('role') ? '[role=' + el.getAttribute('role') + ']' : '';
            return tag + id + role;
          };
          document.addEventListener('keydown', () => { window.__faberKeyCount += 1; }, true);
          document.addEventListener('click', (e) => {
            window.__faberClickCount += 1;
            window.__faberLastClicked = describe(e.target);
          }, true);
        }
        const el = document.activeElement;
        const active = el ? ((el.tagName || '').toLowerCase() + (el.id ? '#' + el.id : '')) : '';
        return {
          url: window.location.href || '',
          activeElement: active,
          keyCount: window.__faberKeyCount || 0,
          clickCount: window.__faberClickCount || 0,
          inputCount: window.__faberInputCount || 0,
          lastClicked: window.__faberLastClicked || ''
        };
        """
        let raw = try await requestJSON(
            method: "POST",
            url: sessionURL(session, suffix: "execute/sync"),
            bodyObject: ["script": script, "args": []]
        )
        return W3CInteractionState(
            url: raw["url"] as? String ?? "",
            activeElementDescriptor: raw["activeElement"] as? String ?? "",
            keyCount: (raw["keyCount"] as? NSNumber)?.intValue ?? 0,
            clickCount: (raw["clickCount"] as? NSNumber)?.intValue ?? 0,
            lastClickedDescriptor: raw["lastClicked"] as? String ?? "",
            inputCount: (raw["inputCount"] as? NSNumber)?.intValue ?? 0
        )
    }

    public func sessionProof(sessionId: String) throws -> WebProductIdentityProof {
        try requireOwnedSession(sessionId).proof
    }

    /// Probes navigation, DOM measurement, screenshot, and input capabilities individually
    /// against the live WebDriver session and records the evidence source for each item.
    @discardableResult
    public func probeCapabilities(sessionId: String) async throws -> WebProductCapabilities {
        let session = try requireOwnedSession(sessionId)
        var sources = session.proof.capabilities.capabilitySources
        sources["launch"] = "webdriver-session-handshake"

        let canNavigate: Bool
        do {
            _ = try await sendRaw(method: "GET", url: sessionURL(session, suffix: "url"), bodyObject: nil)
            canNavigate = true
            sources["navigate"] = "webdriver-url-probe"
        } catch {
            canNavigate = false
            sources["navigate"] = "probe-failed:\(error.localizedDescription)"
        }

        let canMeasureDOM: Bool
        do {
            _ = try await requestJSON(
                method: "POST",
                url: sessionURL(session, suffix: "execute/sync"),
                bodyObject: ["script": "return { readyState: document.readyState };", "args": []]
            )
            canMeasureDOM = true
            sources["measureDOM"] = "webdriver-execute-probe"
        } catch {
            canMeasureDOM = false
            sources["measureDOM"] = "probe-failed:\(error.localizedDescription)"
        }

        let canScreenshot: Bool
        do {
            let response = try await sendRaw(
                method: "GET",
                url: sessionURL(session, suffix: "screenshot"),
                bodyObject: nil
            )
            if let base64 = response["value"] as? String,
               let pngData = Data(base64Encoded: base64),
               pngData.starts(with: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
                canScreenshot = true
                sources["screenshot"] = "webdriver-screenshot-probe"
            } else {
                canScreenshot = false
                sources["screenshot"] = "probe-failed:invalid-png"
            }
        } catch {
            canScreenshot = false
            sources["screenshot"] = "probe-failed:\(error.localizedDescription)"
        }

        let canInput: Bool
        do {
            _ = try await sendRaw(
                method: "POST",
                url: sessionURL(session, suffix: "actions"),
                bodyObject: [
                    "actions": [
                        [
                            "type": "key",
                            "id": "probe",
                            "actions": [
                                ["type": "pause", "duration": 0],
                            ],
                        ],
                    ],
                ]
            )
            await finishBalancedActions(session)
            canInput = true
            sources["input"] = "webdriver-actions-probe"
        } catch {
            canInput = false
            sources["input"] = "probe-failed:\(error.localizedDescription)"
        }

        let probed = WebProductCapabilities(
            canLaunch: true,
            canNavigate: canNavigate,
            canInput: canInput,
            canScreenshot: canScreenshot,
            canMeasureDOM: canMeasureDOM,
            hasSystemAX: false,
            hasAxe: false,
            hasContinuousVideo: false,
            captureMode: .screenshotOnly,
            accessibilitySource: .domInferred,
            capabilitySources: sources
        )
        updateOwnedCapabilities(sessionId: sessionId, capabilities: probed)
        return probed
    }

    public func navigate(sessionId: String, url: String) async throws {
        let session = try requireOwnedSession(sessionId)
        _ = try await requestJSON(
            method: "POST",
            url: sessionURL(session, suffix: "url"),
            bodyObject: ["url": url]
        )
        markCapabilityProven(sessionId: sessionId, key: "navigate", source: "webdriver-live-navigate")
    }

    package func refresh(sessionId: String) async throws {
        let session = try requireOwnedSession(sessionId)
        _ = try await sendRaw(method: "POST", url: sessionURL(session, suffix: "refresh"), bodyObject: [:])
    }

    package func scroll(sessionId: String, fraction: Double) async throws {
        guard faber_parity_position_v1(0, 0, fraction) else {
            throw WebBrowserIdentityError.protocolError("Expected a vertical scroll fraction between 0 and 1.")
        }
        let session = try requireOwnedSession(sessionId)
        let script = """
        const root = document.scrollingElement || document.documentElement;
        const range = Math.max(0, root.scrollHeight - window.innerHeight);
        window.scrollTo({top: arguments[0] * range, behavior: 'instant'});
        """
        _ = try await sendRaw(method: "POST", url: sessionURL(session, suffix: "execute/sync"),
                              bodyObject: ["script": script, "args": [fraction]])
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
        var remaining = max(1, maxAttempts)
        var lastMetrics = try await measureViewport(session: session)
        calibration: while true {
            switch BrowserRuntime.resize(css: (targetCSSWidth, targetCSSHeight),
                inner: (lastMetrics.innerWidth, lastMetrics.innerHeight),
                outer: (lastMetrics.outerWidth, lastMetrics.outerHeight), remaining: remaining) {
            case .ready: return lastMetrics
            case .unavailable: break calibration
            case .set(let width, let height):
                _ = try await requestJSON(method: "POST", url: sessionURL(session, suffix: "window/rect"),
                                          bodyObject: ["width": width, "height": height])
                remaining -= 1
                lastMetrics = try await measureViewport(session: session)
            }
        }
        throw WebBrowserIdentityError.unreachableViewport(
            product: session.proof.product,
            requested: [targetCSSWidth, targetCSSHeight],
            observed: lastMetrics.cssViewport,
            remediation: "Increase the isolated guest display resolution and retry, or freeze a new web suite with a reachable viewport."
        )
    }

    /// Pixel-only path. Never call the DOM or accessibility samplers here.
    package func consoleFrame(sessionId: String) async throws -> Data {
        let session = try requireOwnedSession(sessionId)
        let lifetime = consoleLifetimes[sessionId]
        let data = try await screenshotPNG(session)
        guard let lifetime, consoleLifetimes[sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Browser session changed during capture.")
        }
        return data
    }

    /// A page may block script execution while the pixel console is still usable.
    /// Only a successful bracket can supply a settled preview.
    package func measuredConsoleFrame(sessionId: String) async throws -> NativeFrame {
        let lifetime = consoleLifetimes[sessionId]
        let shot: W3CScreenshotCapture
        do {
            shot = try await screenshot(sessionId: sessionId, includeIdentifiedElements: true)
        } catch {
            try Task.checkCancellation()
            guard let lifetime, consoleLifetimes[sessionId] == lifetime else { throw error }
            let png = try await consoleFrame(sessionId: sessionId)
            return NativeFrame(png: png, scale: 1, captureKind: .sampledPreview)
        }
        guard let viewport = shot.measurement?.viewport,
              let size = ReviewEvidenceAvailability.validateDecodablePNG(shot.pngData),
              ReviewEvidenceAvailability.matchesViewport(width: size.width, height: size.height,
                  viewport: viewport.cssViewport, dpr: viewport.devicePixelRatio) else {
            throw WebBrowserIdentityError.protocolError("WebDriver preview does not match the measured viewport.")
        }
        return NativeFrame(png: shot.pngData, scale: viewport.devicePixelRatio,
                           captureKind: shot.freshCapture && shot.stableBeforeAndAfter ? .settledStill : .sampledPreview)
    }

    package func consoleInput(sessionId: String, request: PreviewInputRequest) async throws -> Data {
        let session = try requireOwnedSession(sessionId)
        let lifetime = consoleLifetimes[sessionId]
        let viewport = try await measureViewport(session: session)
        let scale = viewport.devicePixelRatio
        guard scale.isFinite, scale > 0, let lifetime, consoleLifetimes[sessionId] == lifetime,
              ReviewEvidenceAvailability.matchesViewport(width: request.width, height: request.height,
                viewport: viewport.cssViewport, dpr: scale) else {
            throw AgentContractError.invalid("Browser viewport changed before input.")
        }
        let action = try WebDriver.consoleAction(request, scale: scale)
        func coordinate(_ value: Double, limit: Int) -> Int32? {
            guard value.isFinite, limit > 0 else { return nil }
            return Int32(exactly: min(max(value.rounded(.down), 0), Double(limit - 1)))
        }
        func wheel(_ value: Double) -> Int32? {
            guard value.isFinite else { return nil }
            return Int32(exactly: value == 0 ? 0 : value.sign == .minus ? min(-1, value.rounded()) : max(1, value.rounded()))
        }
        switch action.op {
        case .type, .key:
            guard let text = action.text ?? action.key else { throw AgentContractError.invalid("Missing key") }
            try await performKeyboardActions(sessionId: sessionId,
                keys: action.op == .key ? [text] : text.unicodeScalars.map(String.init))
        case .tap, .scroll, .swipe:
            guard let point = action.xy, point.count == 2,
                  let x = coordinate(point[0], limit: viewport.innerWidth),
                  let y = coordinate(point[1], limit: viewport.innerHeight) else {
                throw AgentContractError.invalid("Invalid browser input position.")
            }
            if action.op == .tap {
                try await performPointerClick(sessionId: sessionId, x: Int(x), y: Int(y))
            } else {
                let scroll = action.op == .scroll
                guard let end = scroll ? action.delta : action.endXY, end.count == 2,
                      let ex = scroll ? wheel(end[0]) : coordinate(end[0], limit: viewport.innerWidth),
                      let ey = scroll ? wheel(end[1]) : coordinate(end[1], limit: viewport.innerHeight) else {
                    throw AgentContractError.invalid("Invalid browser motion.")
                }
                let duration = action.durationMs ?? 200
                let input: [String: Any]
                var nextWheel: (Int32, Int32)?
                if action.op == .scroll {
                    if session.proof.product == .safari {
                        let prior = safariWheels[lifetime] ?? (0, 0)
                        guard !uncertainWheels.contains(lifetime),
                              let x = Int32(exactly: Int64(prior.0) + Int64(ex)),
                              let y = Int32(exactly: Int64(prior.1) + Int64(ey)) else {
                            throw AgentContractError.invalid("Safari wheel state unavailable. Restart the browser session.")
                        }
                        nextWheel = (x, y)
                    }
                    input = ["type": "wheel", "id": "wheel", "actions": [
                        ["type": "scroll", "x": x, "y": y, "deltaX": nextWheel?.0 ?? ex, "deltaY": nextWheel?.1 ?? ey, "duration": duration]
                    ]]
                } else {
                    input = ["type": "pointer", "id": "mouse", "parameters": ["pointerType": "mouse"],
                        "actions": [
                            ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                            ["type": "pointerDown", "button": 0],
                            ["type": "pointerMove", "duration": duration, "x": ex, "y": ey],
                            ["type": "pointerUp", "button": 0]
                        ]]
                }
                let url = sessionURL(session, suffix: "actions")
                do { _ = try await sendRaw(method: "POST", url: url, bodyObject: ["actions": [input]]) }
                catch {
                    guard consoleLifetimes[sessionId] == lifetime else { throw error }
                    // Run Release Actions in an uncancelled task so Task cancellation still
                    // releases pressed pointer/wheel state on the WebDriver server.
                    let releasedOK = await Task<Bool, Never> {
                        let response = try? await self.sendRaw(method: "DELETE", url: url, bodyObject: nil)
                        return response?["value"] is NSNull
                    }.value
                    if session.proof.product == .safari, consoleLifetimes[sessionId] == lifetime {
                        if releasedOK {
                            safariWheels[lifetime] = nil
                            uncertainWheels.remove(lifetime)
                        } else if scroll {
                            uncertainWheels.insert(lifetime)
                        }
                    }
                    throw error
                }
                if let nextWheel, consoleLifetimes[sessionId] == lifetime {
                    safariWheels[lifetime] = nextWheel
                }
                // finishBalancedActions skips DELETE /actions while safariWheels[lifetime] is active
                // so Safari neither resets its wheel offset nor sends an inverse scroll undo.
                await finishBalancedActions(session)
            }
        default: throw AgentContractError.invalid("Unsupported browser input.")
        }
        guard consoleLifetimes[sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Browser session changed during input. Check the result before continuing.")
        }
        return try await consoleFrame(sessionId: sessionId)
    }

    private func screenshotPNG(_ session: W3CWebDriverSession, preferViewport: Bool = false) async throws -> Data {
        var path = "screenshot"
        // Safari discards the occluded window backing after a few seconds.
        // The root element screenshot still paints the visible document region.
        // Resolve it on every capture because clicks can replace the document.
        if !preferViewport, let lifetime = consoleLifetimes[session.sessionId], occludedSafari.contains(lifetime) {
            let element = try await requestJSON(method: "POST", url: sessionURL(session, suffix: "element"),
                bodyObject: ["using": "css selector", "value": "html"])
            guard consoleLifetimes[session.sessionId] == lifetime,
                  let id = element["element-6066-11e4-a52e-4f735466cecf"] as? String,
                  id.wholeMatch(of: /[a-zA-Z0-9_-]+/) != nil else {
                throw WebBrowserIdentityError.protocolError("Invalid Safari document element.")
            }
            path = "element/\(id)/screenshot"
        }
        let response = try await sendRaw(method: "GET", url: sessionURL(session, suffix: path), bodyObject: nil)
        guard let base64 = response["value"] as? String,
              let pngData = Data(base64Encoded: base64)
        else {
            throw WebBrowserIdentityError.protocolError("WebDriver screenshot response missing base64 PNG value.")
        }
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        guard pngData.starts(with: pngSignature) else {
            throw WebBrowserIdentityError.protocolError("WebDriver screenshot payload is not a valid PNG image.")
        }
        return pngData
    }

    /// Bracket the actual screenshot with the same DOM sampler used by the preview engines.
    /// A page which moved during capture cannot provide a reliable link or style overlay.
    package func parityCapture(sessionId: String) async throws -> (Data, W3CParityMeasurement) {
        let session = try requireOwnedSession(sessionId)
        let (before, captured) = try await parityMeasurement(session)
        if let captured { return (captured, before) }
        let png = try await screenshotPNG(session)
        let (after, hiddenCapture) = try await parityMeasurement(session)
        guard hiddenCapture == nil, before == after else {
            throw WebBrowserIdentityError.protocolError("The page changed during capture. Wait for it to settle and retry.")
        }
        return (png, after)
    }

    // Occluded Safari windows may suspend animation frames indefinitely.
    // Release the session lane without inventing a settled observation.
    private static let measuredCallback = """
    const reply = arguments[arguments.length - 1];
    const useScreenshots = arguments[arguments.length - 2] === true && document.hidden;
    let finished = false;
    function done(value) {
      if (finished) return;
      finished = true;
      clearTimeout(deadline);
      if (useScreenshots && value) {
        value.faberScrollX = window.scrollX;
        value.faberScrollY = window.scrollY;
      }
      reply(value);
    }
    const deadline = setTimeout(() => done({faberFrameTimeout: true, hidden: document.hidden}), 2000);
    """

    // Safari suspends animation frames under occlusion. Two actual WebDriver
    // screenshots can still establish stability, with matching DOM on both sides.
    private func measuredPage(_ session: W3CWebDriverSession, script: String, args: [Any]) async throws -> ([String: Any], Data?) {
        let lifetime = consoleLifetimes[session.sessionId]
        let body: [String: Any] = ["script": script, "args": args + [session.proof.product == .safari]]
        let endpoint = sessionURL(session, suffix: "execute/async")
        let raw = try await requestJSON(method: "POST", url: endpoint, bodyObject: body)
        guard let lifetime, consoleLifetimes[session.sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Browser session changed during measurement.")
        }
        guard raw["faberFrameTimeout"] as? Bool != true else {
            let isHidden = raw["hidden"] as? Bool == true
            if session.proof.product == .safari {
                if isHidden {
                    occludedSafari.insert(lifetime)
                } else {
                    occludedSafari.remove(lifetime)
                }
            }
            let hint = isHidden
                ? "Make the browser tab visible on the test desktop."
                : "Wait for fonts and rendering to finish."
            throw WebBrowserIdentityError.protocolError("No two rendered frames for inspection. " + hint)
        }
        guard raw["faberOccluded"] as? Bool == true else {
            occludedSafari.remove(lifetime)
            return (raw, nil)
        }
        if session.proof.product == .safari {
            occludedSafari.insert(lifetime)
        }
        guard session.proof.product == .safari, raw["readyState"] as? String == "complete",
              raw["fontsStatus"] as? String == "loaded",
              let url = raw["url"] as? String, !url.isEmpty,
              let viewport = raw["viewport"] as? [String: Any],
              let width = viewport["innerWidth"] as? Int, let height = viewport["innerHeight"] as? Int,
              let dpr = (viewport["devicePixelRatio"] as? NSNumber)?.doubleValue, dpr.isFinite, dpr > 0 else {
            throw WebBrowserIdentityError.protocolError("Incomplete occluded Safari measurement.")
        }
        var useViewportFallback = false
        var first = try await screenshotPNG(session)
        let firstSize = ReviewEvidenceAvailability.validateDecodablePNG(first)
        if firstSize == nil || !ReviewEvidenceAvailability.matchesViewport(
            width: firstSize!.width, height: firstSize!.height, viewport: [width, height], dpr: dpr
        ) {
            // Short, margin-collapsed, or scrolled height:100% <html> elements can produce an
            // element screenshot smaller than the viewport. Retry with the viewport screenshot.
            if let viewportFirst = try? await screenshotPNG(session, preferViewport: true),
               let vpSize = ReviewEvidenceAvailability.validateDecodablePNG(viewportFirst),
               ReviewEvidenceAvailability.matchesViewport(
                   width: vpSize.width, height: vpSize.height, viewport: [width, height], dpr: dpr
               ) {
                first = viewportFirst
                useViewportFallback = true
            }
        }
        try await Task.sleep(for: .milliseconds(40))
        guard consoleLifetimes[session.sessionId] == lifetime,
              let size = ReviewEvidenceAvailability.validateDecodablePNG(first),
              ReviewEvidenceAvailability.matchesViewport(width: size.width, height: size.height,
                  viewport: [width, height], dpr: dpr),
              try await screenshotPNG(session, preferViewport: useViewportFallback) == first,
              consoleLifetimes[session.sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Occluded Safari screenshot changed or did not match its viewport.")
        }
        let post = try await requestJSON(method: "POST", url: endpoint, bodyObject: body)
        guard consoleLifetimes[session.sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Browser session changed during capture.")
        }
        guard post["faberOccluded"] as? Bool == true else {
            // The fallback uses the last known visibility without running JavaScript.
            occludedSafari.remove(lifetime)
            throw WebBrowserIdentityError.protocolError("Safari visibility changed during capture.")
        }
        guard NSDictionary(dictionary: raw).isEqual(to: post) else {
            throw WebBrowserIdentityError.protocolError("Occluded Safari pixels or page geometry changed during capture.")
        }
        return (raw, first)
    }

    private func parityMeasurement(_ session: W3CWebDriverSession) async throws -> (W3CParityMeasurement, Data?) {
        let script = """
        \(Self.measuredCallback)
        const measure = () => {
          if (document.readyState !== 'complete') return done(null);
          const page = \(ParityDOM.measure);
          done({...page, faberOccluded: useScreenshots, readyState: document.readyState,
                fontsStatus: document.fonts?.status, viewport: {innerWidth, innerHeight, devicePixelRatio},
                dpr: window.devicePixelRatio, locale: navigator.language,
                theme: matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'});
        };
        Promise.resolve(document.fonts?.ready).then(() => {
          if (useScreenshots) measure();
          else requestAnimationFrame(() => requestAnimationFrame(measure));
        });
        """
        let (raw, captured) = try await measuredPage(session, script: script, args: [])
        guard let page = try? JSONDecoder().decode(W3CParityMeasurement.self, from: JSONSerialization.data(withJSONObject: raw)),
              !page.url.isEmpty, faber_parity_position_v1(0, 0, page.scroll) else {
            throw WebBrowserIdentityError.protocolError("WebDriver returned an incomplete page measurement.")
        }
        return (page, captured)
    }

    public func screenshot(
        sessionId: String,
        stabilitySelectors: [String] = [],
        includeIdentifiedElements: Bool = false
    ) async throws -> W3CScreenshotCapture {
        let session = try requireOwnedSession(sessionId)
        let lifetime = consoleLifetimes[sessionId]
        // Pre-screenshot fonts + two-RAF geometry stability check.
        let (pre, captured) = try await sampleDOM(sessionId: sessionId, selectors: stabilitySelectors, includeIdentifiedElements: includeIdentifiedElements)
        let pngData: Data
        let post: W3CDOMMeasurement
        if let captured {
            // The raw DOM samples bracketing both screenshots were identical.
            pngData = captured
            post = pre
        } else {
            pngData = try await screenshotPNG(session)
            let (after, occluded) = try await sampleDOM(sessionId: sessionId, selectors: stabilitySelectors, includeIdentifiedElements: includeIdentifiedElements)
            guard occluded == nil else {
                throw WebBrowserIdentityError.protocolError("Page visibility changed during capture.")
            }
            post = after
        }
        guard let lifetime, consoleLifetimes[sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Browser session changed during capture.")
        }
        let stableBeforeAndAfter = BrowserRuntime.snapshot(
            stable: pre.stableAcrossTwoFrames && post.stableAcrossTwoFrames,
            location: pre.url == post.url && pre.viewport == post.viewport,
            identity: pre.build == post.build && pre.scene == post.scene && pre.fixture == post.fixture
                && pre.observedSettings == post.observedSettings,
            ready: pre.readyState == "complete" && post.readyState == "complete"
                && pre.fontsStatus == post.fontsStatus && post.fontsStatus != "loading",
            geometry: Self.elementsGeometricallyStable(pre.elements, post.elements))

        markCapabilityProven(sessionId: sessionId, key: "screenshot", source: "webdriver-live-screenshot")
        return W3CScreenshotCapture(
            captureId: "\(session.proof.targetId)-\(UUID().uuidString)",
            pngData: pngData,
            captureMode: .screenshotOnly,
            freshCapture: true,
            stableBeforeAndAfter: stableBeforeAndAfter,
            fontsStatus: post.fontsStatus, measurement: post
        )
    }

    public func measureDOM(sessionId: String, selectors: [String], includeIdentifiedElements: Bool = false) async throws -> W3CDOMMeasurement {
        try await sampleDOM(sessionId: sessionId, selectors: selectors, includeIdentifiedElements: includeIdentifiedElements).0
    }

    private func sampleDOM(sessionId: String, selectors: [String], includeIdentifiedElements: Bool) async throws -> (W3CDOMMeasurement, Data?) {
        let session = try requireOwnedSession(sessionId)
        // Await document.fonts.ready and compare bounding rects across two real requestAnimationFrame ticks.
        let script = """
        const selectors = arguments[0] || [];
        const includeIDs = arguments[1] === true;
        \(Self.measuredCallback)
        const sample = () => {
          const queried = includeIDs ? Array.from(document.querySelectorAll('[id]')).slice(0, 200)
            .filter(el => el.id).map(el => '#' + CSS.escape(el.id)) : selectors;
          const elements = queried.map((sel) => {
            const el = document.querySelector(sel);
            if (!el) return { selector: sel, found: false, x: 0, y: 0, width: 0, height: 0, visible: false };
            const r = el.getBoundingClientRect();
            const st = window.getComputedStyle(el);
            const visible = r.width > 0 && r.height > 0 && st.visibility !== 'hidden' && st.display !== 'none';
            return { selector: sel, found: true, x: r.x, y: r.y, width: r.width, height: r.height, visible,
                     elementID: el.id, role: el.getAttribute('role') || el.tagName.toLowerCase(),
                     enabled: !el.matches(':disabled,[aria-disabled="true"]'),
                     interactive: el.matches('button,a[href],input,textarea,select,[role=button],[tabindex],[contenteditable]') };
          });
          const applied = document.documentElement?.dataset;
          const fixture = document.querySelector('meta[name="faber-fixture"]')?.content;
          const observedSettings = {};
          if (applied?.faberFixture && (!fixture || fixture === applied.faberFixture)) {
            observedSettings.fixture = applied.faberFixture;
          } else if (fixture && !applied?.faberFixture) observedSettings.fixture = fixture;
          if (applied?.faberTextScale) observedSettings.textScale = applied.faberTextScale;
          if (navigator.language) observedSettings.locale = navigator.language;
          if (applied?.faberContrast) observedSettings.contrast = applied.faberContrast;
          else if (matchMedia('(prefers-contrast: no-preference)').matches &&
                   matchMedia('(forced-colors: none)').matches) observedSettings.contrast = 'normal';
          // The OS preference alone cannot prove which theme the page rendered.
          const scheme = getComputedStyle(document.documentElement).colorScheme;
          const declared = applied?.faberTheme;
          if (scheme === 'light' || scheme === 'dark') {
            if (!declared || declared === scheme) observedSettings.theme = scheme;
          } else if (declared) observedSettings.theme = declared;
          return {
            observedSettings,
            url: window.location.href,
            build: document.querySelector('meta[name="faber-build"]')?.content,
            scene: document.querySelector('meta[name="faber-scene"]')?.content,
            fixture,
            readyState: document.readyState,
            fontsStatus: (document.fonts && document.fonts.status) ? document.fonts.status : 'unknown',
            viewport: {
              innerWidth: window.innerWidth,
              innerHeight: window.innerHeight,
              outerWidth: window.outerWidth,
              outerHeight: window.outerHeight,
              devicePixelRatio: window.devicePixelRatio || 1
            },
            elements
          };
        };
        const closeEnough = (a, b) => Math.abs(a - b) <= 0.5;
        const framesStable = (f1, f2) => {
          if (f1.url !== f2.url || f1.readyState !== 'complete' || f2.readyState !== 'complete') return false;
          if (f1.build !== f2.build || f1.scene !== f2.scene || f1.fixture !== f2.fixture ||
              JSON.stringify(f1.observedSettings) !== JSON.stringify(f2.observedSettings)) return false;
          if (f1.viewport.innerWidth !== f2.viewport.innerWidth || f1.viewport.innerHeight !== f2.viewport.innerHeight) return false;
          if (f1.elements.length !== f2.elements.length) return false;
          for (let i = 0; i < f1.elements.length; i++) {
            const a = f1.elements[i], b = f2.elements[i];
            if (a.selector !== b.selector || a.found !== b.found || a.visible !== b.visible) return false;
            if (!closeEnough(a.x, b.x) || !closeEnough(a.y, b.y) || !closeEnough(a.width, b.width) || !closeEnough(a.height, b.height)) return false;
          }
          return true;
        };
        const fontsReady = (document.fonts && document.fonts.ready) ? document.fonts.ready.catch(() => {}) : Promise.resolve();
        fontsReady.then(() => {
          if (useScreenshots) return done({...sample(), faberOccluded: true});
          requestAnimationFrame(() => {
            const frame1 = sample();
            requestAnimationFrame(() => {
              const frame2 = sample();
              done({
                url: frame2.url, build: frame2.build, scene: frame2.scene, fixture: frame2.fixture,
                observedSettings: frame2.observedSettings,
                readyState: frame2.readyState,
                fontsStatus: frame2.fontsStatus,
                stableAcrossTwoFrames: framesStable(frame1, frame2),
                viewport: frame2.viewport,
                elements: frame2.elements
              });
            });
          });
        });
        """
        let (raw, captured) = try await measuredPage(session, script: script, args: [selectors, includeIdentifiedElements])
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
                visible: item["visible"] as? Bool ?? false,
                elementID: item["elementID"] as? String,
                role: item["role"] as? String,
                interactive: item["interactive"] as? Bool,
                enabled: item["enabled"] as? Bool
            )
        }
        markCapabilityProven(sessionId: sessionId, key: "measureDOM", source: captured == nil ? "webdriver-live-execute-async" : "webdriver-bracketed-screenshots")
        return (W3CDOMMeasurement(
            url: raw["url"] as? String ?? "",
            readyState: raw["readyState"] as? String ?? "unknown",
            fontsStatus: raw["fontsStatus"] as? String ?? "unknown",
            stableAcrossTwoFrames: captured != nil || (raw["stableAcrossTwoFrames"] as? Bool ?? false),
            viewport: metrics,
            elements: elements,
            build: raw["build"] as? String,
            scene: raw["scene"] as? String,
            fixture: raw["fixture"] as? String,
            observedSettings: raw["observedSettings"] as? [String: String],
            accessibilitySource: .domInferred
        ), captured)
    }

    private func finishBalancedActions(_ session: W3CWebDriverSession) async {
        guard let lifetime = consoleLifetimes[session.sessionId],
              safariWheels[lifetime] == nil, !uncertainWheels.contains(lifetime) else { return }
        _ = try? await sendRaw(method: "DELETE", url: sessionURL(session, suffix: "actions"), bodyObject: nil)
    }

    public func performKeyboardActions(sessionId: String, keys: [String]) async throws {
        let session = try requireOwnedSession(sessionId)
        var actions: [[String: Any]] = []
        let named = ["Tab": "\u{E004}", "Enter": "\u{E007}", "Escape": "\u{E00C}", "Backspace": "\u{E003}",
                     "ArrowLeft": "\u{E012}", "ArrowUp": "\u{E013}", "ArrowRight": "\u{E014}", "ArrowDown": "\u{E015}"]
        for label in keys {
            let key = named[label] ?? label
            guard key.unicodeScalars.count == 1 else { throw WebBrowserIdentityError.protocolError("Unsupported W3C key.") }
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
        await finishBalancedActions(session)
        markCapabilityProven(sessionId: sessionId, key: "input", source: "webdriver-live-keyboard")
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
        await finishBalancedActions(session)
        markCapabilityProven(sessionId: sessionId, key: "input", source: "webdriver-live-pointer")
    }

    public func performPointerSwipe(
        sessionId: String,
        fromX: Int,
        fromY: Int,
        toX: Int,
        toY: Int,
        durationMs: UInt = 200
    ) async throws {
        let session = try requireOwnedSession(sessionId)
        let lifetime = consoleLifetimes[sessionId]
        let url = sessionURL(session, suffix: "actions")
        let timeout = max(30.0, TimeInterval(durationMs) / 1000.0 + 10.0)
        let payload: [String: Any] = [
            "actions": [
                [
                    "type": "pointer",
                    "id": "mouse",
                    "parameters": ["pointerType": "mouse"],
                    "actions": [
                        ["type": "pointerMove", "duration": 0, "x": fromX, "y": fromY],
                        ["type": "pointerDown", "button": 0],
                        ["type": "pointerMove", "duration": durationMs, "x": toX, "y": toY],
                        ["type": "pointerUp", "button": 0],
                    ],
                ],
            ],
        ]
        do {
            _ = try await sendRaw(method: "POST", url: url, bodyObject: payload, timeoutSeconds: timeout)
        } catch {
            if let lifetime, consoleLifetimes[sessionId] == lifetime {
                let releasedOK = await Task<Bool, Never> {
                    let response = try? await self.sendRaw(method: "DELETE", url: url, bodyObject: nil)
                    return response?["value"] is NSNull
                }.value
                if session.proof.product == .safari, consoleLifetimes[sessionId] == lifetime {
                    if releasedOK {
                        safariWheels[lifetime] = nil
                        uncertainWheels.remove(lifetime)
                    } else {
                        uncertainWheels.insert(lifetime)
                    }
                }
            }
            throw error
        }
        await finishBalancedActions(session)
        markCapabilityProven(sessionId: sessionId, key: "input", source: "webdriver-live-pointer")
    }

    /// Keeps the session registered and budgeted until `DELETE /session/{id}` confirms exit.
    /// If `DELETE` fails, the session remains tracked in `ownedSessions` so callers retain budget accounting.
    public func deleteSession(sessionId: String) async throws {
        guard ownedSessions[sessionId] != nil else { return }
        try await deleteOwnedSession(sessionId: sessionId)
    }

    /// Startup rollback requires a confirmed DELETE, never an absent registration.
    package func deleteOwnedSession(sessionId: String) async throws {
        let session = try requireOwnedSession(sessionId)
        let lifetime = consoleLifetimes[sessionId]
        _ = try await sendRaw(
            method: "DELETE",
            url: session.endpoint.appendingPathComponent("session").appendingPathComponent(sessionId),
            bodyObject: nil,
            deletingSession: true
        )
        guard let lifetime, consoleLifetimes[sessionId] == lifetime else {
            throw WebBrowserIdentityError.protocolError("Session changed during DELETE.")
        }
        ownedSessions.removeValue(forKey: sessionId)
        occludedSafari.remove(lifetime)
        safariWheels[lifetime] = nil
        uncertainWheels.remove(lifetime)
        consoleLifetimes.removeValue(forKey: sessionId)
    }

    @discardableResult
    public func closeAllOwnedSessions() async -> [String] {
        let ids = Array(ownedSessions.keys).sorted()
        var failed: [String] = []
        for id in ids {
            do {
                try await deleteSession(sessionId: id)
            } catch {
                failed.append(id)
            }
        }
        return failed
    }

    // MARK: - Private Helpers

    private func updateOwnedCapabilities(sessionId: String, capabilities: WebProductCapabilities) {
        guard let existing = ownedSessions[sessionId] else { return }
        let updatedProof = WebProductIdentityProof(
            targetId: existing.proof.targetId,
            product: existing.proof.product,
            driver: existing.proof.driver,
            browserVersion: existing.proof.browserVersion,
            driverVersion: existing.proof.driverVersion,
            bundleIdentifier: existing.proof.bundleIdentifier,
            captureMode: capabilities.captureMode,
            accessibilitySource: capabilities.accessibilitySource,
            capabilities: capabilities,
            verified: existing.proof.verified
        )
        ownedSessions[sessionId] = W3CWebDriverSession(
            sessionId: existing.sessionId,
            endpoint: existing.endpoint,
            proof: updatedProof
        )
    }

    private func markCapabilityProven(sessionId: String, key: String, source: String) {
        guard let existing = ownedSessions[sessionId] else { return }
        let c = existing.proof.capabilities
        var sources = c.capabilitySources
        sources[key] = source
        let updated = WebProductCapabilities(
            canLaunch: c.canLaunch,
            canNavigate: key == "navigate" ? true : c.canNavigate,
            canInput: key == "input" ? true : c.canInput,
            canScreenshot: key == "screenshot" ? true : c.canScreenshot,
            canMeasureDOM: key == "measureDOM" ? true : c.canMeasureDOM,
            hasSystemAX: c.hasSystemAX,
            hasAxe: c.hasAxe,
            hasContinuousVideo: c.hasContinuousVideo,
            captureMode: c.captureMode,
            accessibilitySource: c.accessibilitySource,
            capabilitySources: sources
        )
        updateOwnedCapabilities(sessionId: sessionId, capabilities: updated)
    }

    private static func elementsGeometricallyStable(_ pre: [W3CDOMElementRect], _ post: [W3CDOMElementRect]) -> Bool {
        guard pre.count == post.count else { return false }
        for (a, b) in zip(pre, post) {
            if a.selector != b.selector || a.found != b.found || a.visible != b.visible {
                return false
            }
            if abs(a.x - b.x) > 0.5 || abs(a.y - b.y) > 0.5
                || abs(a.width - b.width) > 0.5 || abs(a.height - b.height) > 0.5 {
                return false
            }
        }
        return true
    }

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

    private func sendRaw(method: String, url: URL, bodyObject: [String: Any]?,
                         deletingSession: Bool = false, timeoutSeconds: TimeInterval? = nil) async throws -> [String: Any] {
        let bodyData: Data?
        if let bodyObject {
            bodyData = try JSONSerialization.data(withJSONObject: bodyObject)
        } else {
            bodyData = nil
        }
        let response = try await transport.send(WebDriverHTTPRequest(method: method, url: url, body: bodyData, timeoutSeconds: timeoutSeconds))
        let decoded = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
        if !(200...299).contains(response.statusCode) {
            let errObj = decoded["value"] as? [String: Any]
            let errCode = errObj?["error"] as? String ?? "http-\(response.statusCode)"
            // The driver confirms the session no longer exists, even if a prior DELETE lost its reply.
            if deletingSession, method == "DELETE", response.statusCode == 404, errCode == "invalid session id" {
                return [:]
            }
            let errMsg = errObj?["message"] as? String ?? "HTTP \(response.statusCode)"
            throw WebBrowserIdentityError.protocolError("\(errCode): \(errMsg)")
        }
        if deletingSession {
            guard method == "DELETE", response.statusCode == 200,
                  decoded["value"] is NSNull, decoded["error"] == nil else {
                throw WebBrowserIdentityError.protocolError("WebDriver did not confirm session deletion.")
            }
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
        if let safariVer = capabilities["safari:driverVersion"] as? String,
           !safariVer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("safaridriver", safariVer)
        }
        let fallbackName = (capabilities["driverName"] as? String) ?? ""
        let fallbackVersion = (capabilities["driverVersion"] as? String) ?? ""
        if product == .safari, fallbackVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Never borrow browserVersion when Safari lacks an explicit driver version; report "unknown".
            if (capabilities["browserName"] as? String)?.lowercased() == "safari" {
                return ("safaridriver", "unknown")
            }
        }
        return (fallbackName, fallbackVersion)
    }
}
