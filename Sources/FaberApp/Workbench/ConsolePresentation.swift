import FaberProtocol
import SwiftUI

// The daemon owns the freeze. This cache belongs to exactly one visible tile.
// Each mutation invalidates older status reads, even in the same epoch.
@Observable @MainActor
final class ConsolePresentation: Identifiable {
    typealias Call = @MainActor (ConsoleOperation, ConsoleOverlayRequest) async throws -> ConsoleOverlayState
    let session: String
    let epoch: UInt64
    private let call: Call
    private var revision = UUID()
    private(set) var token: String?
    private(set) var image: NSImage?
    private(set) var notes: [ConsoleAnnotation] = []
    private(set) var busy = false
    // Unsaved editor contents belong to this visible tile, never to a
    // replacement frame. Only a new explicit selection can reuse the text.
    var draftText = ""
    var warning: String?
    var blocksInput: Bool { busy || token != nil }

    init(session: String, epoch: UInt64, call: @escaping Call) {
        self.session = session
        self.epoch = epoch
        self.call = call
    }

    func retire() {
        revision = UUID()
        draftText = ""
        token = nil
        image = nil
    }

    func refresh(visible: () -> Bool = { true }) async {
        guard !busy, visible() else { return }
        let ticket = revision
        do {
            let state = try await call(.status, .init(session: session, epoch: epoch, token: token))
            guard ticket == revision, !Task.isCancelled, visible() else { return }
            try present(state)
        } catch {
            if ticket == revision, !Task.isCancelled, visible(), token != nil {
                warning = "Cannot refresh the frozen frame. " + error.localizedDescription
            }
        }
    }

    func activate() async {
        guard !blocksInput else { return }
        await update(.activate, .init(session: session, epoch: epoch))
    }

    func dismiss() async {
        guard let token else { return }
        await update(.dismiss, .init(session: session, epoch: epoch, token: token))
    }

    func save(region: CGRect, text: String, on frameToken: String) async {
        guard frameToken == token else { return }
        await update(.create, .init(session: session, epoch: epoch, token: frameToken,
            x: region.minX, y: region.minY, width: region.width, height: region.height, note: text))
    }

    func replay(_ note: ConsoleAnnotation) async -> NSImage? {
        do {
            let state = try await call(.replay, .init(session: session, epoch: epoch, token: note.token))
            guard state.session == session, state.epoch == epoch, state.token == note.token,
                  state.seq == note.seq, let bytes = state.image, let replay = NSImage(data: bytes) else {
                throw DaemonClientError.invalidResponse("Saved frame is no longer available.")
            }
            return replay
        } catch {
            warning = error.localizedDescription
            return nil
        }
    }

    private func update(_ method: ConsoleOperation, _ request: ConsoleOverlayRequest) async {
        guard !busy else { return }
        revision = UUID()
        let ticket = revision
        busy = true
        warning = nil
        defer { busy = false }
        do {
            let state = try await call(method, request)
            guard ticket == revision else { return }
            try present(state)
        } catch {
            warning = error.localizedDescription
        }
    }

    private func present(_ state: ConsoleOverlayState) throws {
        guard state.session == session, state.epoch == epoch else {
            throw DaemonClientError.invalidResponse("The console session changed.")
        }
        if let incoming = state.token {
            if incoming != token || image == nil {
                guard let bytes = state.image, let decoded = NSImage(data: bytes) else {
                    throw DaemonClientError.invalidResponse("Cannot display the frozen frame.")
                }
                image = decoded
            }
        } else {
            image = nil
        }
        if token != state.token {
            if token != nil && !draftText.isEmpty {
                warning = "Draft retained. Select an area on a frozen frame to review it before saving."
            }
            token = state.token
        }
        if notes != state.notes { notes = state.notes }
    }
}

extension WorkbenchViewModel {
    func console(for target: WorkbenchTargetState) -> ConsolePresentation? {
        guard let current = consoles[target.id], current.session == target.sessionId, current.epoch == target.epoch else {
            return nil
        }
        return current
    }

    var focusedConsole: ConsolePresentation? { focusedTarget.flatMap { console(for: $0) } }

    var noteSources: [ConsolePresentation] {
        guard let target = focusedTarget else { return [] }
        let active = console(for: target)
        let previous = (previousConsoles[target.id] ?? []).reversed().filter {
            $0.session != active?.session || $0.epoch != active?.epoch
        }
        return ([active].compactMap { $0 } + previous).filter { !$0.notes.isEmpty }
    }

    func observeConsole(targetID: String, session: String?, epoch: UInt64) async {
        guard !WorkbenchMode.isAppStoreBuild, let session, !Task.isCancelled else { return }
        let console = ConsolePresentation(session: session, epoch: epoch) { [daemonClient] method, request in
            try await daemonClient.consoleOverlay(method, request)
        }
        let context = projectContext
        consoles[targetID] = console
        defer {
            if consoles[targetID] === console { consoles[targetID] = nil }
            console.retire()
            if projectContext == context, !console.notes.isEmpty {
                previousConsoles[targetID, default: []].removeAll { $0.session == session && $0.epoch == epoch }
                // Bound the UI cache. Earlier notes remain available in the journal.
                previousConsoles[targetID, default: []].append(console)
                if previousConsoles[targetID, default: []].count > 8 {
                    previousConsoles[targetID]?.removeFirst()
                }
            }
        }
        while !Task.isCancelled, consoles[targetID] === console {
            await console.refresh {
                guard let target = targetState(id: targetID) else { return false }
                return target.sessionId == session && target.epoch == epoch &&
                    !target.isBusy && !target.isApplying && projectContext == context
            }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
        }
    }
}
