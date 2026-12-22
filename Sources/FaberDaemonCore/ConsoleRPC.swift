import FaberCore
import FaberProtocol
import FaberRust
import Foundation

struct FrozenConsole: Sendable {
    let token: String
    let frame: MediaFrame
    let displayReservation: FileHandle?
}

extension SQLiteLedger {
    // The journal deliberately has no AX snapshot ID. Visual evidence may
    // outlive a guest but must never become an automation capability.
    func consoleNotes(_ request: ConsoleOverlayRequest, epoch: UInt64? = nil, replay: Bool = false,
                      saving note: ConsoleAnnotation? = nil) throws -> [ConsoleAnnotation] {
        let key = [request.session, String(epoch ?? request.epoch)]
        func readNotes() throws -> [ConsoleAnnotation] {
            let rows = try query(replay ? .consoleReplay : .consoleNotes,
                                 replay ? key + [request.token ?? ""] : key)
            return try rows.map { row in
                try JSONDecoder().decode(ConsoleAnnotation.self, from: Data((row[0] ?? "").utf8))
            }
        }
        // Polls from visible tiles do not need a write transaction.
        guard let note else { return try lock.withLock { try readNotes() } }
        let encoded = String(decoding: try JSONEncoder().encode(note), as: UTF8.self)
        return try transaction {
            try query(.appendConsoleNote, [note.id] + key + [note.token, encoded])
            return try readNotes()
        }
    }
}

extension DaemonRouter {
    func requireLiveConsole(_ current: Session, input: PreviewInputRequest? = nil) throws {
        let frozen = media.overlay(current.session, epoch: current.epoch) != nil
        // AX actions have their own snapshot checks inside the action journal.
        let bound = input.map { $0.session == current.session && $0.epoch == current.epoch } ?? true
        let matches = input.map { media.matches($0) } ?? true
        guard faber_console_transition_v1(0, bound, frozen, matches, false) == 1 else {
            throw JSONRPCError.invalid(frozen ? "Input not sent. Dismiss the annotation layer first."
                : "Preview is stale or unavailable. Refresh the live frame.")
        }
    }

    func console(_ operation: ConsoleOperation, _ request: ConsoleOverlayRequest) throws -> JSONValue {
        let id = request.session
        guard !id.isEmpty else { throw JSONRPCError.invalid() }
        switch operation {
        case .history, .replay:
            let notes = try ledger.consoleNotes(request, replay: operation == .replay)
            if operation == .history {
                return try JSONValue(encoding: ConsoleOverlayState(session: id, epoch: request.epoch, notes: notes))
            }
            guard let first = notes.first, first.token == request.token else {
                throw JSONRPCError.invalid("No saved frame for this session, epoch and token.")
            }
            let image = try artifacts.read(first.digest)
            guard let size = RasterImageCodec.rasterDimensions(from: image) else { throw SQLiteLedger.Failure.corruptRecord }
            return try JSONValue(encoding: ConsoleOverlayState(session: id, epoch: request.epoch,
                token: first.token, seq: first.seq, image: image, width: Int(size.width), height: Int(size.height), notes: notes))
        default:
            return try serialized(id) {
                guard let current = try ledger.sessions().first(where: { $0.session == id }) else {
                    throw JSONRPCError.invalid("No active console session.")
                }
                return try transition(operation, request, current)
            }
        }
    }

    private func transition(_ operation: ConsoleOperation, _ request: ConsoleOverlayRequest,
                            _ current: Session) throws -> JSONValue {
        let id = current.session
        let epoch = current.epoch
        let frozen = media.overlay(id, epoch: epoch)
        let code: UInt8
        switch operation {
        case .activate: code = 1
        case .create: code = 2
        case .dismiss: code = 3
        case .status: code = 4
        default: throw JSONRPCError.invalid()
        }
        let frame = operation == .activate ? media.consoleFrame(id, epoch: epoch) : frozen?.frame
        let matches = frame.map { request.seq == nil || request.seq == $0.header.seq } ?? false
        let bound = epoch == request.epoch && current.status == "running"
        let sameToken = request.token != nil && request.token == frozen?.token
        let decision = faber_console_transition_v1(code, bound, frozen != nil, matches, sameToken)
        var next = frozen
        var note: ConsoleAnnotation?
        switch decision {
        case 2:
            // Leave headroom for base64 and the bounded journal in the control reply.
            guard let frame, frame.payload.count <= 8 * 1_024 * 1_024,
                  let size = RasterImageCodec.rasterDimensions(from: frame.payload),
                  Int(size.width) == Int(frame.header.width), Int(size.height) == Int(frame.header.height) else {
                throw JSONRPCError.invalid("A complete PNG or JPEG frame up to 8 MiB is required.")
            }
            var reservation: FileHandle?
            if current.platform == .windows || current.platform == .linux,
               let sessions = runtime as? RuntimeSessions {
                do {
                    reservation = try ScreenSharing.reserveOverlay(sessions.nativeGuest(current), manager: sessions.windows)
                } catch { throw JSONRPCError.invalid(error.localizedDescription) }
            }
            next = FrozenConsole(token: UUID().uuidString.lowercased(), frame: frame, displayReservation: reservation)
        case 3:
            guard let frozen, let x = request.x, let y = request.y,
                  let text = request.note?.trimmingCharacters(in: .whitespacesAndNewlines),
                  faber_console_region_v1(x, y, request.width, request.height, UInt64(text.utf8.count)) else {
                throw JSONRPCError.invalid("Select a point or box in the frame and provide a note up to 4096 bytes.")
            }
            let digest = try artifacts.put(frozen.frame.payload)
            note = ConsoleAnnotation(id: UUID().uuidString.lowercased(), seq: frozen.frame.header.seq,
                x: x, y: y, width: request.width, height: request.height, note: text, digest: digest, token: frozen.token)
        case 4: next = nil
        case 5, 6: break
        default: throw JSONRPCError.invalid("Console changed or frame unavailable. Refresh overlay.status.")
        }
        let notes = try ledger.consoleNotes(request, epoch: epoch, saving: note)
        let header = next?.frame.header
        let response = try JSONValue(encoding: ConsoleOverlayState(session: id, epoch: epoch,
            token: next?.token, seq: header?.seq, image: sameToken ? nil : next?.frame.payload,
            width: Int(header?.width ?? 0), height: Int(header?.height ?? 0), notes: notes))
        if decision == 2 || decision == 4 { media.show(next, session: id) }
        return response
    }
}
