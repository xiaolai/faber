#if !FABER_APP_STORE
import FaberProtocol
import FaberRust
import Foundation

struct ParityEvidence {
    let ledger: SQLiteLedger
    let artifacts: ArtifactStore
    private let profile = FaberRuntimeProfile.current.kind.rawValue

    func archives(excluding active: Set<String>) throws -> [ParityBoardInfo] {
        let rows = try ledger.transaction {
            try ledger.query(.latestParityNotes, [profile])
        }
        return try rows.compactMap { row in
            guard let id = row[0], !active.contains(id), let json = row[1] else { return nil }
            let note = try JSONDecoder().decode(ParityNote.self, from: Data(json.utf8))
            let url = note.columns.first { $0.browser == note.browser }?.url ?? ""
            var info = ParityBoardInfo(id: id, mode: note.mode, url: url)
            info.archived = true
            return info
        }
    }

    func archivedBoard(_ id: String) throws -> ParityReceipt {
        let saved = try notes(id)
        guard let last = saved.last else {
            // Echo the ID to distinguish a closed board from a transient busy conflict.
            return .init(ok: false, code: "conflict", message: "Board is closed. Open a new one.", id: id)
        }
        var result = ParityReceipt(id: id, mode: last.mode, revision: last.revision,
                                   columns: last.columns, notes: saved, width: last.width, height: last.height,
                                   theme: last.theme, locale: last.locale)
        // A digest in SQLite is not proof that the artifact is still readable.
        for index in result.columns.indices {
            guard let digest = result.columns[index].digest else { continue }
            do { _ = try artifacts.read(digest) }
            catch {
                result.columns[index].problem = "Saved image is missing or corrupt."
                result.columns[index].digest = nil
            }
        }
        result.archived = true
        result.updateAvailability()
        if result.ok { result.message = "Saved evidence" }
        return result
    }

    func notes(_ id: String) throws -> [ParityNote] {
        let rows = try ledger.transaction {
            try ledger.query(.parityHistory,
                             [profile, id])
        }
        return try rows.map { row in
            try JSONDecoder().decode(ParityNote.self, from: Data((row[0] ?? "").utf8))
        }
    }

    func frame(_ request: ParityRequest) throws -> ParityReceipt {
        guard let id = request.id, let note = try notes(id).first(where: { $0.revision == request.revision }),
              let digest = note.columns.first(where: { $0.browser == request.browser })?.digest else {
            return .conflict("Refresh the board. Only the current revision and marked evidence are available.")
        }
        return .init(id: id, mode: note.mode, revision: note.revision, data: try artifacts.read(digest))
    }

    func mark(_ request: ParityRequest, current: ParityReceipt, frames: [ParityBrowser: Data]) throws -> ParityReceipt {
        guard let id = request.id, let op = request.operationId, let browser = request.browser,
              let revision = request.revision, let x = request.x, let y = request.y, let text = request.note else {
            return .conflict("Incomplete mark.")
        }
        let key = [profile, id, op]
        let hash = ArtifactStore.sha256(Data(try SQLiteLedger.json(request).utf8))
        let prior = try ledger.transaction {
            try ledger.query(.parityOperation, key)
        }
        var reply = current
        reply.ok = true
        reply.code = "ok"
        reply.message = "Note saved."
        let candidate = current.columns.first { $0.browser == browser }
        let plan = faber_parity_mark_v1(!prior.isEmpty, prior.first?[0] == hash,
                                        revision == current.revision, frames[browser] != nil,
                                        candidate != nil, current.notes.count)
        switch plan {
        case 1: return reply
        case 2: return .conflict("Use a new operationId for a different note.")
        case 4: return .conflict("This board has 128 notes. Open a new board.")
        default: break
        }
        guard plan == 0, let source = candidate else {
            return .conflict("The view changed or is unavailable. Refresh and mark the new revision.")
        }
        let boxes = source.elements.map { FaberParityBox(x: $0.x, y: $0.y, w: $0.width, h: $0.height) }
        let index = faber_parity_hit_v1(boxes, boxes.count, x, y, Int64(current.width), Int64(current.height))
        let hit = source.elements.indices.contains(index) ? source.elements[index] : nil
        func matchesHit(_ element: ParityElement) -> Bool {
            element.key == hit?.key && element.tag == hit?.tag
        }
        let uniqueSource = source.elements.filter(matchesHit).count == 1
        var columns = current.columns
        for index in columns.indices {
            let column = columns[index]
            if let digest = column.digest {
                guard let bytes = frames[column.browser], try artifacts.put(bytes) == digest else {
                    throw ArtifactStore.Failure.corruptObject
                }
            }
            // Geometry identifies the source. A peer needs a unique key and tag on both sides.
            let matches = column.elements.filter(matchesHit)
            switch faber_parity_peer_v1(column.browser == browser, uniqueSource,
                                        column.url == source.url, matches.count) {
            case 1: columns[index].elements = hit.map { [$0] } ?? []
            case 2: columns[index].elements = matches
            default: columns[index].elements = []
            }
        }
        var note = ParityNote(id: UUID().uuidString, browser: browser, revision: revision,
                              x: x, y: y, note: text, columns: columns)
        note.mode = current.mode
        note.width = current.width
        note.height = current.height
        note.theme = current.theme
        note.locale = current.locale
        _ = try ledger.transaction {
            try ledger.query(.appendParityNote,
                             key + [hash, try SQLiteLedger.json(note)])
        }
        reply.notes.append(note)
        return reply
    }
}
#endif
