import FaberProtocol
import FaberRust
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
        var state = FaberParityBoard()
        enum Event: UInt8 { case begin, finish, started, stopped, retryClose }
        mutating func transition(_ event: Event, _ mask: UInt8 = 0) {
            state = faber_parity_board_v1(state, event.rawValue, mask)
        }

        static func bit(_ browser: ParityBrowser) -> UInt8 {
            switch browser {
            case .webkit: 1
            case .chromium: 2
            case .firefox: 4
            }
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
    private var opening = FaberParityBoard()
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
        let lane = faber_parity_lane_v1(request.op.tag)
        let state = request.op == .open ? opening : boards[key]?.state ?? FaberParityBoard()
        let route = faber_parity_route_v1(lane, boards[key] != nil, state.closing, state.busy)
        do {
            switch route {
            case 0: return .conflict("A request is in progress. Retry after it finishes.")
            case 1, 6: break
            case 2: return .init(id: key)
            case 3: return try evidence.archivedBoard(key)
            case 4: return .conflict("Retry close to release this board.")
            default: return .conflict("Board is closed. Open a new one or read saved notes.")
            }
            if request.op == .open { opening = faber_parity_board_v1(opening, 0, 0) }
            else { boards[key]?.transition(.begin) }
            defer {
                if request.op == .open { opening = faber_parity_board_v1(opening, 1, 0) }
                else { boards[key]?.transition(.finish) }
            }
            switch request.op {
            case .open:
                let existing = boards.values.first { $0.open.operationId == request.operationId }
                let mode = request.mode ?? .preview
                let count = boards.values.filter { $0.result.mode == mode }.count
                switch faber_parity_capacity_v1(UInt64(count), mode == .verify, existing != nil,
                                                existing?.state.busy == true || existing?.state.closing == true,
                                                existing?.open == request) {
                case 0: break
                case 1: return existing?.result ?? .conflict("Board not found.")
                case 2: return .conflict("Board is busy or closing. Check its status before retrying.")
                case 3: return .conflict("Reuse the original request or change operationId.")
                default: return .conflict("Close another \(mode.rawValue) board first. Use list to find open boards.")
                }
                let id = UUID().uuidString
                let result = ParityReceipt(id: id, mode: mode, width: faber_parity_dimension_v1(false, request.width ?? 0),
                                           height: faber_parity_dimension_v1(true, request.height ?? 0),
                                           theme: request.theme ?? "system", locale: request.locale ?? "system")
                return await refresh(id, Board(open: request, result: result), request)
            case .notes:
                if let current = boards[key]?.result { return .init(id: key, mode: current.mode, notes: current.notes) }
                let notes = try evidence.notes(key)
                return .init(id: key, mode: notes.first?.mode ?? .preview, notes: notes)
            case .frame:
                let current = boards[key]
                let bytes = request.browser.flatMap { current?.frames[$0] }
                let digest = current?.result.columns.first { $0.browser == request.browser }?.digest
                let plan = faber_parity_frame_source_v1(request.browser != nil, current != nil,
                    current?.result.revision == request.revision, bytes != nil, bytes.map(ArtifactStore.sha256) == digest)
                switch plan {
                case 0: return try evidence.frame(request)
                case 1:
                    guard let current, let bytes else { throw ArtifactStore.Failure.corruptObject }
                    return .init(id: key, mode: current.result.mode, revision: request.revision, data: bytes)
                default: throw ArtifactStore.Failure.corruptObject
                }
            default:
                guard var board = boards[key] else { return .conflict("Board is closed. Open a new one or read saved notes.") }
                if request.op == .status { return board.result }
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
                let plan = BrowserWorkflow.dispatch(
                    action, exists: previous != nil, closing: original.state.closing,
                    other: request.browser.map { $0 != browser } ?? false, problem: previous?.problem != nil,
                    started: original.state.started & Board.bit(browser) != 0,
                    resize: faber_parity_resize_v1(request.url != nil, mode == .verify, result.locale == original.result.locale)
                )
                if plan == .reuse {
                    columns[browser] = previous
                    continue
                }
                let retry = plan == .retry
                let cmd = ParityCommand(session: id + "-" + browser.rawValue, browser: browser,
                                        action: retry ? .open : (plan == .capture ? .capture : action),
                                        url: request.url ?? previous?.url ?? "", width: result.width, height: result.height,
                                        theme: result.theme, locale: result.locale, scroll: request.scroll)
                group.addTask { await Self.sample(driver, cmd, mode, retry: retry) }
            }
            for await sample in group {
                columns[sample.column.browser] = sample.column
                board.frames[sample.column.browser] = sample.image
                switch faber_parity_lifecycle_v1(sample.image != nil, action == .capture) {
                case 1: board.transition(.started, Board.bit(sample.column.browser))
                case 2: board.transition(.stopped, Board.bit(sample.column.browser))
                default: break
                }
            }
        }
        result.columns = ParityBrowser.allCases.compactMap { columns[$0] }
        let changedSettings = result.width != original.result.width || result.height != original.result.height
            || result.theme != original.result.theme || result.locale != original.result.locale
        let publication = faber_parity_publish_v1(action == .close, result.columns.contains { $0.problem != nil },
                                                   changedSettings, result.columns != original.result.columns)
        if publication == 0 {
            boards[id] = nil
            return .init(id: id, mode: mode)
        }
        if publication == 1 { board.transition(.retryClose) }
        if publication != 4 {
            result.revision = UUID().uuidString
            result.findings = ParityComparison.findings(result.columns, previous: publication == 2 ? [] : original.result.columns)
        }
        result.updateAvailability()
        if board.state.closing { result.message = "Some sessions could not close. Retry close." }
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
            guard let surface = response,
                  faber_parity_budget_v1(surface.png.count, JSONRPCCodec.maxPayloadSize),
                  let size = ReviewEvidenceAvailability.validateDecodablePNG(surface.png),
                  faber_parity_sample_v1(FaberParitySurface(
                    width: Int64(surface.width), height: Int64(surface.height),
                    expected_width: Int64(command.width), expected_height: Int64(command.height),
                    png_width: Int64(size.width), png_height: Int64(size.height), scroll: surface.scroll,
                    version: !surface.version.isEmpty, address: ParityRequest.validURL(surface.url),
                    budget: try surface.png.count < 5 * 1024 * 1024 || JSONEncoder().encode(surface.png).count < JSONRPCCodec.maxPayloadSize - 8192,
                    verify: mode == .verify)) else {
                column.problem = "No usable PNG for this viewport. Retry with a smaller viewport."
                return Sample(column: column)
            }
            column.url = surface.url
            column.version = surface.version
            column.scroll = surface.scroll
            let elementLimit = faber_parity_compare_v2(FaberParityCompareInput(
                op: 6, b0: false, b1: false, b2: false, b3: false, b4: false, b5: false, count: 0, value: 0
            )).limit_elements
            column.elements = Array(surface.elements.prefix(elementLimit))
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
        let frames = columns.filter { column in
            guard let digest = column.digest else { return false }
            let bytes = Array(digest.utf8)
            return faber_registry_digest_v1(bytes, bytes.count)
        }
        ok = faber_parity_available_v1(columns.count, Set(columns.map(\.browser)).count, frames.count,
                                       columns.contains { $0.problem != nil },
                                       columns.contains { !$0.warnings.isEmpty })
        code = ok ? "ok" : "gap"
        message = ok ? "" : "Some views are unavailable or have warnings. Check each column."
    }

    static func conflict(_ message: String) -> Self {
        .init(ok: false, code: "conflict", message: message)
    }
}
