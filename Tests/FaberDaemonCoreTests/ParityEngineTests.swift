import CoreGraphics
import FaberCore
import FaberProtocol
import Foundation
import Testing
@testable import FaberDaemonCore

@Suite("Web Parity boards and revision evidence", .serialized)
struct ParityEngineTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("parity-\(UUID().uuidString)")
    private let open = ParityRequest(op: .open, mode: .preview, url: "https://example.test/start",
                                     width: 320, height: 320, theme: "light", locale: "en-US", operationId: "open-1")

    @Test func missingDuplicateOrUnusableColumnsAreGaps() {
        var receipt = ParityReceipt(id: "board")
        let complete = ParityBrowser.allCases.map {
            ParityColumn(browser: $0, title: $0.rawValue, url: "https://example.test/",
                         digest: String(repeating: "a", count: 64))
        }
        for incomplete in [[], Array(complete.prefix(2)), [complete[0], complete[0], complete[2]]] {
            receipt.columns = incomplete
            receipt.updateAvailability()
            #expect(!receipt.ok && receipt.code == "gap")
        }
        receipt.columns = complete
        receipt.updateAvailability()
        #expect(receipt.ok)
        for digest in [nil, "", String(repeating: "z", count: 64)] as [String?] {
            receipt.columns[2].digest = digest
            receipt.updateAvailability()
            #expect(!receipt.ok && receipt.code == "gap")
        }
    }

    private func engine(_ preview: RecordingDriver, _ verify: RecordingDriver) throws -> ParityEngine {
        ParityEngine(ledger: try SQLiteLedger(url: root.appendingPathComponent("faber.db")),
                     artifacts: ArtifactStore(root: root.appendingPathComponent("artifacts/sha256")),
                     preview: preview, verify: verify)
    }

    @Test func daemonCreatesOneSharedEngineOnlyForValidParityRequests() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = DaemonPaths(rootURL: root)
        let router = try DaemonRouter(paths: paths, runtime: RuntimeSessions(paths: paths))
        _ = try router.handle("daemon.health", nil)
        let invalid = try router.handle("parity.run", .object(["op": .string("open")])).decode(ParityReceipt.self)
        #expect(invalid.code == "invalidRequest")
        let describe = try JSONValue(encoding: ParityRequest(op: .describe))
        #expect(try router.handle("parity.run", describe).decode(ParityReceipt.self) == .discovery)
        #expect(router.parity.withLock { $0 == nil })
        let list = try JSONValue(encoding: ParityRequest(op: .list))
        // Use a blocking worker like the daemon's control socket. The RPC waits
        // synchronously for an actor, which needs a free cooperative thread.
        func listBoards() async throws -> ParityReceipt {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try router.handle("parity.run", list).decode(ParityReceipt.self)
                    })
                }
            }
        }
        let result = try await listBoards()
        #expect(result.ok && result.boards.isEmpty)
        let first = try #require(router.parity.withLock { $0 })
        _ = try await listBoards()
        #expect(router.parity.withLock { $0 === first })
    }

    @Test func duplicateOpenReturnsTheOriginalBoardAndConflictsDoNotLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let preview = try RecordingDriver(), verify = try RecordingDriver()
        let board = try engine(preview, verify)
        let initial = await board.run(open)
        let id = try #require(initial.id)
        #expect(initial.ok && initial.mode == .preview)
        #expect(initial.columns.map(\.browser) == ParityBrowser.allCases)
        #expect(initial.columns.allSatisfy { $0.digest != nil && $0.problem == nil })
        let repeated = await board.run(open)
        #expect(repeated.ok && repeated.id == id)
        var changed = open
        changed.url = "https://example.test/other"
        let conflict = await board.run(changed)
        #expect(!conflict.ok && conflict.code == "conflict")
        let launches = await preview.calls(.open)
        #expect(launches.count == 3)
        #expect(Set(launches.map(\.session)).count == 3)
        #expect(await verify.calls(.open).isEmpty)
        let list = await board.run(.init(op: .list))
        #expect(list.boards.map(\.id) == [id])
        let same = await board.run(.init(op: .capture, id: id))
        #expect(same.ok && same.revision == initial.revision)
        #expect(await preview.calls(.capture).count == 3)
        #expect(await preview.calls(.reload).isEmpty)
        let closed = await board.run(.init(op: .close, id: id))
        #expect(closed.ok)
        #expect(await preview.calls(.close).count == 3)
        #expect(await board.run(.init(op: .list)).boards.isEmpty)
    }

    @Test func duplicateOpenCannotReturnTheBoardDuringClose() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let driver = try RecordingDriver(beforeFirefoxClose: {
            started.continuation.finish()
            for await _ in resume.stream {}
        })
        let board = try engine(driver, RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        async let pending = board.run(.init(op: .close, id: id))
        for await _ in started.stream {}
        let repeated = await board.run(open)
        resume.continuation.finish()
        let closed = await pending
        #expect(repeated.code == "conflict" && repeated.columns.isEmpty)
        #expect(closed.ok)
        #expect(await driver.calls(.open).count == 3)
    }

    @Test func failedCloseRetainsOnlyPendingSessionsAndNeverReturnsStaleFrames() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver()
        let board = try engine(driver, RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        let close = ParityRequest(op: .close, id: id)
        await driver.fail(.firefox)
        let failed = await board.run(close)
        #expect(failed.code == "gap" && failed.columns.allSatisfy { $0.digest == nil })
        #expect(await board.run(open).code == "conflict")
        #expect(await board.run(.init(op: .capture, id: id)).code == "conflict")
        let frame = ParityRequest(op: .frame, id: id, browser: .webkit, revision: initial.revision)
        #expect(await board.run(frame).data == nil)
        await driver.recover()
        #expect(await board.run(close).ok)
        #expect(await board.run(close).ok)
        let calls = await driver.calls(.close)
        #expect(calls.count == 4 && calls.last?.browser == .firefox)
        let status = await board.run(.init(op: .status, id: id))
        #expect(!status.ok && status.code == "conflict" && status.id == id)
        #expect(status.columns.isEmpty && !status.archived)
        #expect(await board.run(frame).data == nil)
    }

    @Test func damagedArchiveDoesNotReportAvailableFrames() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let board = try engine(RecordingDriver(), RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        let revision = try #require(initial.revision)
        let marked = await board.run(.init(op: .mark, id: id, browser: .webkit, revision: revision,
                                           x: 0.25, y: 0.5, note: "Saved", operationId: "saved"))
        #expect(marked.ok)
        let digest = try #require(initial.columns.first?.digest)
        let store = ArtifactStore(root: root.appendingPathComponent("artifacts/sha256"))
        try Data("broken".utf8).write(to: store.url(for: digest), options: .atomic)
        let restarted = try engine(RecordingDriver(), RecordingDriver())
        let status = await restarted.run(.init(op: .status, id: id))
        #expect(status.archived && !status.ok && status.code == "gap")
        #expect(status.columns.first?.digest == nil)
        #expect(status.notes.count == 1)
    }

    @Test func archivedVerificationPreservesGapAndReadablePeers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver(unavailable: .firefox)
        let board = try engine(RecordingDriver(), driver)
        var request = open
        request.mode = .verify
        let initial = await board.run(request)
        let id = try #require(initial.id)
        let revision = try #require(initial.revision)
        let marked = await board.run(.init(op: .mark, id: id, browser: .webkit, revision: revision,
                                           x: 0.25, y: 0.5, note: "Partial", operationId: "partial"))
        #expect(marked.ok)
        await driver.recover()
        #expect(await board.run(.init(op: .close, id: id)).ok)
        let restarted = try engine(RecordingDriver(), RecordingDriver())
        let status = await restarted.run(.init(op: .status, id: id))
        #expect(!status.ok && status.archived && status.code == "gap" && status.mode == .verify)
        #expect(status.columns.first { $0.browser == .firefox }?.problem != nil)
        let notes = await restarted.run(.init(op: .notes, id: id))
        #expect(notes.ok && notes.notes == marked.notes)
        let frame = await restarted.run(.init(op: .frame, id: id, browser: .webkit, revision: revision))
        #expect(frame.ok && frame.data == driver.original)
    }

    @Test func partialVerificationKeepsIndependentEvidenceWithoutFallingBack() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let preview = try RecordingDriver(), verify = try RecordingDriver(unavailable: .firefox)
        let board = try engine(preview, verify)
        var request = open
        request.mode = .verify
        let result = await board.run(request)
        #expect(result.mode == .verify && !result.ok && result.code == "gap")
        #expect(result.columns.count == 3)
        let missing = try #require(result.columns.first { $0.browser == .firefox })
        #expect(missing.problem != nil && missing.digest == nil)
        #expect(result.columns.filter { $0.digest != nil && $0.problem == nil }.count == 2)
        #expect(result.columns.map(\.title) == ParityBrowser.allCases.map { $0.title(in: .verify) })
        #expect(await verify.calls(.open).count == 3)
        let id = try #require(result.id)
        let captured = await board.run(.init(op: .capture, id: id))
        #expect(captured.code == "gap")
        #expect(await verify.calls(.capture).count == 2)
        await verify.recover()
        let retried = await board.run(.init(op: .reload, id: id, browser: .firefox))
        #expect(retried.ok && retried.columns.allSatisfy { $0.digest != nil })
        #expect(await verify.calls(.open).count == 4)
        #expect(await preview.calls(.open).isEmpty)
    }

    @Test func targetedAndSynchronizedNavigationAndScrolling() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver()
        let board = try engine(driver, RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        let next = "https://example.test/detail"
        let targeted = await board.run(.init(op: .navigate, id: id, url: next, browser: .webkit))
        #expect(targeted.ok)
        #expect(targeted.columns.first { $0.browser == .webkit }?.url == next)
        #expect(targeted.columns.filter { $0.url == open.url }.count == 2)
        #expect(await driver.calls(.navigate).map(\.browser) == [.webkit])
        let local = await board.run(.init(op: .scroll, id: id, browser: .chromium, scroll: 0.9))
        #expect(local.columns.filter { $0.scroll == 0.9 }.map(\.browser) == [.chromium])
        #expect(await driver.calls(.scroll).map(\.browser) == [.chromium])
        let all = await board.run(.init(op: .navigate, id: id, url: next, theme: "dark", locale: "fr"))
        #expect(all.ok && all.theme == "dark" && all.locale == "fr")
        #expect(all.columns.filter { $0.url == next }.count == 3)
        let updated = await driver.calls(.navigate).filter { $0.theme == "dark" && $0.locale == "fr" }
        #expect(Set(updated.map(\.browser)) == Set(ParityBrowser.allCases))
        let synced = await board.run(.init(op: .scroll, id: id, scroll: 0.4))
        #expect(synced.ok && synced.columns.filter { $0.scroll == 0.4 }.count == 3)
        #expect(await driver.calls(.scroll).count == 4)
        let reload = await board.run(.init(op: .reload, id: id, browser: .firefox))
        #expect(reload.ok)
        #expect(await driver.calls(.reload).map(\.browser) == [.firefox])
    }

    @Test func markedFramesSurviveNavigationClosureAndRestart() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver()
        let board = try engine(driver, RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        let revision = try #require(initial.revision)
        let mark = ParityRequest(op: .mark, id: id, browser: .webkit, revision: revision,
                                 x: 0.25, y: 0.5, note: "Check the label", operationId: "mark-1")
        let marked = await board.run(mark)
        #expect(marked.ok && marked.notes.count == 1)
        let note = try #require(marked.notes.first)
        #expect(note.browser == .webkit && note.revision == revision)
        #expect(note.width == initial.width && note.height == initial.height)
        #expect(note.theme == initial.theme && note.locale == initial.locale && note.mode == initial.mode)
        #expect(note.note == mark.note && note.x == 0.25 && note.y == 0.5)
        #expect(note.columns.map(\.digest) == initial.columns.map(\.digest))
        let repeated = await board.run(mark)
        #expect(repeated.ok && repeated.notes == marked.notes)
        var conflict = mark
        conflict.note = "Different"
        #expect(await board.run(conflict).code == "conflict")
        let newer = await board.run(.init(op: .navigate, id: id, url: "https://example.test/next"))
        #expect(newer.ok && newer.revision != revision)
        var stale = mark
        stale.operationId = "mark-2"
        #expect(await board.run(stale).code == "conflict")
        #expect(await board.run(.init(op: .close, id: id)).ok)

        let fresh = try RecordingDriver()
        let restarted = try engine(fresh, RecordingDriver())
        let notes = await restarted.run(.init(op: .notes, id: id))
        #expect(notes.ok && notes.notes == marked.notes)
        let list = await restarted.run(.init(op: .list))
        #expect(list.boards.first?.id == id && list.boards.first?.archived == true)
        let saved = await restarted.run(.init(op: .status, id: id))
        #expect(saved.archived && saved.revision == revision && saved.columns == note.columns)
        #expect(await restarted.run(.init(op: .capture, id: id)).code == "conflict")
        for browser in ParityBrowser.allCases {
            let frame = await restarted.run(.init(op: .frame, id: id, browser: browser, revision: revision))
            #expect(frame.ok && frame.data == driver.original)
        }
        #expect(await fresh.calls(.open).isEmpty)
    }

    @Test func captureDetectsDOMOnlyUpdatesAndMarksOnlyUnambiguousPeers() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver()
        let board = try engine(driver, RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        let label = try #require(initial.columns.first?.elements.first)
        var unrelated = label
        unrelated.key = "#other"
        var moved = label
        moved.x = 200
        moved.clipped = true
        await driver.replaceDOM(.chromium, [unrelated, moved])
        await driver.replaceDOM(.firefox, [label, moved])
        let changed = await board.run(.init(op: .capture, id: id))
        #expect(changed.columns.map(\.digest) == initial.columns.map(\.digest))
        #expect(changed.revision != initial.revision)
        #expect(changed.findings.contains { $0.contains("#label") && $0.contains("clipped") })
        let obsolete = await board.run(.init(op: .frame, id: id, browser: .webkit, revision: initial.revision))
        #expect(obsolete.code == "conflict" && obsolete.data == nil)
        let mark = await board.run(.init(op: .mark, id: id, browser: .webkit, revision: changed.revision,
                                         x: 0.25, y: 0.5, note: "Compare label", operationId: "compare"))
        let peers = try #require(mark.notes.first?.columns)
        #expect(peers.first { $0.browser == .webkit }?.elements == [label])
        #expect(peers.first { $0.browser == .chromium }?.elements == [moved])
        #expect(peers.first { $0.browser == .firefox }?.elements == [])

        let duplicate = await board.run(.init(op: .mark, id: id, browser: .firefox, revision: changed.revision,
                                              x: 0.65, y: 0.5, note: "Second label", operationId: "duplicate"))
        let selected = try #require(duplicate.notes.last?.columns)
        #expect(selected.first { $0.browser == .firefox }?.elements == [moved])
        #expect(selected.first { $0.browser == .webkit }?.elements == [])
        #expect(selected.first { $0.browser == .chromium }?.elements == [])
    }

    @Test func transientGapRecoversWithoutRenavigatingOrLosingScroll() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver()
        let board = try engine(driver, RecordingDriver())
        let initial = await board.run(open)
        let id = try #require(initial.id)
        _ = await board.run(.init(op: .scroll, id: id, scroll: 0.4))
        let themed = await board.run(.init(op: .navigate, id: id, theme: "dark"))
        #expect(themed.columns.allSatisfy { $0.scroll == 0.4 })
        await driver.fail(.webkit)
        let gap = await board.run(.init(op: .capture, id: id))
        #expect(gap.code == "gap" && gap.columns.first?.digest == nil)
        await driver.recover()
        let ready = await board.run(.init(op: .capture, id: id))
        #expect(ready.ok && ready.columns.allSatisfy { $0.scroll == 0.4 })
        #expect(await driver.calls(.navigate).isEmpty)
        #expect(await driver.calls(.open).count == 3)
    }

    @Test func invalidRequestNeverDispatches() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let driver = try RecordingDriver()
        let board = try engine(driver, RecordingDriver())
        var invalid = open
        invalid.url = "file:///tmp/private"
        #expect(await board.run(invalid).code == "invalidRequest")
        #expect(await driver.calls(.open).isEmpty)
    }

    private actor RecordingDriver: ParityDriving {
        enum Failure: Error { case unavailable, missing }
        let original: Data
        private let changed: Data
        private var unavailable: ParityBrowser?
        private var log: [ParityCommand] = []
        private var pages: [String: ParitySurface] = [:]

        private let beforeFirefoxClose: @Sendable () async -> Void

        init(unavailable: ParityBrowser? = nil, beforeFirefoxClose: @escaping @Sendable () async -> Void = {}) throws {
            self.beforeFirefoxClose = beforeFirefoxClose
            self.unavailable = unavailable
            original = try Self.solidPNG(r: 255, g: 255, b: 255, size: 320)
            changed = try Self.solidPNG(r: 20, g: 24, b: 32, size: 320)
        }

        private static func solidPNG(r: UInt8, g: UInt8, b: UInt8, size: Int) throws -> Data {
            var bytes = [UInt8](repeating: 255, count: size * size * 4)
            for idx in stride(from: 0, to: bytes.count, by: 4) {
                bytes[idx] = r
                bytes[idx + 1] = g
                bytes[idx + 2] = b
                bytes[idx + 3] = 255
            }
            let space = CGColorSpaceCreateDeviceRGB()
            guard let provider = CGDataProvider(data: Data(bytes) as CFData),
                  let image = CGImage(
                      width: size,
                      height: size,
                      bitsPerComponent: 8,
                      bitsPerPixel: 32,
                      bytesPerRow: size * 4,
                      space: space,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                      provider: provider,
                      decode: nil,
                      shouldInterpolate: false,
                      intent: .defaultIntent
                  )
            else {
                throw LayerNormalizerError.imageCreationFailed
            }
            return try RasterImageCodec.pngData(from: image)
        }

        func recover() { unavailable = nil }
        func fail(_ browser: ParityBrowser) { unavailable = browser }

        func replaceDOM(_ browser: ParityBrowser, _ elements: [ParityElement]) {
            guard let session = log.last(where: { $0.browser == browser })?.session else { return }
            pages[session]?.elements = elements
        }

        func calls(_ action: ParityAction) -> [ParityCommand] { log.filter { $0.action == action } }

        func perform(_ command: ParityCommand) async throws -> ParitySurface? {
            log.append(command)
            if command.browser == unavailable { throw Failure.unavailable }
            if command.action == .close {
                if command.browser == .firefox { await beforeFirefoxClose() }
                pages[command.session] = nil
                return nil
            }
            if command.action == .open {
                pages[command.session] = ParitySurface(
                    png: original, version: "1.0", url: command.url, width: command.width, height: command.height,
                    elements: [.init(key: "#label", tag: "a", text: "Next", x: 64, y: 148, width: 40, height: 30)]
                )
            }
            guard var page = pages[command.session] else { throw Failure.missing }
            if command.action == .navigate {
                page.url = command.url
                page.png = changed
                page.scroll = 0
            }
            if command.action == .scroll { page.scroll = command.scroll ?? 0 }
            pages[command.session] = page
            return page
        }
    }
}
