#if !FABER_APP_STORE
import FaberProtocol
import FaberRuntime
import Foundation

protocol ParityDriving: Sendable {
    func perform(_ command: ParityCommand) async throws -> ParitySurface?
}

extension ParityPreviewDriver: ParityDriving {}
extension ParityWebDriver: ParityDriving {}

/// The router serializes writes per board. A refresh publishes the whole group
/// at once. Only explicitly marked frames survive a daemon restart.
actor ParityEngine {
    private struct Board {
        var open: ParityRequest
        var result: ParityReceipt
        var frames: [ParityBrowser: Data] = [:]
        var started = Set<ParityBrowser>()
        var closing = false

        func shouldReuse(_ column: ParityColumn, for action: ParityAction, target: ParityBrowser?) -> Bool {
            if closing { return column.problem == nil }
            if let target, target != column.browser { return true }
            guard column.problem != nil else { return false }
            return action == .scroll || (action == .capture && !started.contains(column.browser))
        }
    }
    private struct Sample: Sendable {
        var column: ParityColumn
        var image: Data?
    }
    private let preview: any ParityDriving
    private let verify: any ParityDriving
    private let evidence: ParityEvidence
    private var boards: [String: Board] = [:]
    // A duplicate open enters through a different router lane than a close
    // or refresh. Never return the previous revision during that await.
    private var busy = Set<String>()
    var openIDs: [String] { Array(boards.keys) }

    init(ledger: SQLiteLedger, artifacts: ArtifactStore, preview: any ParityDriving = ParityPreviewDriver(),
         verify: any ParityDriving = ParityWebDriver()) {
        evidence = ParityEvidence(ledger: ledger, artifacts: artifacts)
        self.preview = preview
        self.verify = verify
    }

    func run(_ request: ParityRequest) async -> ParityReceipt {
        do { try request.validate() }
        catch { return .init(ok: false, code: "invalidRequest", message: error.localizedDescription) }
        let key = request.id ?? "open"
        if request.op == .describe { return .discovery }
        if request.op == .list {
            let active: [ParityBoardInfo] = boards.keys.sorted().compactMap { id in
                guard let current = boards[id]?.result, let url = current.columns.first?.url else { return nil }
                return ParityBoardInfo(id: id, mode: current.mode, url: url)
            }
            guard let saved = try? evidence.archives(excluding: Set(boards.keys)) else {
                return .init(ok: false, code: "gap", message: "Cannot read saved boards.", boards: active)
            }
            return .init(boards: active + saved)
        }
        guard busy.insert(key).inserted else { return .conflict("A request is in progress. Retry after it finishes.") }
        defer { busy.remove(key) }
        do {
            switch request.op {
            case .open:
                if let (id, existing) = boards.first(where: { $0.value.open.operationId == request.operationId }) {
                    guard !busy.contains(id), !existing.closing else {
                        return .conflict("Board is busy or closing. Check its status before retrying.")
                    }
                    guard existing.open == request else { return .conflict("Reuse the original request or change operationId.") }
                    return existing.result
                }
                let mode = request.mode ?? .preview
                guard boards.values.filter({ $0.result.mode == mode }).count < (mode == .verify ? 1 : 3) else {
                    return .conflict("Close another \(mode.rawValue) board first. Use list to find open boards.")
                }
                let id = UUID().uuidString
                let result = ParityReceipt(id: id, mode: mode, width: request.width ?? 1280, height: request.height ?? 800,
                                           theme: request.theme ?? "system", locale: request.locale ?? "system")
                return await refresh(id, Board(open: request, result: result), request)
            case .notes:
                if let current = boards[key]?.result { return .init(id: key, mode: current.mode, notes: current.notes) }
                let notes = try evidence.notes(key)
                return .init(id: key, mode: notes.first?.mode ?? .preview, notes: notes)
            case .frame:
                if let browser = request.browser, let current = boards[key], current.result.revision == request.revision,
                   let bytes = current.frames[browser] {
                    return .init(id: key, mode: current.result.mode, revision: request.revision, data: bytes)
                }
                return try evidence.frame(request)
            case .close where boards[key] == nil:
                return .init(id: key)
            case .status where boards[key] == nil:
                return try evidence.archivedBoard(key)
            default:
                guard var board = boards[key] else { return .conflict("Board is closed. Open a new one or read saved notes.") }
                if request.op == .status { return board.result }
                guard !board.closing || request.op == .close else { return .conflict("Retry close to release this board.") }
                if request.op == .mark {
                    let response = try evidence.mark(request, current: board.result, frames: board.frames)
                    if response.ok {
                        board.result.notes = response.notes
                        boards[key] = board
                    }
                    return response
                }
                return await refresh(key, board, request)
            }
        } catch {
            return .init(ok: false, code: "gap", message: "Cannot read or save this revision. Check local evidence storage.")
        }
    }

    private func refresh(_ id: String, _ original: Board, _ request: ParityRequest) async -> ParityReceipt {
        var board = original
        var result = board.result
        let driver = result.mode == .preview ? preview : verify
        result.width = request.width ?? result.width
        result.height = request.height ?? result.height
        result.theme = request.theme ?? result.theme
        result.locale = request.locale ?? result.locale
        guard let action = ParityAction(rawValue: request.op.rawValue) else { return .conflict("Unknown action.") }
        let mode = result.mode
        var columns = [ParityBrowser: ParityColumn]()
        await withTaskGroup(of: Sample.self) { group in
            for browser in ParityBrowser.allCases {
                let previous = original.result.columns.first { $0.browser == browser }
                if let previous, original.shouldReuse(previous, for: action, target: request.browser) {
                    columns[browser] = previous
                    continue
                }
                let retry = previous?.problem != nil && (action == .reload || action == .navigate)
                let resize = action == .navigate && request.url == nil
                    && (mode == .verify || result.locale == original.result.locale)
                let cmd = ParityCommand(session: id + "-" + browser.rawValue, browser: browser,
                                        action: retry ? .open : (resize ? .capture : action),
                                        url: request.url ?? previous?.url ?? "", width: result.width, height: result.height,
                                        theme: result.theme, locale: result.locale, scroll: request.scroll)
                group.addTask { await Self.sample(driver, cmd, mode, retry: retry) }
            }
            for await sample in group {
                columns[sample.column.browser] = sample.column
                board.frames[sample.column.browser] = sample.image
                if sample.image != nil { board.started.insert(sample.column.browser) }
                else if action != .capture { board.started.remove(sample.column.browser) }
            }
        }
        result.columns = ParityBrowser.allCases.compactMap { columns[$0] }
        if action == .close {
            if result.columns.allSatisfy({ $0.problem == nil }) {
                boards[id] = nil
                return .init(id: id, mode: mode)
            }
            board.closing = true
        }
        let changedSettings = result.width != original.result.width || result.height != original.result.height
            || result.theme != original.result.theme || result.locale != original.result.locale
        if changedSettings || result.columns != original.result.columns || action == .close {
            result.revision = UUID().uuidString
            result.findings = ParityComparison.findings(result.columns, previous: changedSettings ? [] : original.result.columns)
        }
        result.updateAvailability()
        if board.closing { result.message = "Some sessions could not close. Retry close." }
        board.result = result
        boards[id] = board
        return result
    }

    private static func sample(_ driver: any ParityDriving, _ command: ParityCommand,
                               _ mode: ParityMode, retry: Bool) async -> Sample {
        var column = ParityColumn(browser: command.browser, title: command.browser.title(in: mode), url: command.url)
        do {
            if retry {
                var stop = command
                stop.action = .close
                _ = try await driver.perform(stop)
            }
            let response = try await driver.perform(command)
            if command.action == .close { return Sample(column: column) }
            guard let surface = response, surface.width == command.width, surface.height == command.height,
                  !surface.version.isEmpty, ParityRequest.validURL(surface.url), (0...1).contains(surface.scroll),
                  surface.png.count <= 8 * 1024 * 1024,
                  try surface.png.count < 5 * 1024 * 1024 || JSONEncoder().encode(surface.png).count < JSONRPCCodec.maxPayloadSize - 8192,
                  let size = ReviewEvidenceAvailability.validateDecodablePNG(surface.png),
                  mode == .verify || (size.width == command.width && size.height == command.height) else {
                column.problem = "No usable PNG for this viewport. Retry with a smaller viewport."
                return Sample(column: column)
            }
            column.url = surface.url
            column.version = surface.version
            column.scroll = surface.scroll
            column.elements = Array(surface.elements.prefix(150))
            column.warnings = surface.warnings
            column.digest = ArtifactStore.sha256(surface.png)
            return Sample(column: column, image: surface.png)
        } catch {
            column.problem = String(error.localizedDescription.prefix(500))
            return Sample(column: column)
        }
    }
}

extension ParityReceipt {
    mutating func updateAvailability() {
        ok = columns.allSatisfy { $0.problem == nil && $0.warnings.isEmpty }
        code = ok ? "ok" : "gap"
        message = ok ? "" : "Some views are unavailable or have warnings. Check each column."
    }

    static func conflict(_ message: String) -> Self {
        .init(ok: false, code: "conflict", message: message)
    }
}
#endif
