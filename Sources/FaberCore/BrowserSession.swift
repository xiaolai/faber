import CoreGraphics
import FaberProtocol
import Foundation
import FaberRust
import Observation

package enum BrowserViewportPreset: String, CaseIterable {
    case desktop = "Desktop"
    case laptop = "Laptop"
    case tablet = "Tablet"
    case phone = "Phone"

    private var presetID: UInt64 {
        switch self {
        case .desktop: 0
        case .tablet: 1
        case .phone: 2
        case .laptop: 3
        }
    }

    package var width: Int { Int(faber_board_width_v1(presetID)) }
    package var height: Int { Int(faber_board_height_v1(presetID)) }

    package var title: String { "\(rawValue) · \(width) × \(height)" }
}

@Observable
@MainActor
package final class BrowserSession {
    package struct Evidence {
        package let receipt: ParityReceipt
        package let frames: [ParityBrowser: CGImage]
    }

    package struct PinDraft {
        package let boardID: String
        package let browser: ParityBrowser
        package let revision: String
        package let x: Double
        package let y: Double
        package let operationID = UUID().uuidString

        package init(boardID: String, browser: ParityBrowser, revision: String, x: Double, y: Double) {
            self.boardID = boardID
            self.browser = browser
            self.revision = revision
            self.x = x
            self.y = y
        }
    }

    package struct ScrollTarget: Equatable {
        package let boardID: String
        package let browser: ParityBrowser?
        package let urls: [ParityBrowser: String]
    }

    private let send: @Sendable (ParityRequest) async throws -> ParityReceipt
    private var lifecycle = FaberParitySession()
    private var generation: UInt64 { lifecycle.generation }
    private var ownsBoard: Bool { lifecycle.owned }
    private enum Event: UInt8 { case clear, begin, finish, poll, capture, refreshed, own, join }
    private func transition(_ event: Event, _ current: UInt64? = nil) {
        lifecycle = faber_parity_session_v1(lifecycle, event.rawValue, current ?? generation)
    }

    private enum Intent: UInt8 { case submit, mode, preferences, scroll, join, mutate }
    private enum Plan: UInt8 { case ignore, local, dispatch, attach, queue }
    private func plan(_ intent: Intent, same: Bool = false, permitted: Bool = true) -> Plan {
        Plan(rawValue: faber_parity_intent_v1(intent.rawValue, boardID != nil, isArchived,
                                            isWorking, same, permitted)) ?? .ignore
    }

    private enum Decision: UInt8 {
        case reuseID, sendDraft, confirmDraft, retryClose, closed, focus, usable, address, marker, closeReply, archive, listReply

        func evaluate(_ a: Bool, _ b: Bool, _ c: Bool = false, _ d: Bool = false, _ e: Bool = false) -> UInt8 {
            faber_parity_effect_v1(rawValue, a, b, c, d, e)
        }
    }

    @ObservationIgnored private var monitorID: UUID?
    private var pendingList: UUID?
    private var didSeedAddress = false
    private var displayedAddress = ""
    private var pendingOpen: ParityRequest?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private var pendingScroll: (target: ScrollTarget, request: ParityRequest)?

    package private(set) var evidence: Evidence?
    package private(set) var historicalEvidence: Evidence?
    package var isWorking: Bool { lifecycle.working }
    package var isRefreshing: Bool { lifecycle.capturing }
    package private(set) var issue: String?
    package private(set) var refreshIssue: String?
    package private(set) var closeFailures: [String: String] = [:]
    package private(set) var closingBoards: Set<String> = []
    package private(set) var boards: [ParityBoardInfo] = []
    package private(set) var pinDraft: PinDraft?
    package private(set) var reviewedNoteID: String?
    package var address = ""
    package var mode: ParityMode = .preview
    package var width = BrowserViewportPreset.desktop.width
    package var height = BrowserViewportPreset.desktop.height
    package var theme = "system"
    package var locale = "system"
    package var isLive = true
    package var isSynced = true
    package var isPinning = false
    package var noteText = ""
    package var focusedBrowser: ParityBrowser = .webkit
    package var isEnlarged = false

    package var boardID: String? { evidence?.receipt.id }
    package var isArchived: Bool { evidence?.receipt.archived == true }
    private var boardAccess: WorkbenchWorkflow.Access {
        WorkbenchWorkflow.access(archived: isArchived, board: boardID, revision: evidence?.receipt.revision != nil,
            frames: evidence?.frames.isEmpty == false, working: isWorking, pin: hasActivePin,
            history: reviewedNoteID != nil, draft: pinDraft?.boardID)
    }
    package var canPin: Bool { boardAccess.contains(.pin) }
    package var shownEvidence: Evidence? { reviewedNoteID == nil ? evidence : historicalEvidence }
    package var focusedScroll: Double {
        if let pendingScroll, pendingScroll.target == scrollTarget, let fraction = pendingScroll.request.scroll {
            return fraction
        }
        return evidence?.receipt.columns.first { $0.browser == focusedBrowser }?.scroll ?? 0
    }
    package var scrollTarget: ScrollTarget? {
        guard let receipt = evidence?.receipt, let boardID = receipt.id,
              boardAccess.contains(.scroll) else { return nil }
        let browser = isSynced ? nil : focusedBrowser
        var urls: [ParityBrowser: String] = [:]
        for column in receipt.columns where browser == nil || browser == column.browser {
            urls[column.browser] = column.url
        }
        return ScrollTarget(boardID: boardID, browser: browser, urls: urls)
    }
    package var draftUnavailable: Bool { boardAccess.contains(.invalidDraft) }
    private var hasActivePin: Bool { isPinning || pinDraft != nil }

    package init(send: @escaping @Sendable (ParityRequest) async throws -> ParityReceipt) {
        self.send = send
    }

    package func seedAddress(_ suggestion: String?) {
        guard !didSeedAddress else { return }
        didSeedAddress = true
        if address.isEmpty, let suggestion, Self.webURL(suggestion) != nil {
            address = suggestion
        }
    }

    package func focus(_ browser: ParityBrowser) {
        focusedBrowser = browser
        updateAddress()
    }

    package func submitAddress() async {
        guard let url = Self.webURL(address) else {
            issue = "Enter an HTTP or HTTPS URL, such as http://localhost:3000."
            return
        }
        let effect = plan(.submit)
        guard effect != .ignore else { return }
        if effect == .attach {
            await open(url, in: mode)
        } else {
            displayedAddress = address
            await navigate(to: url, from: focusedBrowser)
        }
    }

    package func selectMode(_ selected: ParityMode) async {
        let effect = plan(.mode, same: selected == mode)
        guard effect != .ignore else { return }
        if effect == .local {
            mode = selected
            return
        }
        guard let url = boardURL ?? Self.webURL(address) else {
            issue = "Enter an HTTP or HTTPS URL to switch modes."
            return
        }
        await open(url, in: selected)
    }

    package func selectViewport(_ preset: BrowserViewportPreset) async {
        let effect = plan(.preferences)
        guard effect != .ignore else { return }
        if effect == .local {
            width = preset.width
            height = preset.height
            return
        }
        await update(ParityRequest(op: .navigate, id: boardID, width: preset.width, height: preset.height))
    }

    package func selectTheme(_ selection: String) async {
        let effect = plan(.preferences)
        guard effect != .ignore else { return }
        if effect == .local { theme = selection; return }
        await update(ParityRequest(op: .navigate, id: boardID, theme: selection))
    }

    package func selectLocale(_ selection: String) async {
        let effect = plan(.preferences)
        guard effect != .ignore else { return }
        if effect == .local { locale = selection; return }
        await update(ParityRequest(op: .navigate, id: boardID, locale: selection))
    }

    package func linkURL(_ href: String, in column: ParityColumn) -> String? {
        let base = URL(string: column.url)
        guard let target = URL(string: href, relativeTo: base)?.absoluteURL else { return nil }
        return Self.webURL(target.absoluteString)
    }

    package func navigate(to url: String, from browser: ParityBrowser) async {
        guard plan(.mutate) == .dispatch, let boardID else { return }
        focus(browser)
        await update(ParityRequest(op: .navigate, id: boardID, url: url, browser: isSynced ? nil : browser))
    }

    package func reload() async {
        guard plan(.mutate) == .dispatch, let boardID else { return }
        await update(ParityRequest(op: .reload, id: boardID, browser: isSynced ? nil : focusedBrowser))
    }

    package func scroll(to fraction: Double, target requestedTarget: ScrollTarget? = nil) async {
        guard let target = scrollTarget else { return }
        let effect = plan(.scroll, permitted: requestedTarget == nil || requestedTarget == target)
        guard effect != .ignore else { return }
        let request = ParityRequest(op: .scroll, id: target.boardID, browser: target.browser, scroll: fraction)
        if effect == .queue {
            pendingScroll = (target, request)
        } else {
            await withBoardAction { current in
                guard target == scrollTarget else { return }
                _ = await read(request, generation: current)
            }
        }
    }

    package func listBoards() async {
        guard !isWorking else { return }
        let current = generation
        let token = UUID()
        pendingList = token
        defer { if pendingList == token { pendingList = nil } }
        func acceptsReply() -> Bool {
            Decision.listReply.evaluate(generation == current, pendingList == token, isWorking) == 1
        }
        do {
            let receipt = try await send(ParityRequest(op: .list))
            guard acceptsReply() else { return }
            if receipt.ok { boards = receipt.boards }
            else { issue = receipt.message }
        } catch {
            if acceptsReply() { issue = error.localizedDescription }
        }
    }

    package func join(_ id: String) async {
        guard plan(.join, same: id == boardID) == .attach else { return }
        await changeBoard(ParityRequest(op: .status, id: id), ownNewBoard: false)
    }

    package func monitor() async {
        let id = UUID()
        monitorID = id
        defer { if monitorID == id { monitorID = nil } }
        while BrowserWorkflow.delay(cancelled: Task.isCancelled, current: monitorID == id) > 0 {
            await refresh()
            let delay = BrowserWorkflow.delay(cancelled: Task.isCancelled, current: monitorID == id)
            guard delay > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(delay)) }
            catch { return }
        }
    }

    package func deactivate() {
        monitorID = nil
        let oldBoard = boardID
        let pendingRefresh = refreshTask
        let release = BrowserWorkflow.release(owned: ownsBoard, attached: oldBoard != nil, archived: isArchived,
            closing: oldBoard.map(closingBoards.contains) ?? false, refreshing: pendingRefresh != nil)
        clearBoard()
        guard release != .keep, let oldBoard else { return }
        Task {
            if release == .wait { await pendingRefresh?.value }
            // The user can rejoin the same board while a capture is finishing.
            guard boardID != oldBoard else { return }
            await close(oldBoard)
        }
    }

    private func clearBoard(preservingDraft: Bool = false) {
        transition(.clear)
        refreshTask = nil
        pendingScroll = nil
        isEnlarged = false
        evidence = nil
        stopReviewing()
        isPinning = false
        if !preservingDraft { cancelDraft() }
        issue = nil
        refreshIssue = nil
        pendingOpen = nil
    }

    package func startPin(browser: ParityBrowser, x: Double, y: Double) {
        guard let boardID, let revision = evidence?.receipt.revision,
              faber_parity_fence_v1(canPin, !isRefreshing, historicalEvidence == nil,
                                    evidence?.frames[browser] != nil) else { return }
        focus(browser)
        pinDraft = PinDraft(boardID: boardID, browser: browser, revision: revision, x: x, y: y)
        isPinning = false
        noteText = ""
        issue = nil
    }

    package func sendNote() async {
        guard let draft = pinDraft, Decision.sendDraft.evaluate(!draftUnavailable,
            !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, isWorking, isArchived) == 1 else { return }
        let request = ParityRequest(
            op: .mark, id: draft.boardID, browser: draft.browser, revision: draft.revision,
            x: draft.x, y: draft.y, note: noteText, operationId: draft.operationID
        )
        let accepted = await update(request)
        if Decision.confirmDraft.evaluate(accepted, pinDraft?.operationID == draft.operationID) == 1 {
            cancelDraft()
        }
    }

    package static func markers(for browser: ParityBrowser, in receipt: ParityReceipt, draft: PinDraft?) -> [CGPoint] {
        var points = receipt.notes.compactMap { note in
            Decision.marker.evaluate(note.browser == browser, true, note.revision == receipt.revision) == 1
                ? CGPoint(x: note.x, y: note.y) : nil
        }
        if let draft, Decision.marker.evaluate(draft.browser == browser, draft.boardID == receipt.id,
                                               draft.revision == receipt.revision) == 1 {
            points.append(CGPoint(x: draft.x, y: draft.y))
        }
        return points
    }

    package func cancelDraft() {
        pinDraft = nil
        isPinning = false
        noteText = ""
    }

    package func review(_ note: ParityNote) async {
        guard let evidence, let id = evidence.receipt.id else { return }
        let current = generation
        reviewedNoteID = note.id
        historicalEvidence = nil
        focus(note.browser)
        var receipt = evidence.receipt
        receipt.columns = note.columns
        receipt.revision = note.revision
        receipt.mode = note.mode
        receipt.width = note.width
        receipt.height = note.height
        receipt.theme = note.theme
        receipt.locale = note.locale
        receipt.findings = []
        let frames = await loadFrames(receipt)
        guard faber_parity_fence_v1(current == generation, reviewedNoteID == note.id, boardID == id, !Task.isCancelled) else { return }
        historicalEvidence = Evidence(receipt: receipt, frames: frames)
    }

    package func stopReviewing() {
        reviewedNoteID = nil
        historicalEvidence = nil
    }

    private func open(_ url: String, in mode: ParityMode) async {
        guard !isWorking else { return }
        let request = ParityRequest(
            op: .open, mode: mode, url: url, width: width, height: height, theme: theme,
            locale: locale, operationId: pendingOpen?.operationId
        )
        var attempt = request
        if Decision.reuseID.evaluate(request == pendingOpen, attempt.operationId != nil) == 0 {
            attempt.operationId = UUID().uuidString
        }
        pendingOpen = attempt
        await changeBoard(attempt, ownNewBoard: true)
    }

    private func changeBoard(_ request: ParityRequest, ownNewBoard: Bool) async {
        await withBoardAction { current in
            do {
                let receipt = try await send(request)
                if current == generation && ownNewBoard { pendingOpen = nil }
                guard let newBoard = receipt.id,
                      Decision.usable.evaluate(request.id.map { $0 == newBoard } ?? true,
                                               receipt.ok, !receipt.columns.isEmpty) == 1 else {
                    if current == generation { issue = receipt.message }
                    return
                }
                let frames = await loadFrames(receipt)
                let oldBoard = ownsBoard ? boardID : nil
                let change = WorkbenchWorkflow.change(current: current == generation, ownsNew: ownNewBoard,
                                                      prior: oldBoard, next: newBoard)
                switch change {
                case .ignore: return
                case .dispose:
                    await close(newBoard)
                    return
                case .install, .replace: break
                }
                transition(ownNewBoard ? .own : .join, current)
                cancelDraft()
                stopReviewing()
                apply(Evidence(receipt: receipt, frames: frames), attaching: true)
                refreshIssue = receipt.ok ? nil : receipt.message
                address = boardURL ?? request.url ?? address
                displayedAddress = address
                if change == .replace, let oldBoard { await close(oldBoard) }
            } catch {
                if current == generation { issue = error.localizedDescription }
            }
        }
    }

    @discardableResult
    private func update(_ request: ParityRequest) async -> Bool {
        guard !isArchived else { return false }
        return await withBoardAction { current in
            guard !isArchived else {
                issue = "This board is now saved. Open a new board to continue."
                return false
            }
            return await read(request, generation: current)
        } ?? false
    }

    @discardableResult
    private func withBoardAction<Result>(_ action: @MainActor (UInt64) async -> Result) async -> Result? {
        guard !isWorking else { return nil }
        let current = generation
        transition(.begin, current)
        issue = nil
        await refreshTask?.value
        guard current == generation else { return nil }
        defer { transition(.finish, current) }
        let result = await action(current)
        while let scroll = pendingScroll {
            switch BrowserWorkflow.scroll(current: current == generation, working: lifecycle.working,
                                          pending: true, same: scroll.target == scrollTarget) {
            case .stop: return result
            case .drop: pendingScroll = nil
            case .deliver: _ = await read(scroll.request, generation: current)
            }
            if faber_parity_fence_v1(current == generation, pendingScroll?.target == scroll.target,
                                     pendingScroll?.request == scroll.request, lifecycle.working) {
                pendingScroll = nil
            }
        }
        return result
    }

    package func refresh() async {
        guard let operation = BrowserWorkflow.refresh(
            archived: isArchived, working: isWorking, pending: lifecycle.polling,
            attached: boardID != nil, live: isLive, pinned: hasActivePin
        ), let boardID else { return }
        let current = generation
        transition(operation == .capture ? .capture : .poll, current)
        let task = Task {
            _ = await read(ParityRequest(op: operation, id: boardID), generation: current, isRefresh: true)
            guard current == generation else { return }
            transition(.refreshed, current)
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func read(_ request: ParityRequest, generation current: UInt64, isRefresh: Bool = false) async -> Bool {
        do {
            var receipt = try await send(request)
            func disposition() -> WorkbenchWorkflow.Read {
                WorkbenchWorkflow.read(request, receipt, current: current == generation, board: boardID,
                    closed: request.id.map { Self.isClosed(receipt, id: $0) } ?? false,
                    refreshing: isRefresh, pinned: hasActivePin)
            }
            if disposition() == .reconcile, let id = request.id {
                let status = try await send(ParityRequest(op: .status, id: id))
                if status.archived || Self.isClosed(status, id: id) { receipt = status }
            }
            switch disposition() {
            case .stale: return false
            case .close:
                if let id = request.id { closeFailures[id] = nil }
                clearBoard(preservingDraft: true)
                recordIssue(receipt.message, isRefresh: isRefresh)
                return false
            case .reject, .reconcile:
                recordIssue(receipt.message, isRefresh: isRefresh)
                return false
            case .mismatch:
                recordIssue("The daemon returned a different board. Rejoin the current board and try again.", isRefresh: isRefresh)
                return false
            case .preserve: return receipt.ok
            case .install: break
            }
            let frames = await loadFrames(receipt, reusing: evidence)
            switch disposition() {
            case .install: break
            case .preserve: return receipt.ok
            default: return false
            }
            apply(Evidence(receipt: receipt, frames: frames))
            recordIssue(receipt.ok ? nil : receipt.message, isRefresh: isRefresh)
            return receipt.ok && !receipt.archived
        } catch {
            if current == generation { recordIssue(error.localizedDescription, isRefresh: isRefresh) }
            return false
        }
    }

    private static func isClosed(_ status: ParityReceipt, id: String) -> Bool {
        Decision.closed.evaluate(status.ok, status.code == "conflict", status.id == id,
                                 status.columns.isEmpty, status.archived) == 1
    }

    private func apply(_ result: Evidence, attaching: Bool = false) {
        let wasArchived = isArchived
        evidence = result
        let receipt = result.receipt
        let archive = Decision.archive.evaluate(receipt.archived, wasArchived)
        if archive != 0 {
            transition(.join)
            if let id = receipt.id { closeFailures[id] = nil }
        }
        if archive == 2 {
            issue = nil
            refreshIssue = nil
            isPinning = false
        }
        switch Decision.focus.evaluate(receipt.archived, wasArchived, !receipt.notes.isEmpty,
                                       attaching, !receipt.columns.isEmpty) {
        case 1: focusedBrowser = receipt.notes.last?.browser ?? focusedBrowser
        case 2: focusedBrowser = receipt.columns.first?.browser ?? focusedBrowser
        case 3: focusedBrowser = .webkit
        default: break
        }
        mode = receipt.mode
        width = receipt.width
        height = receipt.height
        theme = receipt.theme
        locale = receipt.locale
        updateAddress()
    }

    private func recordIssue(_ message: String?, isRefresh: Bool) {
        if isRefresh { refreshIssue = message }
        else { issue = message }
    }

    private var boardURL: String? {
        guard let columns = evidence?.receipt.columns else { return nil }
        let focusedURL = columns.first { $0.browser == focusedBrowser }.flatMap { Self.webURL($0.url) }
        return focusedURL ?? columns.lazy.compactMap { Self.webURL($0.url) }.first
    }

    private func updateAddress() {
        guard let newAddress = boardURL else { return }
        if Decision.address.evaluate(address == displayedAddress, address.isEmpty) == 1 {
            address = newAddress
        }
        displayedAddress = newAddress
    }

    private func loadFrames(_ receipt: ParityReceipt, reusing previous: Evidence? = nil) async -> [ParityBrowser: CGImage] {
        await ParityFrames.load(receipt, reusing: previous.map { ($0.receipt, $0.frames) }, send: send)
    }

    package func closeCurrentBoard() async {
        guard plan(.mutate) == .dispatch, let id = boardID else { return }
        await withBoardAction { current in
            guard !isArchived, await close(id), generation == current else { return }
            clearBoard()
        }
    }

    package func retryClose(_ id: String) async {
        switch Decision.retryClose.evaluate(closeFailures[id] != nil, id == boardID, isArchived, closingBoards.contains(id)) {
        case 1: await closeCurrentBoard()
        case 2: await close(id)
        default: break
        }
    }

    @discardableResult
    private func close(_ id: String) async -> Bool {
        guard closingBoards.insert(id).inserted else { return false }
        defer { closingBoards.remove(id) }
        do {
            let response = try await send(.init(op: .close, id: id))
            if Decision.closeReply.evaluate(response.ok, response.id != nil, response.id == id) == 1 {
                closeFailures[id] = nil
                return true
            }
            closeFailures[id] = response.message.isEmpty ? "The daemon could not close this board." : response.message
        } catch {
            closeFailures[id] = error.localizedDescription
        }
        return false
    }

    package static func webURL(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ParityRequest.validURL(trimmed) else { return nil }
        return URLComponents(string: trimmed)?.url?.absoluteString
    }
}
