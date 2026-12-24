import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberPluginHostUI
@testable import FaberPluginUICraft
@testable import FaberApp

private struct ParityOperationGate: Sendable {
    private let started = AsyncStream<Void>.makeStream()
    private let released = AsyncStream<Void>.makeStream()

    func pause() async {
        started.continuation.finish()
        for await _ in released.stream {}
    }

    func waitUntilPaused() async {
        for await _ in started.stream {}
    }

    func resume() {
        released.continuation.finish()
    }
}

private actor TestBrowserParityBridge {
    private let frameDigest = "431ced6916a2a21a156e38701afe55bbd7f88969fbbfc56d7fe099d47f265460"
    private(set) var requests: [ParityRequest] = []
    private var failedCloses: Set<String> = []
    private var externallyClosed: [String: Bool] = [:]

    func failNextClose(_ id: String) {
        failedCloses.insert(id)
    }

    func closeExternally(_ id: String, keepNotes: Bool) {
        externallyClosed[id] = keepNotes
    }

    func send(_ request: ParityRequest) -> ParityReceipt {
        requests.append(request)
        if request.op == .frame {
            return ParityReceipt(id: request.id, revision: request.revision, data: Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            ))
        }
        if let id = request.id, request.op == .close, failedCloses.remove(id) != nil {
            return ParityReceipt(ok: false, code: "gap", message: "Retry close.", id: id)
        }
        if let id = request.id, let keepNotes = externallyClosed[id] {
            if request.op == .capture || request.op == .mark {
                return ParityReceipt(ok: false, code: "conflict", message: "Board is closed.")
            }
            if request.op == .status, !keepNotes {
                return ParityReceipt(ok: false, code: "conflict", message: "Board is closed.", id: id)
            }
        }
        if request.op == .mark {
            return ParityReceipt(ok: false, code: "stale_revision", message: "The capture changed. Place a new pin.")
        }
        if let id = request.id, request.op == .status, id == "saved" || externallyClosed[id] == true {
            let column = ParityColumn(
                browser: .webkit, title: "Safari", url: "http://localhost:3000/saved", digest: frameDigest
            )
            var note = ParityNote(
                id: "old-note", browser: .webkit, revision: "older-revision", x: 0.25, y: 0.75,
                note: "An earlier capture", columns: [column]
            )
            note.mode = .verify
            note.width = 768
            note.height = 1024
            note.locale = "ja-JP"
            var mostRecent = note
            mostRecent.id = "latest-note"
            mostRecent.revision = "latest-revision"
            mostRecent.browser = .chromium
            mostRecent.columns = [ParityColumn(
                browser: .chromium, title: "Chrome", url: "http://localhost:3000/saved", digest: frameDigest
            )]
            mostRecent.width = 1440
            mostRecent.height = 900
            var receipt = ParityReceipt(
                id: id, mode: .verify, revision: mostRecent.revision, columns: mostRecent.columns,
                notes: [note, mostRecent], width: mostRecent.width, height: mostRecent.height
            )
            receipt.archived = true
            return receipt
        }
        if request.id == "no-images" {
            return ParityReceipt(
                ok: false, code: "gap", id: "no-images", revision: "empty-revision",
                columns: [ParityColumn(
                    browser: .webkit, title: "WebKit", url: "http://localhost:3000", problem: "Unavailable"
                )]
            )
        }
        let id = request.id ?? "board"
        let url = request.url ?? "http://localhost:3000"
        return ParityReceipt(
            id: id,
            revision: "revision-1",
            columns: [
                ParityColumn(browser: .webkit, title: "WebKit", url: url, digest: frameDigest),
                ParityColumn(browser: .chromium, title: "Chromium", url: url, digest: frameDigest),
                ParityColumn(browser: .firefox, title: "Firefox Preview", url: url, problem: "Runtime unavailable"),
            ],
            width: request.width ?? 1440,
            height: request.height ?? 900
        )
    }
}

@MainActor
struct BrowserParityViewModelTests {
    @Test func monitorStopsOnDeactivateAndOwnedBoardClosesOnceAfterRefresh() async throws {
        let bridge = TestBrowserParityBridge()
        let gate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            if request.op == .capture { await gate.pause() }
            return await bridge.send(request)
        }
        model.address = "https://example.test/"
        await model.submitAddress()
        let monitor = Task { await model.monitor() }
        await gate.waitUntilPaused()
        model.deactivate()
        model.deactivate()
        #expect(await bridge.requests.allSatisfy { $0.op != .close })
        gate.resume()
        await monitor.value
        for _ in 0..<100 {
            if await bridge.requests.contains(where: { $0.op == .close }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let requests = await bridge.requests
        #expect(requests.filter { $0.op == .close }.map(\.id) == ["board"])
        #expect(requests.filter { $0.op == .capture }.count == 1)
        #expect(model.boardID == nil)
    }

    @Test func successfulCloseForDifferentBoardDoesNotClearCurrentBoard() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { request in
            if request.op == .close { return ParityReceipt(id: "unrelated") }
            return await bridge.send(request)
        }
        await model.join("from-cli")
        await model.closeCurrentBoard()
        #expect(model.boardID == "from-cli")
        #expect(model.closeFailures["from-cli"] != nil)
    }

    @Test func oldListFailureCannotOverwriteNewBoardState() async {
        let bridge = TestBrowserParityBridge()
        let gate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            if request.op == .list {
                await gate.pause()
                return ParityReceipt(ok: false, code: "gap", message: "Stale list.")
            }
            return await bridge.send(request)
        }
        let listing = Task { await model.listBoards() }
        await gate.waitUntilPaused()
        model.deactivate()
        await model.join("from-cli")
        gate.resume()
        await listing.value
        #expect(model.issue == nil)
        #expect(model.boardID == "from-cli")
    }

    @Test func wrongBoardRevisionDigestOrTruncatedFrameCannotBePinned() async {
        for fault in ["board", "revision", "digest", "data", "error"] {
            let bridge = TestBrowserParityBridge()
            let model = BrowserParityViewModel { request in
                var reply = await bridge.send(request)
                if request.op == .frame {
                    if fault == "board" { reply.id = "other" }
                    if fault == "revision" { reply.revision = "stale" }
                    if fault == "data" { reply.data = reply.data.map { Data($0.dropLast()) } }
                    if fault == "error" { reply.ok = false }
                } else if fault == "digest" {
                    for index in reply.columns.indices { reply.columns[index].digest = "mismatch" }
                }
                return reply
            }
            await model.join("from-cli")
            #expect(model.evidence?.frames.isEmpty == true)
            model.startPin(browser: .webkit, x: 0.5, y: 0.5)
            #expect(model.pinDraft == nil)
        }
    }

    @Test func enablingPinModeKeepsTheCaptureAlreadyInProgress() async {
        let bridge = TestBrowserParityBridge()
        let gate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            var receipt = await bridge.send(request)
            if request.op == .capture {
                await gate.pause()
                receipt.revision = "completed-revision"
            }
            return receipt
        }
        await model.join("from-cli")
        let refreshing = Task { await model.refresh() }
        await gate.waitUntilPaused()
        model.isPinning = true
        #expect(model.isRefreshing)
        gate.resume()
        await refreshing.value
        model.startPin(browser: .webkit, x: 0.5, y: 0.5)
        #expect(model.pinDraft?.revision == "completed-revision")
    }

    @Test func aStatusPollDoesNotBlockPinningOrReplaceTheDraftRevision() async {
        let bridge = TestBrowserParityBridge()
        let gate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            var receipt = await bridge.send(request)
            if request.op == .status {
                await gate.pause()
                receipt.revision = "status-revision"
            }
            return receipt
        }
        model.address = "http://localhost:3000"
        await model.submitAddress()
        model.isPinning = true
        let refreshing = Task { await model.refresh() }
        await gate.waitUntilPaused()
        #expect(!model.isRefreshing)
        model.startPin(browser: .webkit, x: 0.5, y: 0.5)
        gate.resume()
        await refreshing.value
        #expect(model.pinDraft?.revision == "revision-1")
        #expect(model.shownEvidence?.receipt.revision == "revision-1")
    }

    @Test func aFailedFocusedColumnUsesAnotherColumnURLForModeSwitching() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { request in
            var receipt = await bridge.send(request)
            if request.op == .status {
                receipt.columns[0].url = ""
                receipt.columns[0].problem = "Unavailable"
            }
            return receipt
        }
        await model.join("from-cli")
        #expect(model.focusedBrowser == .webkit)
        #expect(model.address == "http://localhost:3000")
        await model.selectMode(.verify)
        let open = await bridge.requests.first { $0.op == .open }
        #expect(open?.mode == .verify)
        #expect(open?.url == "http://localhost:3000")
    }

    @Test func aBusyBoardSendsTheLatestQueuedScrollWhenReady() async throws {
        let bridge = TestBrowserParityBridge()
        let reloadGate = ParityOperationGate()
        let scrollGate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            if request.op == .reload { await reloadGate.pause() }
            var receipt = await bridge.send(request)
            if request.op == .scroll, let fraction = request.scroll {
                await scrollGate.pause()
                for index in receipt.columns.indices {
                    receipt.columns[index].scroll = fraction
                }
            }
            return receipt
        }
        await model.join("from-cli")
        let target = try #require(model.scrollTarget)
        let reloading = Task { await model.reload() }
        await reloadGate.waitUntilPaused()
        await model.scroll(to: 0.25, target: target)
        await model.scroll(to: 0.75, target: target)
        #expect(model.focusedScroll == 0.75)
        #expect(await bridge.requests.allSatisfy { $0.op != .scroll })
        reloadGate.resume()
        await scrollGate.waitUntilPaused()
        #expect(model.focusedScroll == 0.75)
        scrollGate.resume()
        await reloading.value
        #expect(model.focusedScroll == 0.75)
        let scrolls = await bridge.requests.filter { $0.op == .scroll }
        #expect(scrolls.map(\.id) == ["from-cli"])
        #expect(scrolls.map(\.scroll) == [0.75])
    }

    @Test func queuedAndDelayedScrollsDoNotCrossBoards() async throws {
        let bridge = TestBrowserParityBridge()
        let gate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            if request.op == .status, request.id == "next-board" { await gate.pause() }
            return await bridge.send(request)
        }
        await model.join("from-cli")
        let target = try #require(model.scrollTarget)
        let switching = Task { await model.join("next-board") }
        await gate.waitUntilPaused()
        await model.scroll(to: 0.25, target: target)
        gate.resume()
        await switching.value
        await model.scroll(to: 0.75, target: target)
        #expect(model.boardID == "next-board")
        #expect(await bridge.requests.allSatisfy { $0.op != .scroll })
    }

    @Test func queuedAndDelayedScrollsDoNotCrossPageURLsOnTheSameBoard() async throws {
        let bridge = TestBrowserParityBridge()
        let gate = ParityOperationGate()
        let model = BrowserParityViewModel { request in
            var receipt = await bridge.send(request)
            if request.op == .navigate {
                await gate.pause()
                for index in receipt.columns.indices where receipt.columns[index].browser != .chromium {
                    receipt.columns[index].url = "http://localhost:3000"
                }
            }
            return receipt
        }
        await model.join("from-cli")
        let target = try #require(model.scrollTarget)
        let navigating = Task { await model.navigate(to: "http://localhost:3000/next", from: .webkit) }
        await gate.waitUntilPaused()
        await model.scroll(to: 0.25, target: target)
        gate.resume()
        await navigating.value
        await model.scroll(to: 0.75, target: target)
        #expect(model.boardID == "from-cli")
        #expect(model.focusedBrowser == .webkit)
        #expect(model.address == "http://localhost:3000")
        #expect(model.scrollTarget?.urls[.chromium] == "http://localhost:3000/next")
        #expect(await bridge.requests.allSatisfy { $0.op != .scroll })
    }

    @Test func delayedScrollDoesNotMoveThePageWhilePlacingANote() async throws {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("from-cli")
        let target = try #require(model.scrollTarget)
        model.isPinning = true
        await model.scroll(to: 0.25, target: target)
        model.startPin(browser: .webkit, x: 0.5, y: 0.5)
        await model.scroll(to: 0.75, target: target)
        #expect(model.pinDraft != nil)
        #expect(await bridge.requests.allSatisfy { $0.op != .scroll })
    }

    @Test func explicitlyClosingJoinedBoardReleasesItOnce() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("from-cli")
        await model.closeCurrentBoard()
        #expect(model.boardID == nil)
        let calls = await bridge.requests
        #expect(calls.filter { $0.op == .close }.map(\.id) == ["from-cli"])
    }

    @Test func failedCloseOfPreviousBoardCanBeRetried() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        model.address = "http://localhost:3000"
        await model.submitAddress()
        await bridge.failNextClose("board")
        await model.join("from-cli")
        #expect(model.boardID == "from-cli")
        #expect(model.closeFailures["board"] == "Retry close.")
        await model.retryClose("board")
        #expect(model.closeFailures.isEmpty)
        #expect(model.boardID == "from-cli")
        let calls = await bridge.requests
        #expect(calls.filter { $0.op == .close }.map(\.id) == ["board", "board"])
    }

    @Test func captureDetectsAnExternallyClosedBoardWithoutNotes() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("from-cli")
        await bridge.closeExternally("from-cli", keepNotes: false)
        await model.refresh()
        #expect(model.boardID == nil)
        #expect(model.shownEvidence == nil)
        #expect(model.refreshIssue == "Board is closed.")
        #expect(await bridge.requests.allSatisfy { $0.op != .close })
    }

    @Test func statusDetectsAnExternallyArchivedBoardWhilePinning() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("from-cli")
        model.startPin(browser: .webkit, x: 0.5, y: 0.5)
        model.noteText = "Copy this draft."
        await bridge.closeExternally("from-cli", keepNotes: true)
        await model.refresh()
        #expect(model.isArchived)
        #expect(model.draftUnavailable)
        #expect(model.noteText == "Copy this draft.")
        #expect(model.focusedBrowser == .chromium)
        #expect(model.shownEvidence?.receipt.notes.map(\.id) == ["old-note", "latest-note"])
        #expect(await bridge.requests.allSatisfy { $0.op != .capture })
    }

    @Test func markDetectsAnExternallyClosedBoardAndKeepsTheDraft() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("from-cli")
        model.startPin(browser: .webkit, x: 0.5, y: 0.5)
        model.noteText = "Copy this draft."
        await bridge.closeExternally("from-cli", keepNotes: false)
        await model.sendNote()
        #expect(model.boardID == nil)
        #expect(model.draftUnavailable)
        #expect(model.noteText == "Copy this draft.")
        #expect(model.issue == "Board is closed.")
        await model.sendNote()
        #expect(await bridge.requests.filter { $0.op == .mark }.count == 1)
    }

    @Test func draftMarkerRequiresTheSameBoardRevisionAndBrowser() {
        let draft = BrowserParityViewModel.PinDraft(
            boardID: "board", browser: .webkit, revision: "live-revision", x: 0.25, y: 0.75
        )
        let capture = ParityReceipt(id: "board", revision: "live-revision")
        var savedCapture = capture
        savedCapture.archived = true
        savedCapture.revision = "saved-revision"
        var otherBoard = capture
        otherBoard.id = "other-board"

        #expect(BrowserParityStageView.markers(for: .webkit, in: capture, draft: draft) == [CGPoint(x: 0.25, y: 0.75)])
        #expect(BrowserParityStageView.markers(for: .webkit, in: savedCapture, draft: draft).isEmpty)
        #expect(BrowserParityStageView.markers(for: .webkit, in: otherBoard, draft: draft).isEmpty)
        #expect(BrowserParityStageView.markers(for: .chromium, in: capture, draft: draft).isEmpty)
    }

    @Test func compareSwitchTogglesBrowserMode() {
        let workbench = WorkbenchViewModel(manifest: .starter, userDefaults: UserDefaults(suiteName: "faber.test.\(UUID().uuidString)")!)
        workbench.selectLens(.compare)
        #expect(!workbench.isBrowserCompareActive)
        workbench.compareKind = .browsers
        #expect(workbench.isBrowserCompareActive)
        workbench.selectLens(.focus)
        #expect(!workbench.isBrowserCompareActive)
    }

    @Test func navigationTargetsFocusedBrowserAndSettingsApplyToAll() async throws {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        model.address = "file:///tmp/test.html"
        await model.submitAddress()
        #expect(model.issue != nil)
        #expect(await bridge.requests.isEmpty)

        model.address = "http://localhost:3000"
        await model.submitAddress()
        #expect(model.boardID == "board")
        #expect(model.evidence?.frames[.webkit] != nil)
        #expect(model.evidence?.frames[.firefox] == nil)

        model.focus(.chromium)
        model.isSynced = false
        model.address = "http://localhost:3000/demo"
        await model.submitAddress()
        await model.selectViewport(.phone)
        await model.scroll(to: 0.75)

        let requests = await bridge.requests
        let navigation = try #require(requests.first { $0.op == .navigate && $0.url != nil })
        #expect(navigation.browser == .chromium)
        #expect(navigation.url == "http://localhost:3000/demo")
        let viewport = try #require(requests.first { $0.op == .navigate && $0.width != nil })
        #expect(viewport.browser == nil)
        #expect(viewport.width == BrowserViewportPreset.phone.width)
        let scroll = try #require(requests.first { $0.op == .scroll })
        #expect(scroll.browser == .chromium)
        #expect(scroll.scroll == 0.75)
    }

    @Test func laptopUsesExactSharedViewport() async throws {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        model.address = "http://localhost:3000"
        await model.submitAddress()
        await model.selectViewport(.laptop)
        let requests = await bridge.requests
        let change = try #require(requests.last { $0.op == .navigate && $0.width != nil })
        #expect(change.width == 1280 && change.height == 720)
        #expect(change.browser == nil)
        #expect(BrowserViewportPreset.desktop.width == 1440 && BrowserViewportPreset.desktop.height == 900)
    }

    @Test func stalePinKeepsDraftAndUsesVisibleRevision() async throws {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("board")
        model.startPin(browser: .webkit, x: 0.25, y: 0.75)
        let draft = try #require(model.pinDraft)
        model.noteText = "Look at the heading."
        await model.sendNote()
        #expect(model.pinDraft?.operationID == draft.operationID)
        #expect(model.noteText == "Look at the heading.")
        #expect(model.issue == "The capture changed. Place a new pin.")

        let requests = await bridge.requests
        let mark = try #require(requests.first { $0.op == .mark })
        #expect(mark.revision == "revision-1")
        #expect(mark.x == 0.25)
        #expect(mark.y == 0.75)
        #expect(mark.operationId == draft.operationID)
        model.deactivate()
        #expect(model.boardID == nil)
        #expect(await bridge.requests.allSatisfy { $0.op != .close })
    }

    @Test func savedBoardSupportsHistoryWithoutLiveRequests() async throws {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("saved")
        #expect(model.isArchived)
        #expect(!model.canPin)
        #expect(model.focusedBrowser == .chromium)
        #expect(model.shownEvidence?.receipt.revision == "latest-revision")
        #expect(model.shownEvidence?.frames[.chromium] != nil)
        let oldNote = try #require(model.evidence?.receipt.notes.first)

        await model.refresh()
        await model.reload()
        await model.navigate(to: "http://localhost:3000/other", from: .webkit)
        await model.selectViewport(.phone)
        await model.selectTheme("dark")
        await model.selectLocale("en-GB")
        await model.selectMode(.preview)
        await model.scroll(to: 0.5)
        model.startPin(browser: .webkit, x: 0.5, y: 0.5)
        #expect(model.pinDraft == nil)
        await model.review(oldNote)
        #expect(model.shownEvidence?.receipt.revision == "older-revision")
        #expect(model.shownEvidence?.receipt.width == 768)
        #expect(model.shownEvidence?.receipt.locale == "ja-JP")
        #expect(model.shownEvidence?.frames[.webkit] != nil)
        model.stopReviewing()
        #expect(model.shownEvidence?.receipt.revision == "latest-revision")

        model.address = "http://localhost:3000/fresh"
        await model.submitAddress()
        #expect(!model.isArchived)
        #expect(model.boardID == "board")

        let requests = await bridge.requests
        #expect(requests.filter { $0.id == "saved" }.map(\.op) == [.status, .frame, .frame])
        #expect(requests.contains { $0.op == .open && $0.url == "http://localhost:3000/fresh" })
    }

    @Test func aLiveBoardWithNoImagesCannotPin() async {
        let bridge = TestBrowserParityBridge()
        let model = BrowserParityViewModel { await bridge.send($0) }
        await model.join("no-images")
        #expect(model.boardID == "no-images")
        #expect(!model.canPin)
    }
}
