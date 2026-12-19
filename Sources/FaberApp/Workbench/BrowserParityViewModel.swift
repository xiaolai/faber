import CoreGraphics
import FaberProtocol
import Foundation
import ImageIO
import Observation

enum BrowserViewportPreset: String, CaseIterable {
    case desktop = "Desktop"
    case tablet = "Tablet"
    case phone = "Phone"

    var width: Int {
        switch self {
        case .desktop: 1440
        case .tablet: 768
        case .phone: 390
        }
    }

    var height: Int {
        switch self {
        case .desktop: 900
        case .tablet: 1024
        case .phone: 844
        }
    }

    var title: String { "\(rawValue) · \(width) × \(height)" }
}

@Observable
@MainActor
final class BrowserParityViewModel {
    struct Evidence {
        let receipt: ParityReceipt
        let frames: [ParityBrowser: CGImage]
    }

    struct PinDraft {
        let boardID: String
        let browser: ParityBrowser
        let revision: String
        let x: Double
        let y: Double
        let operationID = UUID().uuidString
    }

    struct ScrollTarget: Equatable {
        let boardID: String
        let browser: ParityBrowser?
        let urls: [ParityBrowser: String]
    }

    private let send: @Sendable (ParityRequest) async throws -> ParityReceipt
    private var generation = UUID()
    private var ownsBoard = false
    private var didSeedAddress = false
    private var displayedAddress = ""
    private var pendingOpen: ParityRequest?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    private var pendingScroll: (target: ScrollTarget, request: ParityRequest)?

    private(set) var evidence: Evidence?
    private(set) var historicalEvidence: Evidence?
    private(set) var isWorking = false
    private(set) var isRefreshing = false
    private(set) var issue: String?
    private(set) var refreshIssue: String?
    private(set) var closeFailures: [String: String] = [:]
    private(set) var closingBoards: Set<String> = []
    private(set) var boards: [ParityBoardInfo] = []
    private(set) var pinDraft: PinDraft?
    private(set) var reviewedNoteID: String?
    var address = ""
    var mode: ParityMode = .preview
    var width = BrowserViewportPreset.desktop.width
    var height = BrowserViewportPreset.desktop.height
    var theme = "system"
    var locale = "system"
    var isLive = true
    var isSynced = true
    var isPinning = false
    var noteText = ""
    var focusedBrowser: ParityBrowser = .webkit
    var isEnlarged = false

    var boardID: String? { evidence?.receipt.id }
    var isArchived: Bool { evidence?.receipt.archived == true }
    private var boardAccess: WorkbenchWorkflow.Access {
        WorkbenchWorkflow.access(archived: isArchived, board: boardID, revision: evidence?.receipt.revision != nil,
            frames: evidence?.frames.isEmpty == false, working: isWorking, pin: hasActivePin,
            history: reviewedNoteID != nil, draft: pinDraft?.boardID)
    }
    var canPin: Bool { boardAccess.contains(.pin) }
    var shownEvidence: Evidence? { reviewedNoteID == nil ? evidence : historicalEvidence }
    var focusedScroll: Double {
        if let pendingScroll, pendingScroll.target == scrollTarget, let fraction = pendingScroll.request.scroll {
            return fraction
        }
        return evidence?.receipt.columns.first { $0.browser == focusedBrowser }?.scroll ?? 0
    }
    var scrollTarget: ScrollTarget? {
        guard let receipt = evidence?.receipt, let boardID = receipt.id,
              boardAccess.contains(.scroll) else { return nil }
        let browser = isSynced ? nil : focusedBrowser
        var urls: [ParityBrowser: String] = [:]
        for column in receipt.columns where browser == nil || browser == column.browser {
            urls[column.browser] = column.url
        }
        return ScrollTarget(boardID: boardID, browser: browser, urls: urls)
    }
    var draftUnavailable: Bool { boardAccess.contains(.invalidDraft) }
    private var hasActivePin: Bool { isPinning || pinDraft != nil }

    init(send: @escaping @Sendable (ParityRequest) async throws -> ParityReceipt) {
        self.send = send
    }

    func seedAddress(_ suggestion: String?) {
        guard !didSeedAddress else { return }
        didSeedAddress = true
        if address.isEmpty, let suggestion, Self.webURL(suggestion) != nil {
            address = suggestion
        }
    }

    func focus(_ browser: ParityBrowser) {
        focusedBrowser = browser
        updateAddress()
    }

    func submitAddress() async {
        guard let url = Self.webURL(address) else {
            issue = "Enter an HTTP or HTTPS URL, such as http://localhost:3000."
            return
        }
        if boardID == nil || isArchived {
            await open(url, in: mode)
        } else {
            displayedAddress = address
            await navigate(to: url, from: focusedBrowser)
        }
    }

    func selectMode(_ selected: ParityMode) async {
        guard !isArchived, selected != mode else { return }
        guard boardID != nil else {
            mode = selected
            return
        }
        guard let url = boardURL ?? Self.webURL(address) else {
            issue = "Enter an HTTP or HTTPS URL to switch modes."
            return
        }
        await open(url, in: selected)
    }

    func selectViewport(_ preset: BrowserViewportPreset) async {
        guard !isArchived else { return }
        guard let boardID else {
            width = preset.width
            height = preset.height
            return
        }
        await update(ParityRequest(op: .navigate, id: boardID, width: preset.width, height: preset.height))
    }

    func selectTheme(_ selection: String) async {
        guard !isArchived else { return }
        guard let boardID else { theme = selection; return }
        await update(ParityRequest(op: .navigate, id: boardID, theme: selection))
    }

    func selectLocale(_ selection: String) async {
        guard !isArchived else { return }
        guard let boardID else { locale = selection; return }
        await update(ParityRequest(op: .navigate, id: boardID, locale: selection))
    }

    func linkURL(_ href: String, in column: ParityColumn) -> String? {
        let base = URL(string: column.url)
        guard let target = URL(string: href, relativeTo: base)?.absoluteURL else { return nil }
        return Self.webURL(target.absoluteString)
    }

    func navigate(to url: String, from browser: ParityBrowser) async {
        guard !isArchived, let boardID else { return }
        focus(browser)
        await update(ParityRequest(op: .navigate, id: boardID, url: url, browser: isSynced ? nil : browser))
    }

    func reload() async {
        guard !isArchived, let boardID else { return }
        await update(ParityRequest(op: .reload, id: boardID, browser: isSynced ? nil : focusedBrowser))
    }

    func scroll(to fraction: Double, target requestedTarget: ScrollTarget? = nil) async {
        guard let target = scrollTarget, requestedTarget == nil || requestedTarget == target else { return }
        let request = ParityRequest(op: .scroll, id: target.boardID, browser: target.browser, scroll: fraction)
        if isWorking {
            pendingScroll = (target, request)
        } else {
            await withBoardAction { current in
                guard target == scrollTarget else { return }
                _ = await read(request, generation: current)
            }
        }
    }

    func listBoards() async {
        guard !isWorking else { return }
        do {
            let receipt = try await send(ParityRequest(op: .list))
            if receipt.ok { boards = receipt.boards }
            else { issue = receipt.message }
        } catch {
            issue = error.localizedDescription
        }
    }

    func join(_ id: String) async {
        guard !isWorking, id != boardID else { return }
        await changeBoard(ParityRequest(op: .status, id: id), ownNewBoard: false)
    }

    func monitor() async {
        while !Task.isCancelled {
            await refresh()
            do {
                try await Task.sleep(for: .milliseconds(1200))
            } catch {
                return
            }
        }
    }

    func deactivate() {
        let oldBoard = ownsBoard ? boardID : nil
        let pendingRefresh = refreshTask
        clearBoard()
        if let oldBoard {
            Task {
                await pendingRefresh?.value
                await close(oldBoard)
            }
        }
    }

    private func clearBoard(preservingDraft: Bool = false) {
        generation = UUID()
        refreshTask = nil
        pendingScroll = nil
        ownsBoard = false
        isRefreshing = false
        isWorking = false
        isEnlarged = false
        evidence = nil
        stopReviewing()
        isPinning = false
        if !preservingDraft { cancelDraft() }
        issue = nil
        refreshIssue = nil
        pendingOpen = nil
    }

    func startPin(browser: ParityBrowser, x: Double, y: Double) {
        guard canPin, !isRefreshing, historicalEvidence == nil,
              let boardID, let revision = evidence?.receipt.revision,
              evidence?.frames[browser] != nil else { return }
        focus(browser)
        pinDraft = PinDraft(boardID: boardID, browser: browser, revision: revision, x: x, y: y)
        isPinning = false
        noteText = ""
        issue = nil
    }

    func sendNote() async {
        guard let draft = pinDraft, !draftUnavailable,
              !noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let request = ParityRequest(
            op: .mark, id: draft.boardID, browser: draft.browser, revision: draft.revision,
            x: draft.x, y: draft.y, note: noteText, operationId: draft.operationID
        )
        if await update(request), pinDraft?.operationID == draft.operationID {
            cancelDraft()
        }
    }

    func cancelDraft() {
        pinDraft = nil
        isPinning = false
        noteText = ""
    }

    func review(_ note: ParityNote) async {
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
        guard current == generation, reviewedNoteID == note.id, boardID == id else { return }
        historicalEvidence = Evidence(receipt: receipt, frames: frames)
    }

    func stopReviewing() {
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
        if request != pendingOpen || attempt.operationId == nil {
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
                guard let newBoard = receipt.id, receipt.ok || !receipt.columns.isEmpty else {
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
                ownsBoard = ownNewBoard
                cancelDraft()
                stopReviewing()
                focusedBrowser = (receipt.archived ? receipt.notes.last?.browser : nil)
                    ?? receipt.columns.first?.browser ?? .webkit
                apply(Evidence(receipt: receipt, frames: frames))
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
    private func withBoardAction<Result>(_ action: @MainActor (UUID) async -> Result) async -> Result? {
        guard !isWorking else { return nil }
        let current = generation
        isWorking = true
        issue = nil
        await refreshTask?.value
        guard current == generation else { return nil }
        defer { if current == generation { isWorking = false } }
        let result = await action(current)
        while current == generation, let scroll = pendingScroll {
            if scroll.target == scrollTarget {
                _ = await read(scroll.request, generation: current)
            }
            if current == generation, pendingScroll?.target == scroll.target, pendingScroll?.request == scroll.request {
                pendingScroll = nil
            }
        }
        return result
    }

    func refresh() async {
        guard let operation = BrowserWorkflow.refresh(
            archived: isArchived, working: isWorking, pending: refreshTask != nil,
            attached: boardID != nil, live: isLive, pinned: hasActivePin
        ), let boardID else { return }
        let current = generation
        isRefreshing = operation == .capture
        let task = Task {
            _ = await read(ParityRequest(op: operation, id: boardID), generation: current, isRefresh: true)
            guard current == generation else { return }
            isRefreshing = false
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }

    private func read(_ request: ParityRequest, generation current: UUID, isRefresh: Bool = false) async -> Bool {
        do {
            var receipt = try await send(request)
            func disposition() -> WorkbenchWorkflow.Read {
                WorkbenchWorkflow.read(request, receipt, current: current == generation, board: boardID,
                    closed: request.id.map { Self.isClosed(receipt, id: $0) } ?? false,
                    refreshing: isRefresh, pinned: hasActivePin)
            }
            if disposition() == .reconcile, let id = request.id,
               let status = try? await send(ParityRequest(op: .status, id: id)),
               status.archived || Self.isClosed(status, id: id) {
                receipt = status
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
        !status.ok && status.code == "conflict" && status.id == id && status.columns.isEmpty && !status.archived
    }

    private func apply(_ result: Evidence) {
        let wasArchived = isArchived
        evidence = result
        let receipt = result.receipt
        if receipt.archived {
            ownsBoard = false
            if let id = receipt.id { closeFailures[id] = nil }
            if !wasArchived {
                issue = nil
                refreshIssue = nil
                focusedBrowser = receipt.notes.last?.browser ?? focusedBrowser
                isPinning = false
            }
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
        if address == displayedAddress || address.isEmpty {
            address = newAddress
        }
        displayedAddress = newAddress
    }

    private func loadFrames(_ receipt: ParityReceipt, reusing previous: Evidence? = nil) async -> [ParityBrowser: CGImage] {
        guard let id = receipt.id, let revision = receipt.revision else { return [:] }
        var frames: [ParityBrowser: CGImage] = [:]
        let send = self.send
        return await withTaskGroup(of: (ParityBrowser, Data?).self) { group in
            for column in receipt.columns where column.digest != nil {
                if previous?.receipt.id == id,
                   previous?.receipt.columns.contains(where: {
                       $0.browser == column.browser && $0.digest == column.digest
                   }) == true, let image = previous?.frames[column.browser] {
                    frames[column.browser] = image
                    continue
                }
                let browser = column.browser
                group.addTask {
                    let request = ParityRequest(op: .frame, id: id, browser: browser, revision: revision)
                    return (browser, try? await send(request).data)
                }
            }
            for await (browser, data) in group {
                guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
                frames[browser] = CGImageSourceCreateImageAtIndex(source, 0, nil)
            }
            return frames
        }
    }

    func closeCurrentBoard() async {
        guard let id = boardID, !isArchived else { return }
        await withBoardAction { current in
            guard !isArchived, await close(id), generation == current else { return }
            clearBoard()
        }
    }

    func retryClose(_ id: String) async {
        guard closeFailures[id] != nil else { return }
        if id == boardID && !isArchived {
            await closeCurrentBoard()
        } else {
            await close(id)
        }
    }

    @discardableResult
    private func close(_ id: String) async -> Bool {
        guard closingBoards.insert(id).inserted else { return false }
        defer { closingBoards.remove(id) }
        do {
            let response = try await send(.init(op: .close, id: id))
            if response.ok {
                closeFailures[id] = nil
                return true
            }
            closeFailures[id] = response.message.isEmpty ? "The daemon could not close this board." : response.message
        } catch {
            closeFailures[id] = error.localizedDescription
        }
        return false
    }

    static func webURL(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ParityRequest.validURL(trimmed) else { return nil }
        return URLComponents(string: trimmed)?.url?.absoluteString
    }
}
