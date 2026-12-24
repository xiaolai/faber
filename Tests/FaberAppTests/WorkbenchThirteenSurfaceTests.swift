@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
import FaberProtocol
import Foundation
import Testing

@MainActor
struct WorkbenchThirteenSurfaceTests {
    @Test("WorkbenchViewModel exposes all 13 surface profiles and binds iPhone Duo targets")
    func workbenchThirteenSurfacesAndDuoBinding() throws {
        let yaml = """
        version: 1
        project:
          id: duo-test
          name: Duo Test
        targets:
          iphone-primary:
            platform: ios
            app: com.example.app
            posture: phone
          iphone-secondary:
            platform: ios
            app: com.example.app
            posture: phone
          ipad:
            platform: ios
            app: com.example.app
            posture: tablet
          apple-watch:
            platform: ios
            app: com.example.watch
            posture: phone
          apple-tv:
            platform: ios
            app: com.example.tv
            viewport: [1920, 1080]
        """
        let manifest = try FaberManifest.parse(yaml: yaml)
        let vm = WorkbenchViewModel(manifest: manifest, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        #expect(vm.allSurfaceProfiles.count == 13)

        let ipadTarget = try #require(vm.targetState(id: "ipad"))
        #expect(vm.surfaceProfile(for: ipadTarget).id == FaberSurfaceID.ipad)

        let watchTarget = try #require(vm.targetState(id: "apple-watch"))
        #expect(vm.surfaceProfile(for: watchTarget).id == FaberSurfaceID.appleWatch)

        let tvTarget = try #require(vm.targetState(id: "apple-tv"))
        #expect(vm.surfaceProfile(for: tvTarget).id == FaberSurfaceID.appleTV)

        let binding = vm.bindIPhoneDuo(primaryTargetId: "iphone-primary", secondaryTargetId: "iphone-secondary")
        #expect(binding != nil)
        #expect(binding?.isValid == true)
        #expect(vm.compareTargetIds == ["iphone-primary", "iphone-secondary"])
    }
}
