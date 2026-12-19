import FaberProtocol
import Foundation
import Testing
@testable import FaberRuntime

@Suite("Browser workflow")
struct BrowserWorkflowTests {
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

    private actor BrokenCapture: WebContextTransport {
        private(set) var closed: [String] = []
        func open(session: String, url: String, width: Int, height: Int) {}
        func close(session: String) async { closed.append(session) }
        func snapshot(session: String) throws -> WebPageSnapshot { throw CancellationError() }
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
            theme: light
        """)
        await #expect(throws: (any Error).self) {
            try await plane.runMatrix(manifest: manifest, onlyScenarios: [], onlyTargets: [])
        }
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
