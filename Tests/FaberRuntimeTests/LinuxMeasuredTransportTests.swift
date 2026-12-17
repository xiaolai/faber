import FaberRuntime
import Foundation
import Testing

@Suite("Linux measured accessibility evidence")
struct LinuxMeasuredTransportTests {
    private struct Guest: RuntimeCommandExecutor {
        let json: String
        func execute(_ spec: RuntimeCommandSpec) throws -> RuntimeCommandOutput {
            #expect(spec.executable == "limactl")
            #expect(spec.arguments.prefix(3) == ["shell", "fixture", "--"])
            let script = try #require(spec.arguments.last)
            #expect(script.contains("fc-list") && script.contains("Noto Sans CJK SC"))
            #expect(script.contains("get_attribute_run(0, True)"))
            #expect(script.contains("faber-row-group"))
            return .init(exitCode: 0, stdoutString: json)
        }
    }

    @Test("Guest text style, declared rows and failed font probe survive clipping and AX normalization")
    func measurements() throws {
        let tree = """
        {"automationId":"linux-desktop","name":"Desktop","controlType":"desktop","fontCJKVerified":false,
         "bounds":{"x":0,"y":0,"width":900,"height":600},"isEnabled":true,"hasKeyboardFocus":false,"children":[
          {"automationId":"main","name":"Documents","controlType":"frame",
           "bounds":{"x":0,"y":0,"width":750,"height":440},"isEnabled":true,"hasKeyboardFocus":true,"children":[
            {"automationId":"save","name":"Save","controlType":"push button","rowGroup":"actions",
             "bounds":{"x":6,"y":4,"width":90,"height":22},"isEnabled":true,"hasKeyboardFocus":false,
             "fgColor":"rgb(20,20,20)","bgColor":"rgb(245,245,245)","fontSizePt":12,"children":[]}
           ]}
         ]}
        """
        let clipped = try LinuxLiveAdapter.parseAXTreeJSON(Data(tree.utf8), maxDepth: 2)
        #expect(clipped.fontCJKVerified == false)
        #expect(clipped.children.count == 1 && clipped.children.first?.children.isEmpty == true)
        let driver = DesktopObservationDriver(executor: Guest(json: tree))
        let live = LiveSession(sessionId: "example", platform: .linux, device: "fixture",
                               posture: .desktop, host: "local", status: "running", startedAt: "")
        let nodes = try AXNormalizer.normalize(driver.tree(live))
        #expect(nodes.count == 2)
        let button = try #require(nodes.last)
        #expect(button.interactive && button.hit?.height == 22)
        #expect(button.rowGroup == "actions" && button.parentRef == "@e1")
        #expect(button.fgColor == "rgb(20,20,20)" && button.bgColor == "rgb(245,245,245)")
        #expect(button.fontSizePt == 12 && button.lineHeightPt == nil)
        #expect(nodes.allSatisfy { $0.fontCJKVerified == false })
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(button)) as? [String: Any])
        #expect(json["fontCJKVerified"] as? Bool == false)
    }
}
