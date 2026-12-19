import FaberProtocol
import Testing
@testable import FaberApp

@Suite("Manifest defaults in the workbench")
struct ProjectTargetAdapterTests {
    @Test func projectedTargets() throws {
        let manifest = try FaberManifest.parse(yaml: """
        version: 1
        project: {id: demo, name: Demo}
        targets:
          browser: {platform: web}
          tablet: {platform: web, posture: tablet}
          gnome: {platform: linux, desktop: gnome}
          kde: {platform: linux, desktop: kde, viewport: [960, 610]}
          open: {platform: harmony, posture: half-open}
          closed: {platform: android, posture: phone}
        """)
        let targets = WorkbenchManifestStore.buildTargets(from: manifest)
        #expect(targets.map(\.id) == ["closed", "open", "gnome", "kde", "browser", "tablet"])
        #expect(targets.map(\.viewport) == [[390, 844], [390, 844], [1120, 740], [960, 610], [1440, 900], [390, 844]])
        #expect(targets.map { $0.declaredFoldablePostures.count } == [0, 6, 0, 0, 0, 0])
        for target in targets {
            #expect(target.deviceClass == WorkbenchDeviceClass.classify(platform: target.platform, posture: target.posture))
        }
    }
}
