import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Browser workflow")
struct BrowserWorkflowTests {
    @Test func sessionEvidenceAndGeometryMustAgree() {
        #expect(AdapterWorkflow.driverOwner(verified: false, exists: false, same: false) == .reject)
        #expect(AdapterWorkflow.driverOwner(verified: true, exists: true, same: false) == .reject)
        #expect(AdapterWorkflow.driverOwner(verified: true, exists: true, same: true) == .reuse)
        #expect(!AdapterWorkflow.matrixReady(stable: true, gradable: true, identity: true, route: false))
        #expect(!AdapterWorkflow.effectProof(changed: true, matched: true, gradable: false, consistent: true))
        #expect(AdapterWorkflow.daemonReservation(formal: false, remote: true, desktop: true) == .remote)
        #expect(AdapterWorkflow.shutdownLane(mobile: false, windows: true, suspended: true, web: false) == .suspended)
        #expect(AdapterWorkflow.guestShutdown(remote: false, managed: true, shared: true) == .detach)
        #expect(AdapterWorkflow.guestShutdown(remote: false, managed: false, shared: false) == .reject)
        #expect(AdapterWorkflow.bridgeGeometry(width: true, height: false, positive: true, scale: true) == .reject)
        #expect(AdapterWorkflow.rasterScale(width: 400, height: 250, pixels: (800, 501)) == 2)
        #expect(AdapterWorkflow.rasterScale(width: 400, height: 250, pixels: (800, 502)) == nil)
        #expect(AdapterWorkflow.rasterScale(width: 0, height: 250, pixels: (800, 500)) == nil)
        #expect(AdapterWorkflow.rasterScale(width: 1, height: .nan, pixels: (800, 500)) == nil)
    }

    @Test func runtimeRepliesAndScopeAreFailClosed() {
        #expect(BrowserRuntime.reply(success: false, stale: false, unknown: false) == .reject)
        #expect(BrowserRuntime.reply(success: false, stale: true, unknown: false) == .typed)
        #expect(BrowserRuntime.helper(busy: false, running: false, known: true, opening: false, closing: true) == .closed)
        #expect(BrowserRuntime.helper(busy: true, running: true, known: true, opening: true, closing: false) == .busy)
        #expect(BrowserRuntime.desktop(capture: false, tree: false) == .both)
        #expect(BrowserRuntime.selector(operation: true, latest: true, direct: true) == .latest)
        #expect(BrowserRuntime.selector(operation: false, latest: true, direct: true) == .direct)
        #expect(BrowserRuntime.action(point: true, end: true, budget: false, scroll: true, located: false) == .reject)
        #expect(BrowserRuntime.result(expected: true, observed: false, same: false) == .unverified)
        #expect(WebControlPlane.join(app: "https://example.invalid", open: "//other.invalid") == "https://example.invalid")
    }

    @Test func viewportOverflowAndEpochExhaustionCannotDispatch() async throws {
        #expect(BrowserRuntime.resize(css: (.max, 300), inner: (120, 100), outer: (140, 120), remaining: 1) == .unavailable)
        #expect(BrowserRuntime.resize(css: (400, 300), inner: (120, 100), outer: (140, 120), remaining: 1) == .set(420, 320))
        #expect(BrowserRuntime.epoch(current: .max, supplied: nil) == nil)
        #expect(BrowserRuntime.epoch(current: .max, supplied: 1) == 1)
        let transport = InMemoryWebTransport()
        let driver = WebDriver(transport: transport, artifacts: FileManager.default.temporaryDirectory)
        try await driver.open(session: "web", url: "https://example.invalid", width: 120, height: 100, epoch: .max)
        await #expect(throws: AgentContractError.self) {
            try await driver.navigate(session: "web", url: "https://example.invalid/b", width: 120, height: 100)
        }
        #expect(await driver.epoch(of: "web") == .max)
    }

    @Test func sameEpochReplacementRejectsEarlierSnapshot() async throws {
        let transport = BrokenCapture()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let driver = WebDriver(transport: transport, artifacts: dir)
        try await driver.open(session: "web", url: "https://example.invalid", width: 120, height: 100)
        await transport.reopenWhenCapturing(driver)
        do {
            _ = try await driver.inspect(InspectRequest(session: "web", epoch: 1, som: false, timeoutMs: 1_000))
            Issue.record("A capture from a replaced session was accepted.")
        } catch let failure as AgentFailure {
            #expect(failure.code == .staleRef)
        }
        #expect(!FileManager.default.fileExists(atPath: dir.path))
    }

    @Test func closingReleasesDriverAndContext() async throws {
        let transport = InMemoryWebTransport()
        let plane = WebControlPlane(transport: transport, artifacts: FileManager.default.temporaryDirectory)
        let slot = try await plane.up(targetId: "browser", url: "https://example.invalid/home",
                                      width: 120, height: 100, platform: .web)
        #expect(await plane.driver.epoch(of: slot.session) != nil)
        _ = try await plane.down(targetId: slot.targetId)
        #expect(await plane.driver.epoch(of: slot.session) == nil)
        #expect(await plane.list().isEmpty)
        await #expect(throws: (any Error).self) { try await transport.snapshot(session: slot.session) }
    }

    @Test func themeEditForwardsOnlySupportedSchemesAndPublishesAfterSuccess() async throws {
        let transport = BrokenCapture()
        let plane = WebControlPlane(transport: transport, artifacts: FileManager.default.temporaryDirectory)
        let slot = try await plane.up(targetId: "web", url: "https://example.invalid/home",
                                      width: 120, height: 100, platform: .web)
        await #expect(throws: (any Error).self) { try await plane.set(targetId: "web", theme: "invalid") }
        await transport.failNextNavigation()
        await #expect(throws: (any Error).self) { try await plane.set(targetId: "web", theme: "dark") }
        #expect(await plane.list().first?.theme == "light")
        #expect(await plane.list().first?.latestEpoch == slot.latestEpoch)
        let changed = try await plane.set(targetId: "web", theme: "dark")
        #expect(await transport.schemes == ["light", "dark", "dark"])
        #expect(changed.theme == "dark")
        #expect(changed.latestEpoch != slot.latestEpoch)
        let driverEpoch = await plane.driver.epoch(of: slot.session)
        #expect(changed.latestEpoch == driverEpoch)
    }

    @Test func themeEditInvalidatesTheBoundSnapshot() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plane = WebControlPlane(transport: InMemoryWebTransport(), artifacts: dir)
        let slot = try await plane.up(targetId: "web", url: "https://example.invalid/home",
                                      width: 320, height: 240, platform: .web)
        let observation = try await plane.inspect(targetId: slot.targetId, som: false, depth: nil,
                                                  logs: nil, timeoutMs: 5_000)
        #expect(await plane.list().first?.latestSnapshot == observation.snapshot)
        let changed = try await plane.set(targetId: slot.targetId, theme: "dark")
        #expect(changed.latestSnapshot == nil)
        #expect(changed.latestEpoch != observation.epoch)
    }

    private actor BrokenCapture: WebContextTransport {
        private(set) var closed: [String] = []
        private(set) var schemes: [String] = []
        private var failNavigation = false
        func failNextNavigation() { failNavigation = true }
        func navigate(session: String, url: String, width: Int, height: Int, theme: String?) async throws {
            schemes.append(theme ?? "missing")
            if failNavigation {
                failNavigation = false
                throw CancellationError()
            }
        }
        func open(session: String, url: String, width: Int, height: Int) {}
        func close(session: String) async { closed.append(session) }
        private weak var replacement: WebDriver?
        func reopenWhenCapturing(_ driver: WebDriver) { replacement = driver }
        func snapshot(session: String) async throws -> WebPageSnapshot {
            guard let replacement else { throw CancellationError() }
            try await replacement.open(session: session, url: "https://example.invalid/b", width: 120, height: 100, epoch: 1)
            return WebPageSnapshot(nodes: [], png: InMemoryWebTransport.solidPNG(width: 120, height: 100),
                                   href: "https://example.invalid", devicePixelRatio: 1, quietFrames: 2)
        }
        func perform(session: String, action: ActRequest.Action) throws -> WebPageSnapshot { throw CancellationError() }
        func launches() -> Int { 0 }
        func dispatches() -> Int { 0 }
        func cookies(session: String) -> [String: String] { [:] }
    }

    @Test func failedMatrixInspectionClosesContextWithoutPublication() async throws {
        let transport = BrokenCapture()
        let plane = WebControlPlane(transport: transport, artifacts: FileManager.default.temporaryDirectory)
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: {id: test, name: Test}
        targets:
          web:
            platform: web
            app: "https://example.invalid"
        routes:
          home:
            title: Home
            web: {open: /home}
        matrix:
          desktop:
            target: web
            route: home
            theme: dark
        """)
        await #expect(throws: (any Error).self) {
            try await plane.runMatrix(manifest: manifest, onlyScenarios: [], onlyTargets: [])
        }
        #expect(await transport.schemes == ["dark"])
        #expect(await transport.closed == ["matrix-desktop"])
        #expect(await plane.driver.epoch(of: "matrix-desktop") == nil)
        #expect(await plane.list().isEmpty)
    }

    @Test func matrixPublishesOnlyInspectedContexts() {
        #expect(BrowserWorkflow.step(.matrix) == .open)
        #expect(BrowserWorkflow.step(.matrix, after: .opened) == .inspect)
        #expect(BrowserWorkflow.step(.matrix, after: .inspected) == .publish)
        #expect(BrowserWorkflow.step(.matrix, after: .inspected, failed: true) == .cleanup)
        #expect(BrowserWorkflow.step(.inspect, after: .inspected, failed: true) == .abort)
        #expect(BrowserWorkflow.step(.down, known: true, busy: true) == .busy)
        #expect(BrowserWorkflow.step(.act, known: true, bound: false) == .needsInspect)
    }

    @Test func pinAndArchiveFences() {
        #expect(BrowserWorkflow.refresh(archived: false, working: false, pending: false, attached: true,
                                        live: true, pinned: true) == .status)
        #expect(BrowserWorkflow.refresh(archived: true, working: false, pending: false, attached: true,
                                        live: true, pinned: false) == nil)
    }
}
