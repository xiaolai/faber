#if !FABER_APP_STORE
import CoreGraphics
import FaberProtocol
import FaberRuntime
import Foundation
import ImageIO
import Synchronization
import Testing
@testable import FaberDaemonCore

@Suite("Parity verification through managed guest WebDriver")
struct ParityWebDriverTests {
    @Test func runnerRequiresExplicitDevOptIn() {
        typealias Site = GuestWebDriverTransport.Site
        for env in [[:], ["FABER_W3C_RUNNER": "true"], ["FABER_W3C_CHROME_URL": "http://localhost:9515"]] {
            #expect(Site(env) == .guest)
        }
        let explicit = Site(["FABER_W3C_RUNNER": "dedicated-test-machine"])
        #if FABER_DEV
        #expect(explicit == .dedicatedRunner)
        #expect(explicit.identity != Site.guest.identity)
        #expect(explicit.command("/usr/bin/curl", ["-q"]).executable == "/usr/bin/curl")
        #else
        #expect(explicit == .guest)
        #endif
    }

    private func command(_ browser: ParityBrowser, _ action: ParityAction) -> ParityCommand {
        ParityCommand(session: browser.rawValue, browser: browser, action: action,
                      url: "https://example.test/", width: 320, height: 240, theme: "system", locale: "system")
    }

    @Test("Independent drivers with overlapping session IDs, verified brand and live DOM")
    func isolatedSessions() async throws {
        let guest = ParityGuest()
        let driver = ParityWebDriver(executor: guest, environment: ParityGuest.endpoints)
        let browsers: [(ParityBrowser, WebBrowserProduct)] = [(.webkit, .safari), (.chromium, .chrome), (.firefox, .firefox)]
        for (browser, product) in browsers {
            let opened = try await driver.perform(command(browser, .open))
            let page = try #require(opened)
            #expect(page.version.contains(product.driverName))
            let bundle = try #require(product.expectedBundleIdentifiers.first)
            #expect(page.version.contains(bundle))
            #expect(page.elements.first?.text == product.rawValue)
            #expect(page.warnings.isEmpty)
        }
        var scroll = command(.chromium, .scroll)
        scroll.scroll = 0.65
        let scrolled = try await driver.perform(scroll)
        #expect(scrolled?.scroll == 0.65)
        var navigate = command(.webkit, .navigate)
        navigate.url += "next"
        navigate.theme = "dark"
        navigate.locale = "fr-FR"
        let next = try await driver.perform(navigate)
        #expect(next?.url == navigate.url)
        #expect(next?.warnings.count == 2)
        let refreshed = try await driver.perform(command(.webkit, .reload))
        #expect(refreshed?.url == navigate.url)
        #expect(guest.state.withLock { $0.reloads } == [.safari])
        let untouched = try await driver.perform(command(.firefox, .capture))
        #expect(untouched?.url == "https://example.test/")
        #expect(untouched?.scroll == 0)
        for (browser, _) in browsers {
            _ = try await driver.perform(command(browser, .close))
        }
        #expect(guest.state.withLock { $0.closed } == [.safari, .chrome, .firefox])
    }

    @Test("Invalid scroll and mismatched product are rejected before modifying the session")
    func mismatchedDriver() async throws {
        let guest = ParityGuest()
        let driver = ParityWebDriver(executor: guest, environment: ParityGuest.endpoints)
        _ = try await driver.perform(command(.chromium, .open))
        var mismatch = command(.webkit, .navigate)
        mismatch.session = ParityBrowser.chromium.rawValue
        let before = guest.state.withLock { $0.calls }
        await #expect(throws: WebBrowserIdentityError.self) { try await driver.perform(mismatch) }
        let missing = command(.chromium, .scroll)
        await #expect(throws: WebBrowserIdentityError.self) { try await driver.perform(missing) }
        #expect(guest.state.withLock { $0.calls } == before)
        _ = try await driver.perform(command(.chromium, .close))
    }

    @Test("Verified scrolling warns only beyond one percentage point")
    func scrollBoundary() async throws {
        let guest = ParityGuest()
        let driver = ParityWebDriver(executor: guest, environment: ParityGuest.endpoints)
        _ = try await driver.perform(command(.chromium, .open))
        var scroll = command(.chromium, .scroll)
        scroll.scroll = 0.50
        guest.state.withLock { $0.reportedScroll = 0.51 }
        let aligned = try await driver.perform(scroll)
        #expect(aligned?.warnings == [])
        guest.state.withLock { $0.reportedScroll = 0.52 }
        let missed = try await driver.perform(scroll)
        #expect(missed?.warnings == ["The page could not reach the requested scroll position."])
        _ = try await driver.perform(command(.chromium, .close))
    }

    @Test("An explicit missing session releases the column for another open")
    func alreadyClosed() async throws {
        let guest = ParityGuest()
        let driver = ParityWebDriver(executor: guest, environment: ParityGuest.endpoints)
        _ = try await driver.perform(command(.chromium, .open))
        guest.state.withLock { $0.deleteError = (404, "invalid session id") }
        _ = try await driver.perform(command(.chromium, .close))
        _ = try await driver.perform(command(.chromium, .open))
        _ = try await driver.perform(command(.chromium, .close))
        #expect(guest.state.withLock { $0.closed } == [.chrome])
    }

    @Test("Other DELETE failures keep ownership until a retry succeeds", arguments: [404, 500])
    func retryClose(_ status: Int) async throws {
        let guest = ParityGuest()
        let driver = ParityWebDriver(executor: guest, environment: ParityGuest.endpoints)
        _ = try await driver.perform(command(.chromium, .open))
        guest.state.withLock { $0.deleteError = (status, status == 404 ? "unknown command" : "invalid session id") }
        await #expect(throws: WebBrowserIdentityError.self) { try await driver.perform(command(.chromium, .close)) }
        #expect(guest.state.withLock { $0.closed.isEmpty })
        _ = try await driver.perform(command(.chromium, .close))
        #expect(guest.state.withLock { $0.closed } == [.chrome])
    }

    @Test("Missing or remote endpoints cannot launch a browser")
    func missingEndpoint() async throws {
        let guest = ParityGuest()
        let driver = ParityWebDriver(executor: guest, environment: ["FABER_W3C_CHROME_URL": "http://example.test:9515"])
        for browser in ParityBrowser.allCases {
            await #expect(throws: WebBrowserIdentityError.self) { try await driver.perform(command(browser, .open)) }
        }
        #expect(guest.state.withLock { $0.calls } == 0)
    }

    @Test("Reject false identity, changing DOM and mismatched pixels, closing the failed session",
          arguments: [ParityGuest.Fault.identity, .moving, .dpr, .redirect])
    fileprivate func invalidEvidence(_ fault: ParityGuest.Fault) async throws {
        let guest = ParityGuest(fault: fault)
        let driver = ParityWebDriver(executor: guest, environment: ParityGuest.endpoints)
        await #expect(throws: WebBrowserIdentityError.self) { try await driver.perform(command(.chromium, .open)) }
        #expect(guest.state.withLock { $0.closed } == [.chrome])
        await #expect(throws: WebBrowserIdentityError.self) { try await driver.perform(command(.chromium, .capture)) }
    }
}

/// Simulate only the argv accepted by the managed macOS guest. Unexpected
/// commands (including pointer dispatch or a host browser launch) fail the test.
private final class ParityGuest: RuntimeCommandExecutor {
    enum Fault: Sendable { case identity, moving, dpr, redirect }
    struct State {
        var calls = 0
        var urls: [WebBrowserProduct: String] = [:]
        var positions: [WebBrowserProduct: Double] = [:]
        var reportedScroll: Double?
        var reloads: [WebBrowserProduct] = []
        var closed: [WebBrowserProduct] = []
        var deleteError: (status: Int, code: String)?
    }

    static let endpoints = ["FABER_W3C_SAFARI_URL": "http://localhost:4444", "FABER_W3C_CHROME_URL": "http://localhost:9515",
                            "FABER_W3C_FIREFOX_URL": "http://localhost:4445"]
    let state = Mutex(State())
    let fault: Fault?
    init(fault: Fault? = nil) { self.fault = fault }

    private static let image: String = {
        let ctx = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return (data as Data).base64EncodedString()
    }()

    func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
        let args = spec.arguments
        state.withLock { $0.calls += 1 }
        guard spec.executable == "tart", args.starts(with: ["exec", LocalVMManager.defaultVMName(for: .macos), "--"]),
              let last = args.last else { throw POSIXError(.EINVAL) }
        if args.contains("/usr/bin/plutil") {
            let product: WebBrowserProduct = last.contains("Safari") ? .safari : last.contains("Chrome") ? .chrome : .firefox
            return .init(exitCode: 0, stdoutString: args.contains("CFBundleIdentifier") ? product.expectedBundleIdentifiers.first! : "26.1")
        }
        if args.contains("/usr/bin/safaridriver") { return .init(exitCode: 0, stdoutString: "26.1") }
        guard args.contains("/usr/bin/curl"), let url = URL(string: last), url.host == "localhost" else { throw POSIXError(.EINVAL) }
        let product: WebBrowserProduct = url.port == 4444 ? .safari : url.port == 9515 ? .chrome : .firefox
        let body: [String: Any]
        if let index = args.firstIndex(of: "--data-raw") {
            body = try JSONSerialization.jsonObject(with: Data(args[index + 1].utf8)) as? [String: Any] ?? [:]
        } else {
            body = [:]
        }
        let script = body["script"] as? String ?? ""
        let value: Any
        switch url.path {
        case "/status":
            value = ["ready": true]
        case "/session":
            let capabilities: [String: Any] = ["browserName": fault == .identity ? "chromium" : product.rawValue,
                "browserVersion": "26.1", "faber:driverName": product.driverName, "faber:driverVersion": "26.1"]
            value = ["sessionId": "same", "capabilities": capabilities] as [String: Any]
        case "/session/same" where args.contains("DELETE"):
            let failure = state.withLock { state in
                defer { state.deleteError = nil }
                return state.deleteError
            }
            if let failure {
                let response = try JSONSerialization.data(withJSONObject: ["value": ["error": failure.code]])
                return .init(exitCode: 0, stdoutString: String(decoding: response, as: UTF8.self) + "\n\(failure.status)")
            }
            state.withLock { $0.closed.append(product) }
            value = NSNull()
        case "/session/same/url":
            state.withLock { $0.urls[product] = body["url"] as? String }
            value = NSNull()
        case "/session/same/refresh":
            state.withLock { $0.reloads.append(product) }
            value = NSNull()
        case "/session/same/execute/sync" where script.contains("window.scrollTo"):
            state.withLock { $0.positions[product] = (body["args"] as? [Double])?.first }
            value = NSNull()
        case "/session/same/execute/sync" where script.contains("innerWidth"):
            value = ["innerWidth": 320, "innerHeight": 240, "devicePixelRatio": 1]
        case "/session/same/execute/async" where script.contains(ParityDOM.measure):
            let snapshot = state.withLock { $0 }
            let item: [String: Any] = ["key": "link", "tag": "a", "text": product.rawValue,
                "x": fault == .moving ? snapshot.calls : 0, "y": 0, "width": 30, "height": 20,
                "styles": [String: String](), "clipped": false]
            value = ["url": fault == .redirect ? "https://example.test/?unexpected#different" : snapshot.urls[product] ?? "", "width": 320, "height": 240, "dpr": fault == .dpr ? 2 : 1,
                     "locale": "en-US", "theme": "light", "scroll": snapshot.reportedScroll ?? snapshot.positions[product] ?? 0,
                     "elements": [item]] as [String: Any]
        case "/session/same/screenshot":
            value = Self.image
        default:
            throw POSIXError(.EINVAL)
        }
        let response = try JSONSerialization.data(withJSONObject: ["value": value])
        return .init(exitCode: 0, stdoutString: String(decoding: response, as: UTF8.self) + "\n200")
    }
}
#endif
