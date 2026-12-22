import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

@Suite("Workbench console presentation")
@MainActor
struct ConsolePresentationTests {
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

    @Test("Agent freeze suppresses guest input, reuses unchanged pixels and rejects stale saves")
    func agentActivation() async {
        var operations: [ConsoleOperation] = []
        var requests: [ConsoleOverlayRequest] = []
        let console = ConsolePresentation(session: "preview", epoch: 2) { method, request in
            operations.append(method)
            requests.append(request)
            if method == .dismiss { return .init(session: "preview", epoch: 2) }
            return .init(session: "preview", epoch: 2, token: "a", seq: 12, image: request.token == nil ? png : nil,
                         width: 1, height: 1)
        }
        #expect(!console.blocksInput)
        await console.refresh()
        #expect(console.blocksInput)
        let image = console.image
        #expect(image != nil)
        await console.refresh()
        #expect(console.image === image)
        await console.save(region: .zero, text: "stale", on: "old")
        let rect = CGRect(x: 0.1, y: 0.2, width: 0.4, height: 0.5)
        await console.save(region: rect, text: "review", on: "a")
        #expect(requests.last == ConsoleOverlayRequest(session: "preview", epoch: 2, token: "a",
            x: 0.1, y: 0.2, width: 0.4, height: 0.5, note: "review"))
        await console.dismiss()
        #expect(operations == [.status, .status, .create, .dismiss])
        #expect(!console.blocksInput && console.image == nil)
    }

    @Test("Only acknowledgement of unchanged bytes clears a submitted editor draft")
    func submitRace() async {
        var edited = true
        weak var tile: ConsolePresentation?
        let console = ConsolePresentation(session: "tile", epoch: 1) { method, _ in
            if method == .create && edited { tile?.draftText = "e\u{301}" }
            return .init(session: "tile", epoch: 1, token: "frame", image: png)
        }
        tile = console
        await console.refresh()
        console.draftText = "é"
        #expect(!console.canSave(.zero, text: String(repeating: "é", count: 2049), on: "frame"))
        #expect(!console.canSave(.zero, text: "  ", on: "frame"))
        let cleared = await console.save(region: .zero, text: console.draftText, on: "frame")
        #expect(!cleared && console.draftText.utf8.count == 3)
        edited = false
        let saved = await console.save(region: .zero, text: console.draftText, on: "frame")
        #expect(saved && console.draftText.isEmpty)
    }

    @Test("Changing frozen frames retains editor text without submitting against the replacement")
    func draftRecovery() async {
        var methods: [ConsoleOperation] = []
        var active: String? = "a"
        let console = ConsolePresentation(session: "tile", epoch: 1) { method, _ in
            methods.append(method)
            return .init(session: "tile", epoch: 1, token: active, image: active == nil ? nil : png)
        }
        await console.refresh()
        console.draftText = "unfinished"
        active = nil
        await console.refresh()
        #expect(!console.blocksInput && console.draftText == "unfinished" && console.warning != nil)
        active = "b"
        await console.refresh()
        await console.save(region: .zero, text: console.draftText, on: "a")
        #expect(methods == [.status, .status, .status])
        #expect(console.draftText == "unfinished")
        console.retire()
        #expect(console.draftText.isEmpty)
    }

    @Test("An unreadable replacement cannot erase the retained draft warning")
    func retainedDraftWarning() async {
        var step = 0
        let console = ConsolePresentation(session: "preview", epoch: 2) { _, _ in
            step += 1
            return .init(session: "preview", epoch: 2, token: step == 1 ? "a" : "b", image: step == 2 ? Data() : png)
        }
        await console.refresh()
        console.draftText = "unfinished"
        await console.refresh()
        #expect(console.token == nil && console.blocksInput)
        await console.refresh()
        #expect(console.token == "b" && console.draftText == "unfinished")
        #expect(console.warning?.hasPrefix("Draft retained.") == true)
    }

    @Test("Incoming decode failures block live input until a successful refresh")
    func recoverStatus() async {
        var step = 0
        let console = ConsolePresentation(session: "preview", epoch: 2) { _, _ in
            step += 1
            switch step {
            case 1: return .init(session: "preview", epoch: 2, token: "new", image: Data())
            case 3, 5: throw DaemonClientError.invalidResponse("disconnected")
            case 6: return .init(session: "preview", epoch: 2)
            default: return .init(session: "preview", epoch: 2, token: "new", image: png)
            }
        }
        await console.refresh()
        #expect(console.warning != nil && console.blocksInput)
        await console.refresh()
        #expect(console.warning == nil && console.image != nil)
        await console.refresh()
        #expect(console.warning != nil)
        await console.refresh()
        #expect(console.warning == nil && console.blocksInput)
        await console.refresh()
        await console.refresh()
        #expect(console.warning == nil && !console.blocksInput)
        console.warning = "Unsaved note"
        await console.refresh()
        #expect(console.warning == "Unsaved note")
    }

    @Test("Stopping a tile skips polls and ignores in-flight status")
    func stopRace() async {
        var visible = false
        var requests = 0
        let console = ConsolePresentation(session: "test", epoch: 1) { _, _ in
            requests += 1
            visible = false
            return .init(session: "test", epoch: 1, token: "late", image: png)
        }
        await console.refresh { visible }
        #expect(requests == 0)
        visible = true
        await console.refresh { visible }
        #expect(requests == 1 && !console.blocksInput)
    }

    @Test("A rejected status requests authoritative session reconciliation")
    func externalStop() async {
        var refreshes = 0
        let console = ConsolePresentation(session: "preview", epoch: 2) { _, _ in
            throw DaemonClientError.rpcError(code: -32602, message: "No active console session.")
        }
        await console.refresh(onInvalidBinding: { refreshes += 1 }, visible: { true })
        #expect(refreshes == 1)
    }

    @Test("Disconnected or stale replies do not release a frozen surface")
    func failedDismiss() async {
        let console = ConsolePresentation(session: "preview", epoch: 2) { method, _ in
            if method == .dismiss { throw DaemonClientError.invalidResponse("disconnected") }
            if method == .status { return .init(session: "preview", epoch: 1) }
            return .init(session: "preview", epoch: 2, token: "a", seq: 12, image: png, width: 1, height: 1)
        }
        await console.activate()
        await console.refresh()
        #expect(console.token == "a")
        await console.dismiss()
        #expect(console.warning != nil && console.blocksInput)
    }

    @Test("Replay uses saved pixels while the live console keeps running")
    func replay() async {
        let console = ConsolePresentation(session: "preview", epoch: 2) { method, request in
            #expect(method == .replay && request.token == "older")
            return .init(session: "preview", epoch: 2, token: "older", seq: 4, image: png, width: 1, height: 1)
        }
        let note = ConsoleAnnotation(id: "record", seq: 4, x: 0, y: 0, width: 0, height: 0,
                                     note: "saved", digest: "test", token: "older")
        let image = await console.replay(note)
        #expect(image != nil && console.image == nil && !console.blocksInput)
    }

    @Test("Reverse drag, clamped edge and point use the image rectangle")
    func region() {
        let size = CGSize(width: 200, height: 100)
        let a = CGPoint(x: 100, y: 50)
        #expect(FrozenConsole.region(from: a, to: CGPoint(x: -12, y: 10), size: size)
                == CGRect(x: 0, y: 0.1, width: 0.5, height: 0.4))
        #expect(FrozenConsole.region(from: a, to: a, size: size)
                == CGRect(x: 0.5, y: 0.5, width: 0, height: 0))
        #expect(FrozenConsole.region(from: a, to: a, size: .zero) == nil)
        let horizontal = FrozenConsole.region(from: a, to: CGPoint(x: 200, y: 50), size: size)
        #expect(horizontal?.width == 0.5 && horizontal?.height == 0.01)
        let vertical = FrozenConsole.region(from: a, to: CGPoint(x: 100, y: 100), size: size)
        #expect(vertical?.width == 0.005 && vertical?.height == 0.5)
    }
}
