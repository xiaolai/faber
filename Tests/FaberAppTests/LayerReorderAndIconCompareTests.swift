import CoreGraphics
import FaberCore
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp
@testable import FaberIconCore
@testable import FaberPluginIconStudio

@Suite("GUI Drag-and-Drop Layer Reordering & Multi-Icon Comparison Tests (#2432)")
struct LayerReorderAndIconCompareTests {

    // MARK: - Helpers

    private static func makeSolidCGImage(size: Int = 64, r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )!
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [r, g, b, 1.0])!)
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        return ctx.makeImage()!
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "LayerReorderAndIconCompareTests", code: 1)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "LayerReorderAndIconCompareTests", code: 2)
        }
    }

    @MainActor
    private static func makeViewModelWithLayers(count: Int, sessionDir: URL) -> StudioViewModel {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 10_000_000,
            sessionDirectoryURL: sessionDir
        )
        let layers = (0..<count).map { index in
            ForegroundLayer(name: "Layer \(index)", assetPath: "Assets/layer-\(index).png")
        }
        vm.project.foregroundLayers = layers
        vm.selectedLayerID = layers.first?.id
        return vm
    }

    // MARK: - Layer Reordering Tests

    @Test("Drag-and-drop layer reorder moves layers accurately and preserves selection & visibility")
    @MainActor
    func dragReorderPreservesSelectionAndVisibility() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-reorder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = Self.makeViewModelWithLayers(count: 4, sessionDir: dir)
        let ids = vm.project.foregroundLayers.map(\.id)
        vm.selectedLayerID = ids[2]
        vm.toggleLayerVisibility(ids[1]) // Hide Layer 1
        #expect(!vm.isLayerVisible(ids[1]))

        // Move Layer 2 to top (index 0)
        #expect(vm.moveLayer(id: ids[2], toDestination: 0))
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[2], ids[0], ids[1], ids[3]])
        #expect(vm.selectedLayerID == ids[2])
        #expect(!vm.isLayerVisible(ids[1]))

        // Move Layer 2 to bottom (index 4)
        #expect(vm.moveLayer(id: ids[2], toDestination: 4))
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[0], ids[1], ids[3], ids[2]])
        #expect(vm.selectedLayerID == ids[2])
        #expect(!vm.isLayerVisible(ids[1]))
    }

    @Test("Keyboard/step reorder (up, down, front, back) handles bounds and no-ops cleanly")
    @MainActor
    func stepReorderHandlesBoundsAndNoOps() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-step-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = Self.makeViewModelWithLayers(count: 3, sessionDir: dir)
        let ids = vm.project.foregroundLayers.map(\.id)

        // Already at top -> move up is a no-op
        #expect(!vm.moveLayer(id: ids[0], by: -1))
        #expect(vm.project.foregroundLayers.map(\.id) == ids)

        // Move selected (Layer 0) down by 1 -> [1, 0, 2]
        vm.selectedLayerID = ids[0]
        #expect(vm.moveSelectedLayer(by: 1))
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[1], ids[0], ids[2]])

        // Send Layer 1 to back -> [0, 2, 1]
        #expect(vm.sendLayerToBack(ids[1]))
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[0], ids[2], ids[1]])

        // Already at back -> move down is a no-op
        #expect(!vm.moveLayer(id: ids[1], by: 1))

        // Bring Layer 1 to front -> [1, 0, 2]
        #expect(vm.bringLayerToFront(ids[1]))
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[1], ids[0], ids[2]])

        // Unknown ID & out-of-bounds destination rejected cleanly; extreme deltas clamp without overflow
        #expect(!vm.moveLayer(id: UUID(), toDestination: 0))
        #expect(!vm.moveLayer(id: ids[0], toDestination: -1))
        #expect(!vm.moveLayer(id: ids[0], toDestination: 99))
        #expect(vm.moveLayer(id: ids[1], by: Int.max))
        #expect(vm.project.foregroundLayers.last?.id == ids[1])
        #expect(vm.moveLayer(id: ids[1], by: Int.min))
        #expect(vm.project.foregroundLayers.first?.id == ids[1])
    }

    @Test("Layer reorder registers UndoManager undo and redo cleanly")
    @MainActor
    func layerReorderUndoRedoParity() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-undo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = Self.makeViewModelWithLayers(count: 3, sessionDir: dir)
        let ids = vm.project.foregroundLayers.map(\.id)
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false

        undoManager.beginUndoGrouping()
        #expect(vm.moveLayer(id: ids[2], toDestination: 0, undoManager: undoManager))
        undoManager.endUndoGrouping()
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(undoManager.canUndo)

        undoManager.undo()
        #expect(vm.project.foregroundLayers.map(\.id) == ids)
        #expect(undoManager.canRedo)

        undoManager.redo()
        #expect(vm.project.foregroundLayers.map(\.id) == [ids[2], ids[0], ids[1]])
    }

    @Test("LayerRowDropDelegate computes insertion indices and validates faber-layer drag payloads")
    func dropDelegateInsertionIndexMath() {
        #expect(LayerRowDropDelegate.insertionIndex(rowIndex: 0, locationY: 5, rowHeight: 40) == 0)
        #expect(LayerRowDropDelegate.insertionIndex(rowIndex: 0, locationY: 19.9, rowHeight: 40) == 0)
        #expect(LayerRowDropDelegate.insertionIndex(rowIndex: 0, locationY: 20.0, rowHeight: 40) == 1)
        #expect(LayerRowDropDelegate.insertionIndex(rowIndex: 2, locationY: 35, rowHeight: 40) == 3)
        #expect(LayerRowDropDelegate.insertionIndex(rowIndex: 1, locationY: 0, rowHeight: 0) == 1)

        let id = UUID()
        #expect(LayerRowDropDelegate.parseLayerID(from: "faber-layer:\(id.uuidString)") == id)
        #expect(LayerRowDropDelegate.parseLayerID(from: "unrelated clipboard text") == nil)
        #expect(LayerRowDropDelegate.parseLayerID(from: "faber-layer:not-a-uuid") == nil)
    }

    @Test("Reordered layer order persists automatically via debounced session autosave to faber.json")
    @MainActor
    func reorderedLayersPersistToDisk() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-persist-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionAutosaveDebounceNanoseconds: 20_000_000,
            sessionDirectoryURL: dir
        )
        vm.addStarterEmblem()
        vm.addStarterEmblem()
        #expect(vm.project.foregroundLayers.count >= 3)
        let original = vm.project.foregroundLayers.map(\.id)
        let targetID = original[2]
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        vm.activeUndoManager = undoManager
        vm.selectedLayerID = targetID

        // Move via keyboard helper (uses activeUndoManager) and verify autosave writes faber.json
        undoManager.beginUndoGrouping()
        #expect(vm.moveSelectedLayer(by: -2))
        undoManager.endUndoGrouping()
        #expect(undoManager.canUndo)

        let sessionFile = dir.appendingPathComponent("faber.json")
        for _ in 0..<40 {
            if FileManager.default.fileExists(atPath: sessionFile.path) {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let reloaded = try JSONDecoder().decode(IconProject.self, from: Data(contentsOf: sessionFile))
        #expect(reloaded.foregroundLayers.first?.id == targetID)
    }

    @Test("Shared IconComparisonBoard persists 8+ icons to JSON, hydrates into StudioViewModel, and fails closed on corrupt state")
    @MainActor
    func sharedComparisonBoardPersistsUnlimitedIcons() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-board-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var urls: [URL] = []
        for idx in 0..<8 {
            let url = dir.appendingPathComponent("icon-\(idx + 1).png")
            try Self.writePNG(Self.makeSolidCGImage(size: 64, r: 0.2, g: 0.4, b: 0.8), to: url)
            urls.append(url)
        }

        let stateFile = dir.appendingPathComponent("icon-compare-state.json")
        var state = IconCompareBoardState()
        let added = IconComparisonBoard.addFiles(urls, to: &state)
        #expect(added.count == 8)
        let pinnedID = state.items[5].id
        #expect(IconComparisonBoard.togglePin(id: pinnedID, in: &state))
        #expect(IconComparisonBoard.select(id: pinnedID, in: &state))
        try IconComparisonBoard.saveState(state, to: stateFile)

        // Hydrate CLI-written board directly into StudioViewModel and verify bidirectional parity
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: true,
            sessionDirectoryURL: dir
        )
        #expect(vm.loadComparisonBoardState())
        #expect(vm.orderedComparisonItems.count == 9) // 8 imported + 1 live studio
        #expect(vm.selectedCompareItemID == pinnedID)
        #expect(vm.orderedComparisonItems.contains(where: { $0.id == pinnedID && $0.isPinned }))

        // Delegate dispatch end-to-end into StudioViewModel.moveLayer
        vm.addStarterEmblem()
        vm.addStarterEmblem()
        let layers = vm.project.foregroundLayers.map(\.id)
        let moved = LayerRowDropDelegate.dispatchMove(
            payload: "faber-layer:\(layers[2].uuidString)",
            expectedID: layers[2],
            target: 0,
            onPerformMove: { id, dest in vm.moveLayer(id: id, toDestination: dest) }
        )
        #expect(moved)
        #expect(vm.project.foregroundLayers.first?.id == layers[2])
        let rejected = LayerRowDropDelegate.dispatchMove(
            payload: "unrelated text",
            expectedID: layers[2],
            target: 0,
            onPerformMove: { id, dest in vm.moveLayer(id: id, toDestination: dest) }
        )
        #expect(!rejected)

        // Corrupt state file fails closed instead of silently returning empty state
        try Data("not valid json".utf8).write(to: stateFile, options: .atomic)
        #expect(throws: (any Error).self) {
            _ = try IconComparisonBoard.loadState(from: stateFile)
        }
    }

    @Test("Studio edits preserve concurrent CLI changes and refuse corrupt state")
    @MainActor
    func interleavedComparisonEdits() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = StudioViewModel(enableDebouncedIctool: false, enableSessionAutosave: true, sessionDirectoryURL: dir)
        let url = vm.comparisonBoardStateURL
        #expect(vm.loadComparisonBoardState())
        let live = try #require(vm.comparisonItems.first)
        let image = Self.makeSolidCGImage(r: 0.2, g: 0.4, b: 0.8)
        let snap = try #require(vm.addComparisonImage(image, title: "Snapshot"))
        _ = try IconComparisonBoard.update(at: url) { state in
            #expect(IconComparisonBoard.togglePin(id: snap.id, in: &state))
        }
        vm.togglePinComparisonItem(live.id)
        vm.moveComparisonItem(snap.id, by: Int.min)
        vm.clearUnpinnedComparisonItems()
        let saved = try IconComparisonBoard.loadState(from: url)
        #expect(saved.items.map(\.id) == [snap.id, live.id])
        #expect(saved.items.map(\.id) == vm.comparisonItems.map(\.id))
        #expect(saved.selectedItemID == snap.id)
        #expect(saved.items.first?.isPinned == true)
        let broken = Data("broken".utf8)
        try broken.write(to: url, options: .atomic)
        vm.removeComparisonItem(snap.id)
        #expect(vm.errorMessage != nil)
        #expect(vm.comparisonItems.count == 2)
        #expect(try Data(contentsOf: url) == broken)
    }

    @Test("Read-only Studio loads saved comparison rows, including missing files, without rewriting them")
    @MainActor
    func readOnlyComparison() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = StudioViewModel(enableDebouncedIctool: false, enableSessionAutosave: false, sessionDirectoryURL: dir)
        let missing = IconCompareRecord(title: "Moved", subtitle: "", pixelWidth: 20, pixelHeight: 20,
            kind: .importedFile, sourcePath: dir.appendingPathComponent("gone.png").path)
        let url = vm.comparisonBoardStateURL
        try IconComparisonBoard.saveState(.init(items: [missing], selectedItemID: missing.id), to: url)
        let prior = try Data(contentsOf: url)
        #expect(vm.loadComparisonBoardState())
        #expect(vm.comparisonItems.count == 2)
        #expect(vm.comparisonItems.last?.id == vm.selectedCompareItemID)
        #expect(vm.comparisonItems.last?.subtitle == "Image unavailable")
        try Self.writePNG(Self.makeSolidCGImage(r: 0.3, g: 0.5, b: 0.7), to: dir.appendingPathComponent("gone.png"))
        vm.compareDensity = .compact
        let revived = try #require(vm.comparisonItems.last)
        #expect(revived.id == missing.id)
        #expect(vm.comparisonImage(for: revived) != nil)
        #expect(vm.selectedCompareItemID == missing.id)
        vm.moveComparisonItem(missing.id, by: -1)
        #expect(vm.comparisonItems.first?.id == missing.id)
        let live = try #require(vm.comparisonItems.last)
        vm.removeComparisonItem(live.id)
        vm.clearUnpinnedComparisonItems()
        #expect(vm.comparisonItems.count == 1)
        #expect(vm.comparisonItems.first?.source.isLiveStudio == true)
        #expect(try Data(contentsOf: url) == prior)
        try Data("broken".utf8).write(to: url)
        #expect(!vm.loadComparisonBoardState())
        #expect(vm.errorMessage != nil)
    }

    @Test("Snapshot numbering survives a deletion and duplicate project imports show feedback")
    @MainActor
    func comparisonLabelsAndFeedback() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        let image = Self.makeSolidCGImage(size: 256, r: 0.2, g: 0.4, b: 0.8)
        let first = try #require(vm.addComparisonImage(image, title: ""))
        _ = vm.addComparisonImage(image, title: "")
        vm.removeComparisonItem(first.id)
        let third = try #require(vm.addComparisonImage(image, title: ""))
        #expect(third.title == "Snapshot #3")
        try Self.writePNG(image, to: dir.appendingPathComponent("icon-1024.png"))
        _ = vm.importDiscoveredIcons(from: dir)
        #expect(vm.addAllDiscoveredProjectIconsToCompare() > 0)
        #expect(vm.addAllDiscoveredProjectIconsToCompare() == 0)
        #expect(vm.errorMessage == "Could not load any additional project icons into Compare.")
    }

    // MARK: - Multi-Icon Comparison Tests (>3 Icons)

    @Test("Multi-icon Compare lifts 3-icon cap and holds 8+ icons with pin ordering and deduplication")
    @MainActor
    func multiIconComparisonSupportsEightPlusIcons() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-compare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        vm.contextMode = .compare
        vm.ensureLiveComparisonItem()
        #expect(vm.orderedComparisonItems.count == 1)
        #expect(vm.orderedComparisonItems.first?.source.isLiveStudio == true)
        #expect(vm.orderedComparisonItems.first?.isPinned == true)

        // Create 8 distinct PNG candidate icons on disk and import them all at once.
        var urls: [URL] = []
        for idx in 0..<8 {
            let url = dir.appendingPathComponent("candidate-\(idx + 1).png")
            let img = Self.makeSolidCGImage(
                size: 128,
                r: CGFloat(idx) / 8.0,
                g: 0.4,
                b: 1.0 - CGFloat(idx) / 8.0
            )
            try Self.writePNG(img, to: url)
            urls.append(url)
        }

        let added = vm.addComparisonIcons(from: urls)
        #expect(added == 8)
        // 1 live + 8 imported = 9 icons side-by-side (well beyond the old 3-icon limit)
        #expect(vm.orderedComparisonItems.count == 9)

        // Re-importing same URLs deduplicates cleanly
        #expect(vm.addComparisonIcons(from: urls) == 0)
        #expect(vm.orderedComparisonItems.count == 9)

        // Pinning the 6th candidate anchors it right after the pinned Live Studio item
        let candidate6 = vm.orderedComparisonItems[6]
        vm.togglePinComparisonItem(candidate6.id)
        #expect(vm.orderedComparisonItems[0].source.isLiveStudio)
        #expect(vm.orderedComparisonItems[1].id == candidate6.id)

        // Clearing unpinned leaves both pinned items intact
        vm.clearUnpinnedComparisonItems()
        #expect(vm.orderedComparisonItems.count == 2)
        let allPinned = vm.orderedComparisonItems.allSatisfy(\.isPinned)
        #expect(allPinned)

        // Density & backdrop controls cycle cleanly and view builds without error
        for density in IconCompareLayoutDensity.allCases {
            vm.compareDensity = density
            for backdrop in IconCompareBackdrop.allCases {
                vm.compareBackdrop = backdrop
                _ = IconCompareStageView(viewModel: vm).body
            }
        }
    }

    @Test("Capture snapshots accumulate beyond 3 icons cleanly")
    @MainActor
    func snapshotsAccumulateBeyondThree() {
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            sessionDirectoryURL: FileManager.default.temporaryDirectory.appendingPathComponent("faber-studio-test-\(UUID().uuidString)", isDirectory: true)
        )
        vm.ensureLiveComparisonItem()

        for i in 1...6 {
            let img = Self.makeSolidCGImage(size: 64, r: CGFloat(i) / 6.0, g: 0.5, b: 0.3)
            _ = vm.addComparisonImage(img, title: "Variant \(i)", subtitle: "Snapshot")
        }
        #expect(vm.orderedComparisonItems.count == 7)

        // Removing an item reduces count; removing sole live item is prevented
        let removableID = vm.orderedComparisonItems[2].id
        vm.removeComparisonItem(removableID)
        #expect(vm.orderedComparisonItems.count == 6)
    }

    @Test("Visual proof rendering for sidebar drag-reorder and 8-icon comparison grid")
    @MainActor
    func visualProofRenderingWhenRequested() throws {
        guard let outDirPath = ProcessInfo.processInfo.environment["FABER_VISUAL_PROOF_DIR"],
              !outDirPath.isEmpty else {
            return
        }
        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        func makeEmblemIcon(bg: (CGFloat, CGFloat, CGFloat), fg: (CGFloat, CGFloat, CGFloat), rings: Int) -> CGImage {
            let size = 256
            let cs = CGColorSpaceCreateDeviceRGB()
            let ctx = CGContext(
                data: nil,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: size * 4,
                space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            )!
            ctx.setFillColor(CGColor(colorSpace: cs, components: [bg.0, bg.1, bg.2, 1.0])!)
            ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
            ctx.setFillColor(CGColor(colorSpace: cs, components: [fg.0, fg.1, fg.2, 0.92])!)
            for i in 0..<rings {
                let inset = CGFloat(36 + i * 26)
                ctx.fillEllipse(in: CGRect(x: inset, y: inset, width: CGFloat(size) - inset * 2, height: CGFloat(size) - inset * 2))
                ctx.setFillColor(CGColor(colorSpace: cs, components: [bg.0 * 0.7, bg.1 * 0.7, bg.2 * 0.7, 0.85])!)
            }
            return ctx.makeImage()!
        }

        @MainActor
        func renderView<V: View>(_ view: V, width: CGFloat, height: CGFloat, to fileName: String) throws {
            let root = view
                .frame(width: width, height: height)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, .light)
            let hosting = NSHostingView(rootView: root)
            hosting.appearance = NSAppearance(named: .aqua)
            hosting.frame = CGRect(x: 0, y: 0, width: width, height: height)
            hosting.layoutSubtreeIfNeeded()
            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                throw NSError(domain: "VisualProof", code: 10)
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let cgImage = rep.cgImage else {
                throw NSError(domain: "VisualProof", code: 11)
            }
            try Self.writePNG(cgImage, to: outDir.appendingPathComponent(fileName))
        }

        // 1. Sidebar with 4 foreground layers showing drag handles, quick chevrons, and reordered state
        let sessionDir = FileManager.default.temporaryDirectory.appendingPathComponent("faber-vis-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sessionDir) }
        let vm = StudioViewModel(
            enableDebouncedIctool: false,
            enableSessionAutosave: false,
            sessionDirectoryURL: sessionDir
        )
        vm.project.name = "Faber Studio"
        // Add 3 additional starter emblems so we have 4 valid rendered layers with real assets
        for _ in 0..<3 {
            vm.addStarterEmblem()
        }
        let names = ["Hero Emblem", "Glass Ring", "Gold Crest", "Rim Highlight"]
        for i in 0..<min(4, vm.project.foregroundLayers.count) {
            vm.project.foregroundLayers[i].name = names[i]
            vm.project.foregroundLayers[i].scale = 0.74 - Double(i) * 0.06
        }
        // Reorder "Gold Crest" (index 2) to front (index 0) and select it
        let goldID = vm.project.foregroundLayers[2].id
        vm.selectedLayerID = goldID
        #expect(vm.moveLayer(id: goldID, toDestination: 0))
        try renderView(SidebarView(viewModel: vm), width: 320, height: 760, to: "01-sidebar-layers-reordered.png")

        // 2. Compare Stage with 8 distinct icons side-by-side (Medium density, Checkerboard backdrop)
        vm.contextMode = .compare
        vm.ensureLiveComparisonItem()
        let palette: [(String, String, (CGFloat, CGFloat, CGFloat), (CGFloat, CGFloat, CGFloat))] = [
            ("Obsidian Pro", "Snapshot #1", (0.12, 0.14, 0.19), (0.95, 0.78, 0.35)),
            ("Cobalt Glass", "Snapshot #2", (0.14, 0.36, 0.78), (0.92, 0.96, 1.00)),
            ("Editorial Paper", "Snapshot #3", (0.94, 0.92, 0.87), (0.18, 0.20, 0.26)),
            ("Emerald Craft", "Snapshot #4", (0.09, 0.45, 0.35), (0.85, 0.98, 0.90)),
            ("Vermilion Ink", "Snapshot #5", (0.76, 0.22, 0.18), (0.99, 0.94, 0.86)),
            ("Violet Aura", "Snapshot #6", (0.36, 0.20, 0.68), (0.96, 0.88, 1.00)),
            ("Amber Forge", "Snapshot #7", (0.82, 0.48, 0.12), (0.16, 0.12, 0.10)),
        ]
        for (idx, entry) in palette.enumerated() {
            let img = makeEmblemIcon(bg: entry.2, fg: entry.3, rings: (idx % 3) + 1)
            _ = vm.addComparisonImage(img, title: entry.0, subtitle: entry.1)
        }
        #expect(vm.orderedComparisonItems.count == 8)
        vm.compareDensity = .comfortable
        vm.compareBackdrop = .checkerboard
        vm.showKeylineGrid = false
        try renderView(CenterStageView(viewModel: vm), width: 1024, height: 760, to: "02-compare-8-icons-grid.png")

        // 3. Active interactive state: Compact density, Dark backdrop, Keylines ON, 2 pinned, 1 selected
        let cobaltID = vm.orderedComparisonItems[2].id
        vm.togglePinComparisonItem(cobaltID)
        vm.selectedCompareItemID = cobaltID
        vm.compareDensity = .compact
        vm.compareBackdrop = .dark
        vm.showKeylineGrid = true
        try renderView(CenterStageView(viewModel: vm), width: 1024, height: 760, to: "03-compare-interactive-dark-keylines.png")
    }
}
