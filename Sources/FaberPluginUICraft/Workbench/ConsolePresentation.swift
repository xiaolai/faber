import FaberRust
import FaberProtocol
import SwiftUI

// The daemon owns the freeze. This cache belongs to exactly one visible tile.
// Each mutation invalidates older status reads, even in the same epoch.
@Observable @MainActor
final class ConsolePresentation: Identifiable {
    typealias Call = @MainActor (ConsoleOperation, ConsoleOverlayRequest) async throws -> ConsoleOverlayState
    let session: String
    let epoch: UInt64
    let project: WorkbenchViewModel.ProjectContext?
    fileprivate var observers = 0
    private let call: Call
    private var revision = UUID()
    private var polling = false
    private(set) var token: String?
    private(set) var image: NSImage?
    private(set) var notes: [ConsoleAnnotation] = []
    private(set) var busy = false
    // Unsaved editor contents belong to this visible tile, never to a
    // replacement frame. Only a new explicit selection can reuse the text.
    var draftText = ""
    private var refreshWarning: String?
    private var actionWarning: String?
    private var missingFrozenFrame = false
    private var missingFrozenToken: String?
    var warning: String? {
        get { refreshWarning ?? actionWarning }
        set {
            refreshWarning = nil
            actionWarning = newValue
        }
    }
    var blocksInput: Bool { busy || token != nil || missingFrozenFrame }
    var canDismissFrozenFrame: Bool { token != nil || missingFrozenToken != nil }

    init(session: String, epoch: UInt64, project: WorkbenchViewModel.ProjectContext? = nil,
         call: @escaping Call) {
        self.project = project
        self.session = session
        self.epoch = epoch
        self.call = call
    }

    func retire() {
        revision = UUID()
        draftText = ""
        token = nil
        missingFrozenToken = nil
        missingFrozenFrame = false
        image = nil
    }

    func refresh(visible: () -> Bool = { true }) async {
        await refresh(onInvalidBinding: {}, visible: visible)
    }

    func refresh(onInvalidBinding: () async -> Void, visible: () -> Bool) async {
        guard !busy, !polling, visible() else { return }
        polling = true
        defer { polling = false }
        let ticket = revision
        do {
            let state = try await call(.status, .init(session: session, epoch: epoch, token: token))
            guard faber_editor_v1(2, ticket == revision, visible(), !Task.isCancelled) == 3 else { return }
            try present(state)
        } catch {
            guard faber_editor_v1(2, ticket == revision, visible(), !Task.isCancelled) == 3 else { return }
            if case DaemonClientError.rpcError(-32602, _, _) = error {
                await onInvalidBinding()
            }
            if ticket == revision, token != nil || missingFrozenFrame {
                refreshWarning = "Cannot refresh the frozen frame. " + error.localizedDescription
            }
        }
    }

    func activate() async {
        guard !blocksInput else { return }
        await update(.activate, .init(session: session, epoch: epoch))
    }

    func dismiss() async {
        guard let activeToken = token ?? missingFrozenToken else { return }
        await update(.dismiss, .init(session: session, epoch: epoch, token: activeToken))
    }

    func canSave(_ region: CGRect?, text: String, on frameToken: String) -> Bool {
        guard let region, !missingFrozenFrame, image != nil else { return false }
        let count = text.trimmingCharacters(in: .whitespacesAndNewlines).utf8.count
        let valid = faber_console_region_v1(region.minX, region.minY, region.width, region.height, UInt64(count))
        return faber_editor_v1(0, frameToken == token, !busy, valid) == 1
    }

    @discardableResult
    func save(region: CGRect, text: String, on frameToken: String) async -> Bool {
        guard canSave(region, text: text, on: frameToken) else { return false }
        let saved = await update(.create, .init(session: session, epoch: epoch, token: frameToken,
            x: region.minX, y: region.minY, width: region.width, height: region.height, note: text))
        guard faber_editor_v1(1, frameToken == token, saved, draftText.utf8.elementsEqual(text.utf8)) == 2 else {
            return false
        }
        draftText = ""
        return true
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

    @discardableResult
    private func update(_ method: ConsoleOperation, _ request: ConsoleOverlayRequest) async -> Bool {
        guard !busy else { return false }
        revision = UUID()
        let ticket = revision
        busy = true
        warning = nil
        defer { busy = false }
        do {
            let state = try await call(method, request)
            guard ticket == revision else { return false }
            try present(state)
            return true
        } catch {
            if ticket == revision { warning = error.localizedDescription }
            return false
        }
    }

    private func present(_ state: ConsoleOverlayState) throws {
        guard state.session == session, state.epoch == epoch else {
            throw DaemonClientError.invalidResponse("The console session changed.")
        }
        if token != state.token, token != nil, !draftText.isEmpty {
            actionWarning = "Draft retained. Select an area on a frozen frame to review it before saving."
        }
        if let incoming = state.token {
            if incoming != token || image == nil {
                guard let bytes = state.image, let decoded = NSImage(data: bytes) else {
                    // Never dispatch input against the live pixels underneath a failed freeze,
                    // keep token == nil so no annotation can attach, and retain the daemon's
                    // freeze token separately so dismiss() can unfreeze cleanly.
                    missingFrozenFrame = true
                    missingFrozenToken = incoming
                    image = nil
                    token = nil
                    throw DaemonClientError.invalidResponse("Cannot display the frozen frame.")
                }
                image = decoded
            }
        } else {
            image = nil
        }
        missingFrozenFrame = false
        missingFrozenToken = nil
        refreshWarning = nil
        if token != state.token { token = state.token }
        if notes != state.notes { notes = state.notes }
    }
}

extension WorkbenchViewModel {
    func console(for target: WorkbenchTargetState) -> ConsolePresentation? {
        guard let current = consoles[target.id], current.session == target.sessionId,
              current.epoch == target.epoch, current.project == projectContext else {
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

    func observeConsole(targetID: String, session: String?, epoch: UInt64, context: ProjectContext) async {
        guard let session, !Task.isCancelled, context == projectContext,
              let target = targetState(id: targetID), target.sessionId == session, target.epoch == epoch else { return }
        // Inline and overflow views can overlap. Share their frame and unsaved editor.
        let console = console(for: target) ?? ConsolePresentation(session: session, epoch: epoch, project: context) {
            [daemonClient] method, request in try await daemonClient.consoleOverlay(method, request)
        }
        console.observers += 1
        consoles[targetID] = console
        defer {
            console.observers -= 1
            if console.observers == 0 { retireConsole(console, targetID: targetID, context: context) }
        }
        while !Task.isCancelled, consoles[targetID] === console, projectContext == context {
            await console.refresh(onInvalidBinding: {
                // External stop or epoch change. Only a successful list may
                // detach the tile, never an ambiguous transport failure.
                await refreshSessionsFromDaemon()
            }) {
                guard let target = targetState(id: targetID) else { return false }
                return target.sessionId == session && target.epoch == epoch &&
                    !target.isBusy && !target.isApplying && projectContext == context
            }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
        }
    }

    private func retireConsole(_ console: ConsolePresentation, targetID: String, context: ProjectContext) {
        let session = console.session, epoch = console.epoch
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
}
