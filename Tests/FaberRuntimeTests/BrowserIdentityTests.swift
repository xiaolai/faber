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
        // The first pointer command updates the capability proof during dispatch.
        let pointer = try PreviewInputRequest(session: "console", epoch: 1, width: 2048, height: 1440,
            action: .init(op: .tap, norm: [0.5, 0.25]))
        let frame = try await client.consoleInput(sessionId: session.sessionId, request: pointer)
        #expect(frame == shot.pngData)
        try await client.performPointerClick(sessionId: session.sessionId, x: 120, y: 64)
        let scroll = try PreviewInputRequest(session: "console", epoch: 1, width: 2048, height: 1440,
            action: .init(op: .scroll, norm: [1, 1], delta: [0.2, -0.2]))
        _ = try await client.consoleInput(sessionId: session.sessionId, request: scroll)
        #expect(await transport.lastMotion == [1023, 719, 1, -1])
        let swipe = try PreviewInputRequest(session: "console", epoch: 1, width: 2048, height: 1440,
            action: .init(op: .swipe, xy: [0, 0], endXY: [2047, 1439], durationMs: 100))
        _ = try await client.consoleInput(sessionId: session.sessionId, request: swipe)
        #expect(await transport.lastMotion == [1023, 719])
        await transport.hidePage()
        do {
            _ = try await client.measureDOM(sessionId: session.sessionId, selectors: [])
            Issue.record("A hidden tab without animation frames cannot establish stability")
        } catch let WebBrowserIdentityError.protocolError(message) {
            #expect(message.contains("visible"))
        }
        #expect(try await client.consoleFrame(sessionId: session.sessionId) == frame)
        let resized = try PreviewInputRequest(session: "console", epoch: 1, width: 2000, height: 1440,
            action: .init(op: .tap, norm: [0.5, 0.25]))
        await #expect(throws: (any Error).self) {
            try await client.consoleInput(sessionId: session.sessionId, request: resized)
        }
        try await client.deleteSession(sessionId: session.sessionId)
        #expect(await client.activeSessionIds().isEmpty)
        await #expect(throws: (any Error).self) {
            try await client.consoleFrame(sessionId: session.sessionId)
        }
    }

    @Test("Safari accumulates wheel offsets across balanced input and resets on session reuse")
    func safariWheel() async throws {
        let transport = MockW3CTransport(browserName: "safari", browserVersion: "27.3",
            driverCapabilityKey: "safari:driverVersion", driverCapabilityValue: "27.3",
            initialInnerWidth: 1024, initialInnerHeight: 720, calibratedInnerWidth: 1024, calibratedInnerHeight: 720)
        let client = W3CWebDriverClient(transport: transport)
        for _ in 0..<2 {
            let live = try await client.createSession(product: .safari,
                endpoint: URL(string: "http://127.0.0.1:4444")!,
                guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.apple.Safari",
                    driverAvailable: true, safariWebDriverEnabled: true))
            for (delta, expected) in [(12, 6), (12, 12), (-30, -3)] {
                let input = try PreviewInputRequest(session: "console", epoch: 1, width: 2048, height: 1440,
                    action: .init(op: .scroll, norm: [0.5, 0.5], delta: [0, Double(delta)]))
                _ = try await client.consoleInput(sessionId: live.sessionId, request: input)
                #expect(await transport.lastMotion == [512, 360, 0, expected])
                try await client.performPointerClick(sessionId: live.sessionId, x: 50, y: 65)
                try await client.performKeyboardActions(sessionId: live.sessionId, keys: ["Escape"])
                #expect(await transport.releases == 0)
            }
            try await client.deleteSession(sessionId: live.sessionId)
        }
    }

    @Test("Safari resets wheel offset after successful DELETE /actions on failure and locks uncertain on failed release")
    func safariWheelFailureRecovery() async throws {
        let transport = MockW3CTransport(browserName: "safari", browserVersion: "27.3",
            driverCapabilityKey: "safari:driverVersion", driverCapabilityValue: "27.3",
            initialInnerWidth: 1024, initialInnerHeight: 720, calibratedInnerWidth: 1024, calibratedInnerHeight: 720)
        let client = W3CWebDriverClient(transport: transport)
        let live = try await client.createSession(product: .safari,
            endpoint: URL(string: "http://127.0.0.1:4444")!,
            guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.apple.Safari",
                driverAvailable: true, safariWebDriverEnabled: true))
        let scroll = try PreviewInputRequest(session: "console", epoch: 1, width: 2048, height: 1440,
            action: .init(op: .scroll, norm: [0.5, 0.5], delta: [0, 12]))
        _ = try await client.consoleInput(sessionId: live.sessionId, request: scroll)
        #expect(await transport.lastMotion == [512, 360, 0, 6])

        // Fail POST /actions while DELETE /actions succeeds -> wheel state resets to 0.
        await transport.configureActionFault(failPost: true, failRelease: false)
        await #expect(throws: Error.self) {
            _ = try await client.consoleInput(sessionId: live.sessionId, request: scroll)
        }
        #expect(await transport.releases == 1)

        await transport.configureActionFault(failPost: false, failRelease: false)
        _ = try await client.consoleInput(sessionId: live.sessionId, request: scroll)
        #expect(await transport.lastMotion == [512, 360, 0, 6])

        // Fail both POST /actions and DELETE /actions -> wheel state marked uncertain and rejected.
        await transport.configureActionFault(failPost: true, failRelease: true)
        await #expect(throws: Error.self) {
            _ = try await client.consoleInput(sessionId: live.sessionId, request: scroll)
        }
        await transport.configureActionFault(failPost: false, failRelease: false)
        await #expect(throws: Error.self) {
            _ = try await client.consoleInput(sessionId: live.sessionId, request: scroll)
        }
        try await client.deleteSession(sessionId: live.sessionId)
    }

    @Test("Occluded Safari needs two equal, viewport-sized screenshots bracketed by unchanged page measurements")
    func occludedSafari() async throws {
        for mode in ["stable", "pixels", "geometry", "size", "revealed"] {
            let transport = MockW3CTransport(
                browserName: "safari", browserVersion: "18.3",
                driverCapabilityKey: "safari:driverVersion", driverCapabilityValue: "18.3",
                initialInnerWidth: mode == "size" ? 40 : 8, initialInnerHeight: 8,
                calibratedInnerWidth: 8, calibratedInnerHeight: 8, driftOnPostScreenshot: mode == "geometry")
            let client = W3CWebDriverClient(transport: transport)
            let session = try await client.createSession(product: .safari,
                endpoint: URL(string: "http://127.0.0.1:4444")!,
                guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.apple.Safari",
                    driverAvailable: true, safariWebDriverEnabled: true))
            await transport.hidePage(changePixels: mode == "pixels", revealAfterPair: mode == "revealed")
            if mode == "revealed" {
                let frame = try await client.measuredConsoleFrame(sessionId: session.sessionId)
                #expect(frame.captureKind == .sampledPreview)
                #expect(await transport.hiddenScreenshots == 2)
                #expect(frame.png.count == 12)
                continue
            }
            if mode == "stable" {
                let shot = try await client.screenshot(sessionId: session.sessionId)
                #expect(shot.stableBeforeAndAfter)
                #expect(shot.measurement?.stableAcrossTwoFrames == true)
                #expect(await transport.hiddenScreenshots == 2)
            } else {
                await #expect(throws: WebBrowserIdentityError.self) {
                    try await client.screenshot(sessionId: session.sessionId)
                }
            }
        }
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

    // MARK: - High 2: Truthful Capability Probing, Safari Unknown Driver, Two-RAF Stability & DELETE Lifecycle

    @Test("Safari lacking safari:driverVersion reports 'unknown' instead of borrowing browserVersion")
    func safariUnknownDriverVersionNeverBorrowsBrowserVersion() async throws {
        let transport = MockW3CTransport(
            browserName: "safari",
            browserVersion: "18.3",
            driverCapabilityKey: nil,
            driverCapabilityValue: nil,
            initialInnerWidth: 1024,
            initialInnerHeight: 720,
            calibratedInnerWidth: 1024,
            calibratedInnerHeight: 720
        )
        let client = W3CWebDriverClient(transport: transport)
        let safariBundle = WebGuestBundleInfo(
            bundleIdentifier: "com.apple.Safari",
            driverAvailable: true,
            safariWebDriverEnabled: true
        )

        let session = try await client.createSession(
            product: .safari,
            endpoint: URL(string: "http://127.0.0.1:4444")!,
            guestBundle: safariBundle
        )
        #expect(session.proof.browserVersion == "18.3")
        #expect(session.proof.driverVersion == "unknown")
        #expect(session.proof.driverVersion != session.proof.browserVersion)
        try await client.deleteSession(sessionId: session.sessionId)

        // Pinning a concrete driver version MUST reject "unknown" with VERSION_DRIFT
        do {
            _ = try await client.createSession(
                product: .safari,
                endpoint: URL(string: "http://127.0.0.1:4444")!,
                guestBundle: safariBundle,
                expectedBrowserVersion: "18.3",
                expectedDriverVersion: "18.3"
            )
            Issue.record("Expected VERSION_DRIFT when Safari driverVersion is unknown but 18.3 was pinned")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "VERSION_DRIFT")
            #expect(error.exitCode == 3)
        }
    }

    @Test("Handshake does not hardcode capabilities true; probeCapabilities probes each capability individually")
    func capabilityProbingIndividualAndTruthful() async throws {
        let transport = MockW3CTransport(
            browserName: "chrome",
            browserVersion: "134.0.6998.89",
            driverCapabilityKey: "chrome",
            driverCapabilityValue: ["chromedriverVersion": "134.0.6998.89 (abc)"],
            initialInnerWidth: 1024,
            initialInnerHeight: 720,
            calibratedInnerWidth: 1024,
            calibratedInnerHeight: 720,
            failScreenshot: true
        )
        let client = W3CWebDriverClient(transport: transport)
        let session = try await client.createSession(
            product: .chrome,
            endpoint: URL(string: "http://127.0.0.1:9515")!,
            guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true)
        )

        // Handshake alone only proves canLaunch; other capabilities are unprobed (false)
        #expect(session.proof.capabilities.canLaunch == true)
        #expect(session.proof.capabilities.canNavigate == false)
        #expect(session.proof.capabilities.canInput == false)
        #expect(session.proof.capabilities.canScreenshot == false)
        #expect(session.proof.capabilities.canMeasureDOM == false)
        #expect(session.proof.capabilities.capabilitySources["navigate"] == "unprobed")

        // Probing individually records true for working capabilities and false for failing screenshot
        let probed = try await client.probeCapabilities(sessionId: session.sessionId)
        #expect(probed.canLaunch == true)
        #expect(probed.canNavigate == true)
        #expect(probed.canMeasureDOM == true)
        #expect(probed.canInput == true)
        #expect(probed.canScreenshot == false)
        #expect(probed.capabilitySources["navigate"] == "webdriver-url-probe")
        #expect(probed.capabilitySources["measureDOM"] == "webdriver-execute-probe")
        #expect(probed.capabilitySources["input"] == "webdriver-actions-probe")
        #expect(probed.capabilitySources["screenshot"]?.hasPrefix("probe-failed:") == true)

        try await client.deleteSession(sessionId: session.sessionId)
    }

    @Test("measureDOM awaits document.fonts.ready + two RAF ticks and screenshot detects pre/post geometry drift")
    func twoRAFAndPrePostScreenshotStabilityCheck() async throws {
        let transport = MockW3CTransport(
            browserName: "firefox",
            browserVersion: "136.0",
            driverCapabilityKey: "moz:geckodriverVersion",
            driverCapabilityValue: "0.36.0",
            initialInnerWidth: 1024,
            initialInnerHeight: 720,
            calibratedInnerWidth: 1024,
            calibratedInnerHeight: 720,
            driftOnPostScreenshot: true
        )
        let client = W3CWebDriverClient(transport: transport)
        let session = try await client.createSession(
            product: .firefox,
            endpoint: URL(string: "http://127.0.0.1:4445")!,
            guestBundle: WebGuestBundleInfo(bundleIdentifier: "org.mozilla.firefox", driverAvailable: true)
        )

        let shot = try await client.screenshot(sessionId: session.sessionId, stabilitySelectors: ["#filter-btn"])
        #expect(shot.stableBeforeAndAfter == false)
        #expect(await transport.seenFontsReadyAndRAF == true)
        #expect(await transport.executeAsyncCount == 2)

        try await client.deleteSession(sessionId: session.sessionId)
    }

    @Test("deleteSession retains session registration and budget when DELETE fails until exit is confirmed")
    func deleteSessionRetainsRegistrationUntilConfirmed() async throws {
        let transport = MockW3CTransport(
            browserName: "chrome",
            browserVersion: "134.0.6998.89",
            driverCapabilityKey: "chrome",
            driverCapabilityValue: ["chromedriverVersion": "134.0.6998.89 (abc)"],
            initialInnerWidth: 1024,
            initialInnerHeight: 720,
            calibratedInnerWidth: 1024,
            calibratedInnerHeight: 720,
            failDeleteCount: 1
        )
        let client = W3CWebDriverClient(transport: transport)
        let session = try await client.createSession(
            product: .chrome,
            endpoint: URL(string: "http://127.0.0.1:9515")!,
            guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true)
        )
        #expect(await client.activeSessionIds() == [session.sessionId])

        // First DELETE fails -> session MUST remain registered and budgeted!
        await #expect(throws: WebBrowserIdentityError.self) {
            try await client.deleteSession(sessionId: session.sessionId)
        }
        #expect(await client.activeSessionIds() == [session.sessionId])

        // Second DELETE succeeds -> session is now removed
        try await client.deleteSession(sessionId: session.sessionId)
        #expect(await client.activeSessionIds().isEmpty)
    }

    @Test("Blocker 4: identity mismatch DELETE teardown failure is surfaced and session remains tracked for retry")
    func identityMismatchDeleteFailureSurfacedAndTracked() async throws {
        let transport = MockW3CTransport(
            browserName: "chromium",
            browserVersion: "134.0.0.0",
            driverCapabilityKey: "chrome",
            driverCapabilityValue: ["chromedriverVersion": "134.0.0.0 (abc)"],
            initialInnerWidth: 1024,
            initialInnerHeight: 720,
            calibratedInnerWidth: 1024,
            calibratedInnerHeight: 720,
            failDeleteCount: 1
        )
        let client = W3CWebDriverClient(transport: transport)
        do {
            _ = try await client.createSession(
                product: .chrome,
                endpoint: URL(string: "http://127.0.0.1:9515")!,
                guestBundle: WebGuestBundleInfo(bundleIdentifier: "com.google.Chrome", driverAvailable: true)
            )
            Issue.record("Expected teardownFailed error when DELETE fails after identity mismatch")
        } catch let error as WebBrowserIdentityError {
            #expect(error.code == "TEARDOWN_FAILED")
            #expect(error.exitCode == 5)
            #expect(error.localizedDescription.contains("IDENTITY_MISMATCH"))
            #expect(error.localizedDescription.contains("wd-sess-1"))
        }

        // Session MUST remain tracked in activeSessionIds so it is not leaked untracked.
        #expect(await client.activeSessionIds() == ["wd-sess-1"])

        // Retry DELETE succeeds and clears the tracked leaked session.
        try await client.deleteSession(sessionId: "wd-sess-1")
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
    let driverCapabilityKey: String?
    let driverCapabilityValue: Any?
    let initialInnerWidth: Int
    let initialInnerHeight: Int
    let calibratedInnerWidth: Int
    let calibratedInnerHeight: Int
    let failScreenshot: Bool
    let driftOnPostScreenshot: Bool
    private var remainingDeleteFailures: Int
    private var rectAdjusted = false
    private(set) var executeAsyncCount = 0
    private(set) var seenFontsReadyAndRAF = false
    private var hidden = false
    private(set) var hiddenScreenshots = 0
    private var changePixels = false
    private var revealAfterPair = false
    func hidePage(changePixels: Bool = false, revealAfterPair: Bool = false) {
        self.revealAfterPair = revealAfterPair
        hidden = true
        self.changePixels = changePixels
    }

    init(
        browserName: String,
        browserVersion: String,
        driverCapabilityKey: String?,
        driverCapabilityValue: Any?,
        initialInnerWidth: Int,
        initialInnerHeight: Int,
        calibratedInnerWidth: Int,
        calibratedInnerHeight: Int,
        failScreenshot: Bool = false,
        driftOnPostScreenshot: Bool = false,
        failDeleteCount: Int = 0
    ) {
        self.browserName = browserName
        self.browserVersion = browserVersion
        self.driverCapabilityKey = driverCapabilityKey
        self.driverCapabilityValue = driverCapabilityValue
        self.initialInnerWidth = initialInnerWidth
        self.initialInnerHeight = initialInnerHeight
        self.calibratedInnerWidth = calibratedInnerWidth
        self.calibratedInnerHeight = calibratedInnerHeight
        self.failScreenshot = failScreenshot
        self.driftOnPostScreenshot = driftOnPostScreenshot
        self.remainingDeleteFailures = failDeleteCount
    }

    private(set) var releases = 0
    private(set) var lastMotion: [Int] = []
    private var failPostActions = false
    private var failReleaseActions = false
    func configureActionFault(failPost: Bool, failRelease: Bool) {
        failPostActions = failPost
        failReleaseActions = failRelease
    }
    func send(_ request: WebDriverHTTPRequest) async throws -> WebDriverHTTPResponse {
        if request.method == "DELETE" && request.url.lastPathComponent == "actions" {
            releases += 1
            if failReleaseActions {
                return try jsonResponse(["value": ["error": "unknown error", "message": "release failed"]], status: 500)
            }
            return try jsonResponse(["value": NSNull()])
        }
        if request.method == "POST" && request.url.lastPathComponent == "actions" && failPostActions {
            return try jsonResponse(["value": ["error": "unknown error", "message": "post failed"]], status: 500)
        }
        if request.url.lastPathComponent == "actions", let body = request.body,
           let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
           let sources = json["actions"] as? [[String: Any]],
           let steps = sources.first?["actions"] as? [[String: Any]],
           let motion = steps.last(where: { $0["x"] != nil }) {
            lastMotion = ["x", "y", "deltaX", "deltaY"].compactMap { motion[$0] as? Int }
        }
        let path = request.url.path
        if request.method == "POST" && path == "/session" {
            var caps: [String: Any] = [
                "browserName": browserName,
                "browserVersion": browserVersion,
            ]
            if let key = driverCapabilityKey, let val = driverCapabilityValue {
                caps[key] = val
            }
            return try jsonResponse([
                "value": [
                    "sessionId": "wd-sess-1",
                    "capabilities": caps,
                ],
            ])
        }
        if request.method == "DELETE" && path == "/session/wd-sess-1" {
            if remainingDeleteFailures > 0 {
                remainingDeleteFailures -= 1
                return try jsonResponse([
                    "value": ["error": "session not deleted", "message": "transient delete failure"],
                ], status: 500)
            }
            return try jsonResponse(["value": NSNull()])
        }
        if request.method == "GET" && path.hasSuffix("/url") {
            return try jsonResponse(["value": "http://127.0.0.1:4173/list"])
        }
        if request.method == "POST" && path.hasSuffix("/window/rect") {
            rectAdjusted = true
            return try jsonResponse(["value": ["width": calibratedInnerWidth + 16, "height": calibratedInnerHeight + 80]])
        }
        if request.method == "POST" && path.hasSuffix("/execute/async") {
            executeAsyncCount += 1
            let w = rectAdjusted ? calibratedInnerWidth : initialInnerWidth
            let h = rectAdjusted ? calibratedInnerHeight : initialInnerHeight
            let bodyText = request.body.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            if bodyText.contains("document.fonts") && bodyText.contains("requestAnimationFrame") {
                seenFontsReadyAndRAF = true
            }
            if revealAfterPair && hiddenScreenshots == 2 { hidden = false }
            let occluded = hidden && browserName == "safari" && bodyText.contains("faberOccluded")
            if hidden && !occluded && bodyText.contains("faberFrameTimeout") && bodyText.contains("clearTimeout") {
                return try jsonResponse(["value": ["faberFrameTimeout": true, "hidden": true]])
            }
            let shiftedX = (driftOnPostScreenshot && executeAsyncCount >= 2) ? 48.0 : 16.0
            return try jsonResponse([
                "value": [
                    "url": "http://127.0.0.1:4173/list",
                    "readyState": "complete",
                    "fontsStatus": "loaded",
                    "stableAcrossTwoFrames": !occluded,
                    "faberOccluded": occluded,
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
                            "x": shiftedX,
                            "y": 24.0,
                            "width": 120.0,
                            "height": 36.0,
                            "visible": true,
                        ],
                    ],
                ],
            ])
        }
        if request.method == "POST" && path.hasSuffix("/execute/sync") {
            let w = rectAdjusted ? calibratedInnerWidth : initialInnerWidth
            let h = rectAdjusted ? calibratedInnerHeight : initialInnerHeight
            return try jsonResponse([
                "value": [
                    "readyState": "complete",
                    "innerWidth": w,
                    "innerHeight": h,
                    "outerWidth": w + 16,
                    "outerHeight": h + 80,
                    "devicePixelRatio": 2.0,
                ],
            ])
        }
        if request.method == "POST" && path.hasSuffix("/element") && hidden && browserName == "safari" {
            return try jsonResponse(["value": ["element-6066-11e4-a52e-4f735466cecf": "root-1"]])
        }
        if request.method == "GET" && path.hasSuffix("/screenshot") {
            if failScreenshot {
                return try jsonResponse([
                    "value": ["error": "unable to capture screen", "message": "screenshot disabled"],
                ], status: 500)
            }
            if hidden && browserName == "safari" && path.hasSuffix("/element/root-1/screenshot") {
                hiddenScreenshots += 1
                let pixelData = changePixels && hiddenScreenshots > 1
                    ? "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAAAAAA6mKC9AAAAD0lEQVR4nGP4jwYYRrYAAID5/wEokJxdAAAAAElFTkSuQmCC"
                    : "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAAAAAA6mKC9AAAADUlEQVR4nGNgGAXIAAABEAABoJMRpQAAAABJRU5ErkJggg=="
                return try jsonResponse(["value": pixelData])
            }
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
