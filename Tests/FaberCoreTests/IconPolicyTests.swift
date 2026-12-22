@testable import FaberPluginIconStudio
import Foundation
import Testing
import FaberCore

@Suite("Icon decisions")
struct IconPolicyTests {
    @Test func metadataIssuesStayOrdered() {
        let project = IconProject(schemaVersion: -1, name: " \n", canvasSize: -2, targets: [])
        #expect(project.validate() == [
            "schemaVersion must be >= 1", "name must not be empty",
            "canvasSize (-2) must be in 1...4096", "at least one platform target is required"
        ])
        let document = IconDocument(schemaVersion: Int.min, name: "\t", targets: [])
        #expect(document.validate() == [
            "schemaVersion must be >= 1", "name must not be empty", "at least one platform target is required"
        ])
        #expect(IconProject(name: "Valid", canvasSize: 4096).validate().isEmpty)
    }

    @Test func allPlatformOverrides() {
        for target in PlatformTarget.allCases {
            var project = IconProject(name: "Check")
            let plated = [PlatformTarget.apple, .android, .harmony].contains(target)
            #expect(target.defaultUsesBackgroundPlate == plated)
            #expect(project.usesBackgroundPlate(for: target) == plated)
            project.platformBackgroundStyles[target] = .platedBackground
            #expect(project.usesBackgroundPlate(for: target))
            project.platformBackgroundStyles[target] = .freeformTransparent
            #expect(!project.usesBackgroundPlate(for: target))
        }
    }

    @Test func stableLayerSelectionWithInvalidOffsets() {
        let layers = (0..<5).map { ForegroundLayer(name: String($0), assetPath: "layer-\($0).png") }
        let original = IconProject(name: "Example", foregroundLayers: layers)
        for (destination, order) in [(0, [1,3,0,2,4]), (2, [0,1,3,2,4]), (5, [0,2,4,1,3])] {
            var project = original
            let changed = project.moveLayers(from: IndexSet([1,3]), to: destination)
            #expect(changed)
            #expect(project.foregroundLayers == order.map { layers[$0] })
            #expect(project.background == original.background)
        }
        for (source, destination) in [([], 0), ([0,5], 3), ([1], -1), ([1], 6), ([1,2], 3), ([0,1,2,3,4], 2)] {
            var project = original
            let changed = project.moveLayers(from: IndexSet(source), to: destination)
            #expect(!changed)
            #expect(project.foregroundLayers == layers)
        }
    }
}
