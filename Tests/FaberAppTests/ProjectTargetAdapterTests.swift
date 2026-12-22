import FaberCore
import FaberProtocol
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

@Suite("Manifest defaults in the workbench")
struct ProjectTargetAdapterTests {
    @Test func projectedTargets() throws {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          browser: {platform: web, app: "https://fixture.test"}
          tablet: {platform: web, posture: tablet}
          gnome: {platform: linux, desktop: gnome}
          kde: {platform: linux, desktop: kde, viewport: [960, 610]}
          open: {platform: harmony, posture: half-open}
          closed: {platform: android, posture: phone, app: "org.example.fixture"}
        routes:
          shared:
            title: Shared
            browser: {open: "/"}
            gnome: {open: "demo:populated"}
            kde: {open: "demo:populated"}
          browserOnly:
            title: Browser only
            browser: {open: "/other"}
        """)
        let targets = WorkbenchManifestStore.buildTargets(from: manifest)
        #expect(targets.map(\.id) == ["closed", "open", "gnome", "kde", "browser", "tablet"])
        #expect(targets.map(\.viewport) == [[390, 844], [390, 844], [1120, 740], [960, 610], [1440, 900], [390, 844]])
        #expect(targets.map { $0.declaredFoldablePostures.count } == [0, 6, 0, 0, 0, 0])
        for target in targets {
            let cli = try WorkbenchRequests(manifest: manifest, id: target.id, path: nil)
            let gui = try WorkbenchRequests(manifest: manifest, id: target.id, path: nil,
                                            viewport: target.viewport, posture: target.posture)
            #expect(cli.start.params == gui.start.params)
            #expect(cli.start.viewport == target.viewport)
            #expect(cli.start.device == target.desktop?.defaultDevice)
            if target.id == "browser" {
                #expect(cli.start.baseURL == "https://fixture.test")
                #expect(cli.start.bundleId == nil)
            } else if target.id == "closed" {
                #expect(cli.start.bundleId == "org.example.fixture")
                #expect(cli.start.baseURL == nil)
            }
            if target.desktop != nil {
                #expect(cli.start.timeout == 1860)
                #expect(cli.start.bundleId == nil)
                let change = try cli.change(session: "owned", route: "shared")
                let selected = try gui.change(session: "owned", route: "shared", selection: .init(fixture: "Typical"))
                #expect(change.params == selected.params)
                #expect(change.timeout == 90)
                #expect(change.viewport == target.viewport)
                #expect(change.fixture == nil && change.locale == nil && change.contrast == nil && change.textScale == nil)
                #expect(throws: WorkbenchRequests.Failure.self) {
                    try gui.change(session: "owned", route: "browserOnly")
                }
                #expect(throws: WorkbenchRequests.Failure.self) {
                    try cli.change(session: "owned", route: "shared", selection: .init(contrast: "increased"))
                }
                #expect(throws: WorkbenchRequests.Failure.self) {
                    try WorkbenchRequests(manifest: manifest, id: target.id, path: nil, viewport: [150, 99])
                }
            }
            #expect(target.deviceClass == WorkbenchDeviceClass.classify(platform: target.platform, posture: target.posture))
        }
    }
}
