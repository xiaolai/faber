import Testing
import FaberProtocol

@Test func hostSelectsFirstSmallestVisibleLink() {
    func link(_ key: String, _ size: Double, _ x: Double = 0, href: String? = "/") -> ParityElement {
        ParityElement(key: key, tag: "a", text: key, x: x, y: 0, width: size, height: size, href: href)
    }
    let links = [link("outer", 20), link("first", 5), link("tie", 5), link("outside", 3, 30),
                 link("empty", 0), link("text", 2, href: nil)]
    let result = HostPolicy.links(links, width: 30, height: 30, x: 0.1, y: 0.1)
    #expect(result.visible.map(\.key) == ["outer", "first", "tie"])
    #expect(result.selected?.key == "first")
    #expect(HostPolicy.links(links, width: 30, height: 30, x: 1, y: 1).selected == nil)
    #expect(HostPolicy.links([], width: 30, height: 30).selected == nil)
}

@Test func hostCropRequiresAShardedArtifactAndValidDigest() {
    let before = String(repeating: "a", count: 64)
    let after = String(repeating: "b", count: 64)
    let path = "/tmp/artifacts/sha256/aa/aa/" + before
    #expect(HostPolicy.afterCrop(path, digest: after) == "/tmp/artifacts/sha256/bb/bb/" + after)
    #expect(HostPolicy.afterCrop(path, digest: "../" + after) == nil)
    #expect(HostPolicy.afterCrop("/tmp/.." + path, digest: after) == nil)
    #expect(HostPolicy.afterCrop("/tmp/" + before, digest: after) == nil)
}

@Test func hostRequiresPublisherSignatureForInPlaceInstall() {
    for signed in [true, false] {
        let action = HostPolicy.destination(enabled: true, busy: false, available: true,
                                            download: true, signed: signed, page: true)
        #expect(action == (signed ? .install : .page))
    }
}

@Test func directInputBoundariesAreEnforcedAtTheBridge() throws {
    func submit(_ action: ActRequest.Action, width: Int = 100) throws {
        _ = try PreviewInputRequest(session: "test", epoch: 1, width: width, height: 40, action: action)
    }
    try submit(.init(op: .swipe, xy: [0, 0], endXY: [99, 39], durationMs: 5000))
    try submit(.init(op: .scroll, norm: [0.5, 0.5], delta: [-65535, 65535]))
    let stationary = try ActRequest.Action(op: .scroll, norm: [0.5, 0.5], delta: [0, -0.0])
    #expect(throws: AgentContractError.self) { try submit(stationary) }
    try submit(.init(op: .scroll, norm: [0.5, 0.5], delta: [0, -1]))
    try submit(.init(op: .type, text: String(repeating: "é", count: 2048)))
    let outside = try ActRequest.Action(op: .swipe, xy: [0, 0], endXY: [100, 39])
    let oversized = try ActRequest.Action(op: .type, text: String(repeating: "é", count: 2049))
    let tap = try ActRequest.Action(op: .tap, norm: [1, 1])
    #expect(throws: AgentContractError.self) { try submit(outside) }
    #expect(throws: AgentContractError.self) { try submit(oversized) }
    #expect(throws: AgentContractError.self) { try submit(tap, width: 65536) }
}
