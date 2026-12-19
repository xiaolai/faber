#if !FABER_APP_STORE
import FaberProtocol
import Foundation

struct ParityEvidence {
    let ledger: SQLiteLedger
    let artifacts: ArtifactStore
    private let profile = FaberRuntimeProfile.current.kind.rawValue

    func archives(excluding active: Set<String>) throws -> [ParityBoardInfo] {
        let rows = try ledger.transaction {
            try ledger.query("""
                SELECT board, note_json FROM parity_notes WHERE rowid IN (
                    SELECT MAX(rowid) FROM parity_notes WHERE profile=? GROUP BY board
                ) ORDER BY rowid DESC
                """, [profile])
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
        result.archived = true
        result.updateAvailability()
        if result.ok { result.message = "Saved evidence" }
        return result
    }

    func notes(_ id: String) throws -> [ParityNote] {
        let rows = try ledger.transaction {
            try ledger.query("SELECT note_json FROM parity_notes WHERE profile=? AND board=? ORDER BY rowid",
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
            try ledger.query("SELECT request_sha FROM parity_notes WHERE profile=? AND board=? AND operation=?", key)
        }
        var reply = current
        reply.ok = true
        reply.code = "ok"
        reply.message = "Note saved."
        if let row = prior.first {
            return row[0] == hash ? reply : .conflict("Use a new operationId for a different note.")
        }
        guard revision == current.revision, frames[browser] != nil,
              let source = current.columns.first(where: { $0.browser == browser }) else {
            return .conflict("The view changed or is unavailable. Refresh and mark the new revision.")
        }
        guard current.notes.count < 128 else { return .conflict("This board has 128 notes. Open a new board.") }
        let px = x * Double(current.width), py = y * Double(current.height)
        let hit = source.elements.filter {
            $0.x <= px && $0.y <= py && $0.x + $0.width >= px && $0.y + $0.height >= py
        }.min { $0.width * $0.height < $1.width * $1.height }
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
            if column.browser == browser {
                columns[index].elements = hit.map { [$0] } ?? []
            } else {
                let matches = uniqueSource && column.url == source.url ? column.elements.filter(matchesHit) : []
                columns[index].elements = matches.count == 1 ? matches : []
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
            try ledger.query("INSERT INTO parity_notes(profile,board,operation,request_sha,note_json) VALUES (?,?,?,?,?)",
                             key + [hash, try SQLiteLedger.json(note)])
        }
        reply.notes.append(note)
        return reply
    }
}
#endif
