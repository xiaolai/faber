#if !FABER_APP_STORE
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Mobile applied setting evidence")
struct MobileSettingEvidenceTests {
    private let names = ["theme", "contrast", "textScale", "locale", "fixture"]
    private let fields: [String: JSONValue] = ["theme": .string("light"), "contrast": .string("normal"),
        "textScale": .number(1), "locale": .string("en-US"), "fixture": .string("typical")]

    private func pending(_ platform: FaberPlatform, epoch: UInt64 = 1, id: String = "live",
                         consistency: InspectObservation.Consistency = .bracketed,
                         settle: ActReceipt.Settle = .stable, bundleID: String? = "dev.test",
                         edit: (inout [InspectNode]) -> Void = { _ in }) throws -> [String] {
        let session = SQLiteLedger.Session(session: "live", targetId: "app", platform: platform,
            device: nil, posture: nil, captureKind: .continuousVideo, epoch: 1, status: "running", manifestPath: nil)
        let ids = platform == .android
            ? ["dev.test:id/faber_theme", "dev.test:id/faber_contrast", "dev.test:id/faber_text_scale",
               "dev.test:id/faber_locale", "dev.test:id/faber_fixture"]
            : names.map { "faber." + $0 }
        var nodes = try zip(ids, ["light", "normal", "1.00", "en-US", "typical"]).map { key, value in
            var node = InspectNode(role: "Text", name: value, nativeId: key,
                bounds: try AgentRect(x: 0, y: 0, width: 1, height: 1), interactive: false, enabled: true)
            node.visible = true
            return node
        }
        edit(&nodes)
        nodes = nodes.enumerated().map { index, source in
            var node = InspectNode(ref: "@e\(index + 1)", role: source.role, name: source.name,
                nativeId: source.nativeId, bounds: source.bounds, interactive: false, enabled: true)
            node.visible = source.visible
            return node
        }
        let frame = try InspectFrame(clean: .init(image: "image.png", px: [1, 1]), unit: .pt,
                                     toPx: [1, 0, 0, 1, 0, 0], captureKind: .settledStill)
        let observation = try InspectObservation(session: id, epoch: epoch, snapshot: "p42", revision: 42,
            platform: platform, frame: frame, nodes: nodes, consistency: consistency, settle: settle, skewBoundMs: 30)
        #expect(DaemonRouter.unverifiedMobileSettings([], fields: ["theme": .null], observation: observation,
            session: session, bundleID: bundleID).isEmpty)
        return DaemonRouter.unverifiedMobileSettings(names, fields: fields, observation: observation,
                                                     session: session, bundleID: bundleID)
    }

    @Test(arguments: [FaberPlatform.ios, .android])
    func exactBinding(_ platform: FaberPlatform) throws {
        #expect(try pending(platform).isEmpty)
        #expect(try pending(platform, epoch: 2) == names)
        #expect(try pending(platform, id: "old") == names)
        #expect(try pending(platform, consistency: .unstable) == names)
        #expect(try pending(platform, settle: .timeout) == names)
        #expect(try pending(platform) { $0.removeAll() } == names)
        #expect(try pending(platform) { $0.append($0[4]) } == ["fixture"])
        #expect(try pending(platform) { $0[2].visible = false } == ["textScale"])
        #expect(try pending(platform) { $0.removeFirst() } == ["theme"])
    }

    @Test func wrongBundle() throws {
        #expect(try pending(.android, bundleID: "different.app") == names)
        #expect(try pending(.android, bundleID: nil) == names)
        #expect(try pending(.android, bundleID: "") == names)
    }
}
#endif
