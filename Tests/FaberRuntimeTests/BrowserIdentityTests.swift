import FaberProtocol
import FaberRuntime
import Foundation
import Testing

@Suite("Browser Product Identity & W3C WebDriver Client (WI-007)")
struct BrowserIdentityTests {
    // MARK: - Strict Browser Selector (Zero Silent Chromium Fallback)

    @Test("Unknown browser names are rejected with USAGE_ERROR instead of silently falling back to Chromium")
    func unknownBrowserNameRejected() throws {
        let adapter = WebLiveAdapter(executor: MockWebCommandExecutor())
        for bogus in ["edge", "opera", "brave", "bogus-browser", "chrome-canary"] {
            #expect(throws: LiveRuntimeError.self) {
                _ = try WebLiveAdapter.resolvePreviewBrowser(bogus)
            }
            #expect(throws: LiveRuntimeError.self) {
                _ = try adapter.start(options: LiveStartOptions(device: bogus))
            }
            #expect(throws: LiveRuntimeError.self) {
                _ = try adapter.buildPlaywrightActionCommand(
                    url: "http://127.0.0.1:3000/list",
                    theme: .light,
                    viewportWidth: 1024,
                    viewportHeight: 720,
                    browser: bogus,
                    actionPayload: ["kind": "capture"],
                    outputPath: nil,
                    host: nil
                )
            }
            do {
                _ = try WebBrowserProduct.parse(bogus)
                Issue.record("Expected WebBrowserProduct.parse(\(bogus)) to fail")
            } catch let error as WebBrowserIdentityError {
                #expect(error.code == "USAGE_ERROR")
                #expect(error.exitCode == 2)
            }
        }
    }

    @Test("Branded formal browsers (safari, chrome, firefox) are rejected by Playwright preview adapter")
    func brandedBrowsersRejectedInPlaywrightPreview() throws {
        for branded in ["safari", "chrome", "firefox", "web-safari", "web-chrome", "web-firefox"] {
            do {
                _ = try WebLiveAdapter.resolvePreviewBrowser(branded)
                Issue.record("Expected Playwright preview adapter to reject branded product '\(branded)'")
            } catch let error as LiveRuntimeError {
                #expect(error.localizedDescription.contains("USAGE_ERROR"))
                #expect(error.localizedDescription.contains("W3C WebDriver"))
            }
        }
    }

    @Test("Legacy calls omitting browser keep Chromium preview default with explicit engine label")
    func legacyOmittedBrowserKeepsExplicitPreviewLabel() throws {
        let adapter = WebLiveAdapter(executor: MockWebCommandExecutor())
        let resolvedNil = try WebLiveAdapter.resolvePreviewBrowser(nil)
        #expect(resolvedNil.engine == "chromium")
        #expect(resolvedNil.engineLabel == "playwright-chromium")
        #expect(resolvedNil.defaulted == true)

        let session = try adapter.start(options: LiveStartOptions())
        #expect(session.device == "chromium")
        #expect(session.metadata["engineLabel"] == "playwright-chromium")
        #expect(session.metadata["captureMode"] == "preview")

        let webkitResolved = try WebLiveAdapter.resolvePreviewBrowser("webkit")
        #expect(webkitResolved.engine == "webkit")
        #expect(webkitResolved.engineLabel == "playwright-webkit")
        #expect(webkitResolved.defaulted == false)
    }

    // MARK: - Product Identity & Capability Honesty

    @Test("Missing driver and disabled Safari WebDriver return actionable guest remediation")
    func missingDriverAndSafariPermissionRemediation() throws {
        let safariHandshake = WebProductHandshake(
            browserName: "safari",
            browserVersion: "18.3",
            driverName: "safaridriver",
            driverVersion: "18.3"
        )
        let missingDriver = WebGuestBundleInfo(
            bundleIdentifier: "com.apple.Safari",
            driverAvailable: false,
            safariWebDriverEnabled: true
        )
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .safari,
                handshake: safariHandshake,
                guestBundle: missingDriver
            )
            Issue.record("Expected driverUnavailable error")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "DRIVER_UNAVAILABLE")
            #expect(error.exitCode == 3)
            #expect(error.remediation.contains("safaridriver --enable"))
        }

        let disabledSafari = WebGuestBundleInfo(
            bundleIdentifier: "com.apple.Safari",
            driverAvailable: true,
            safariWebDriverEnabled: false
        )
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .safari,
                handshake: safariHandshake,
                guestBundle: disabledSafari
            )
            Issue.record("Expected permissionRequired error")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "PERMISSION_REQUIRED")
            #expect(error.exitCode == 3)
            #expect(error.remediation.contains("safaridriver --enable"))
        }
    }

    @Test("Driver and product revision drift are rejected")
    func driverAndProductRevisionDriftRejected() throws {
        let handshake = WebProductHandshake(
            browserName: "chrome",
            browserVersion: "135.0.0.0",
            driverName: "chromedriver",
            driverVersion: "135.0.0.0"
        )
        let bundle = WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true)

        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .chrome,
                handshake: handshake,
                guestBundle: bundle,
                expectedBrowserVersion: "134.0.0.0",
                expectedDriverVersion: "135.0.0.0"
            )
            Issue.record("Expected browser versionDrift")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "VERSION_DRIFT")
            #expect(error.exitCode == 3)
        }

        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .chrome,
                handshake: handshake,
                guestBundle: bundle,
                expectedBrowserVersion: "135.0.0.0",
                expectedDriverVersion: "134.0.0.0"
            )
            Issue.record("Expected driver versionDrift")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "VERSION_DRIFT")
            #expect(error.exitCode == 3)
        }
    }

    @Test("Chromium-only and Playwright-patched engines cannot pass formal browser qualification")
    func chromiumOnlyEnvironmentRejected() throws {
        let playwrightChromium = WebProductHandshake(
            browserName: "chromium",
            browserVersion: "134.0",
            driverName: "playwright",
            driverVersion: "1.50.0",
            isPlaywrightEngine: true
        )
        let bundle = WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true)
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .chrome,
                handshake: playwrightChromium,
                guestBundle: bundle
            )
            Issue.record("Expected identityMismatch for Playwright Chromium")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "IDENTITY_MISMATCH")
            #expect(error.exitCode == 3)
        }

        let patchedFirefox = WebProductHandshake(
            browserName: "firefox",
            browserVersion: "136.0",
            driverName: "playwright",
            driverVersion: "1.50.0",
            isPlaywrightEngine: true
        )
        let ffBundle = WebGuestBundleInfo(bundleIdentifier: "org.mozilla.firefox", driverAvailable: true)
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .firefox,
                handshake: patchedFirefox,
                guestBundle: ffBundle
            )
            Issue.record("Expected identityMismatch for Playwright patched Firefox")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "IDENTITY_MISMATCH")
            #expect(error.exitCode == 3)
        }
    }

    @Test("Fake User-Agent string is rejected when guest bundle identifier disagrees")
    func fakeUserAgentRejected() throws {
        let spoofedHandshake = WebProductHandshake(
            browserName: "safari",
            browserVersion: "18.3",
            driverName: "safaridriver",
            driverVersion: "18.3",
            userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_0) AppleWebKit/605.1.15 Version/18.3 Safari/605.1.15"
        )
        let wrongBundle = WebGuestBundleInfo(
            bundleIdentifier: "org.chromium.Chromium",
            driverAvailable: true,
            safariWebDriverEnabled: true
        )
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .safari,
                handshake: spoofedHandshake,
                guestBundle: wrongBundle
            )
            Issue.record("Expected identityMismatch for spoofed UA with wrong bundle ID")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "IDENTITY_MISMATCH")
            #expect(error.exitCode == 3)
        }
    }

    @Test("Capability honesty: screenshot-only never reports continuousVideo, DOM inference never reports systemAX")
    func capabilityHonestyEnforced() throws {
        let handshake = WebProductHandshake(
            browserName: "firefox",
            browserVersion: "136.0",
            driverName: "geckodriver",
            driverVersion: "0.36.0"
        )
        let bundle = WebGuestBundleInfo(bundleIdentifier: "org.mozilla.firefox", driverAvailable: true)

        let dishonestVideo = WebProductCapabilities(
            hasContinuousVideo: true,
            captureMode: .screenshotOnly,
            accessibilitySource: .domInferred
        )
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .firefox,
                handshake: handshake,
                guestBundle: bundle,
                capabilities: dishonestVideo
            )
            Issue.record("Expected capabilityViolation for screenshot-only claiming continuousVideo")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "CAPABILITY_MISMATCH")
        }

        let dishonestAX = WebProductCapabilities(
            hasSystemAX: true,
            hasContinuousVideo: false,
            captureMode: .screenshotOnly,
            accessibilitySource: .domInferred
        )
        do {
            _ = try WebBrowserIdentityVerifier.verify(
                requested: .firefox,
                handshake: handshake,
                guestBundle: bundle,
                capabilities: dishonestAX
            )
            Issue.record("Expected capabilityViolation for dom-inferred claiming systemAX")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "CAPABILITY_MISMATCH")
        }

        let honest = WebProductCapabilities(
            hasSystemAX: false,
            hasContinuousVideo: false,
            captureMode: .screenshotOnly,
            accessibilitySource: .domInferred
        )
        let proof = try WebBrowserIdentityVerifier.verify(
            requested: .firefox,
            handshake: handshake,
            guestBundle: bundle,
            capabilities: honest
        )
        #expect(proof.verified == true)
        #expect(proof.captureMode == .screenshotOnly)
        #expect(proof.captureMode.isContinuousVideo == false)
        #expect(proof.accessibilitySource == .domInferred)
        #expect(proof.accessibilitySource.isSystemAX == false)
    }

    // MARK: - W3C WebDriver Client End-to-End Mock Lifecycle

    @Test("W3CWebDriverClient executes create, navigate, viewport calibration, screenshot, DOM measure, actions, and clean teardown")
    func w3cWebDriverFullLifecycle() async throws {
        let transport = MockW3CTransport(
            browserName: "chrome",
            browserVersion: "134.0.6998.89",
            driverCapabilityKey: "chrome",
            driverCapabilityValue: ["chromedriverVersion": "134.0.6998.89 (abcdef)"],
            initialInnerWidth: 1000,
            initialInnerHeight: 700,
            calibratedInnerWidth: 1024,
            calibratedInnerHeight: 720
        )
        let client = W3CWebDriverClient(transport: transport)
        let endpoint = URL(string: "http://127.0.0.1:9515")!

        // Non-loopback endpoint must be rejected with USAGE_ERROR
        do {
            _ = try await client.createSession(
                product: .chrome,
                endpoint: URL(string: "http://203.0.113.20:9515")!,
                guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true)
            )
            Issue.record("Expected nonLoopbackEndpoint error")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "USAGE_ERROR")
            #expect(error.exitCode == 2)
        }

        let session = try await client.createSession(
            product: .chrome,
            endpoint: endpoint,
            guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true),
            expectedBrowserVersion: "134.0.6998.89",
            expectedDriverVersion: "134.0.6998.89"
        )
        #expect(session.proof.targetId == "web-chrome")
        #expect(session.proof.driver == "chromedriver")
        #expect(session.proof.captureMode == .screenshotOnly)
        #expect(await client.activeSessionIds() == [session.sessionId])

        try await client.navigate(sessionId: session.sessionId, url: "http://127.0.0.1:4173/list")
        let viewport = try await client.calibrateViewport(
            sessionId: session.sessionId,
            targetCSSWidth: 1024,
            targetCSSHeight: 720
        )
        #expect(viewport.cssViewport == [1024, 720])

        let shot = try await client.screenshot(sessionId: session.sessionId)
        #expect(shot.captureMode == .screenshotOnly)
        #expect(shot.freshCapture == true)
        #expect(shot.pngData.starts(with: Data([0x89, 0x50, 0x4E, 0x47])))

        let dom = try await client.measureDOM(sessionId: session.sessionId, selectors: ["#filter-btn"])
        #expect(dom.accessibilitySource == .domInferred)
        #expect(dom.accessibilitySource.isSystemAX == false)
        #expect(dom.elements.first?.found == true)

        try await client.performKeyboardActions(sessionId: session.sessionId, keys: ["Escape"])
        try await client.performPointerClick(sessionId: session.sessionId, x: 120, y: 64)

        try await client.deleteSession(sessionId: session.sessionId)
        #expect(await client.activeSessionIds().isEmpty)
    }

    @Test("W3CWebDriverClient marks unreachable CSS viewport as INCOMPARABLE")
    func unreachableViewportReturnsIncomparable() async throws {
        let transport = MockW3CTransport(
            browserName: "safari",
            browserVersion: "18.3",
            driverCapabilityKey: "safari:driverVersion",
            driverCapabilityValue: "18.3",
            initialInnerWidth: 1018,
            initialInnerHeight: 720,
            calibratedInnerWidth: 1018,
            calibratedInnerHeight: 720
        )
        let client = W3CWebDriverClient(transport: transport)
        let session = try await client.createSession(
            product: .safari,
            endpoint: URL(string: "http://127.0.0.1:4444")!,
            guestBundle: WebGuestBundleInfo(
                bundleIdentifier: "com.apple.Safari",
                driverAvailable: true,
                safariWebDriverEnabled: true
            )
        )
        do {
            _ = try await client.calibrateViewport(
                sessionId: session.sessionId,
                targetCSSWidth: 1024,
                targetCSSHeight: 720,
                maxAttempts: 2
            )
            Issue.record("Expected unreachableViewport error")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "INCOMPARABLE_VIEWPORT")
            #expect(error.exitCode == 3)
        }
        await client.closeAllOwnedSessions()
        #expect(await client.activeSessionIds().isEmpty)
    }
}

// MARK: - Test Doubles

private struct MockWebCommandExecutor: RuntimeCommandExecutor {
    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        RuntimeCommandOutput(exitCode: 0)
    }
}

private actor MockW3CTransport: WebDriverHTTPTransport {
    let browserName: String
    let browserVersion: String
    let driverCapabilityKey: String
    let driverCapabilityValue: Any
    let initialInnerWidth: Int
    let initialInnerHeight: Int
    let calibratedInnerWidth: Int
    let calibratedInnerHeight: Int
    private var rectAdjusted = false

    init(
        browserName: String,
        browserVersion: String,
        driverCapabilityKey: String,
        driverCapabilityValue: Any,
        initialInnerWidth: Int,
        initialInnerHeight: Int,
        calibratedInnerWidth: Int,
        calibratedInnerHeight: Int
    ) {
        self.browserName = browserName
        self.browserVersion = browserVersion
        self.driverCapabilityKey = driverCapabilityKey
        self.driverCapabilityValue = driverCapabilityValue
        self.initialInnerWidth = initialInnerWidth
        self.initialInnerHeight = initialInnerHeight
        self.calibratedInnerWidth = calibratedInnerWidth
        self.calibratedInnerHeight = calibratedInnerHeight
    }

    func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
        let path = request.url.path
        if request.method == "POST" && path == "/session" {
            let caps: [String: Any] = [
                "browserName": browserName,
                "browserVersion": browserVersion,
                driverCapabilityKey: driverCapabilityValue,
            ]
            return try jsonResponse([
                "value": [
                    "sessionId": "wd-sess-1",
                    "capabilities": caps,
                ],
            ])
        }
        if request.method == "POST" && path.hasSuffix("/window/rect") {
            rectAdjusted = true
            return try jsonResponse(["value": ["width": calibratedInnerWidth + 16, "height": calibratedInnerHeight + 80]])
        }
        if request.method == "POST" && path.hasSuffix("/execute/sync") {
            let w = rectAdjusted ? calibratedInnerWidth : initialInnerWidth
            let h = rectAdjusted ? calibratedInnerHeight : initialInnerHeight
            let bodyText = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if bodyText.contains("querySelector") {
                return try jsonResponse([
                    "value": [
                        "url": "http://127.0.0.1:4173/list",
                        "readyState": "complete",
                        "fontsStatus": "loaded",
                        "stableAcrossTwoFrames": true,
                        "viewport": [
                            "innerWidth": w,
                            "innerHeight": h,
                            "outerWidth": w + 16,
                            "outerHeight": h + 80,
                            "devicePixelRatio": 2.0,
                        ],
                        "elements": [
                            [
                                "selector": "#filter-btn",
                                "found": true,
                                "x": 16.0,
                                "y": 24.0,
                                "width": 120.0,
                                "height": 36.0,
                                "visible": true,
                            ],
                        ],
                    ],
                ])
            }
            return try jsonResponse([
                "value": [
                    "innerWidth": w,
                    "innerHeight": h,
                    "outerWidth": w + 16,
                    "outerHeight": h + 80,
                    "devicePixelRatio": 2.0,
                ],
            ])
        }
        if request.method == "GET" && path.hasSuffix("/screenshot") {
            let minimalPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x00])
            return try jsonResponse(["value": minimalPNG.base64EncodedString()])
        }
        return try jsonResponse(["value": NSNull()])
    }

    private func jsonResponse(_ obj: [String: Any], status: Int = 200) throws -> WebDriverHTTPResponse {
        let data = try JSONSerialization.data(withJSONObject: obj)
        return WebDriverHTTPResponse(statusCode: status, body: data)
    }
}
