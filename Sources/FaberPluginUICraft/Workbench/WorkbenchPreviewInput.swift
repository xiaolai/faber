import FaberPluginHostUI
import FaberProtocol
import Foundation
import SwiftUI

/// A later frame can replace the displayed one while keys are queued, provided
/// the session, subscription, generation and pixel coordinate space still match.
struct PreviewInputSource: Equatable {
    let targetID: String
    let session: String
    let ticket: UUID
    let epoch: UInt64
    let width, height: Int

    func swipe(from start: CGPoint, to end: CGPoint, duration: TimeInterval) throws -> ActRequest.Action {
        func pixel(_ point: CGPoint) -> [Double] {
            [WorkbenchWorkflow.pixel(point.x, width),
             WorkbenchWorkflow.pixel(point.y, height)]
        }
        return try .init(op: .swipe, xy: pixel(start), endXY: pixel(end),
                         durationMs: WorkbenchWorkflow.duration(duration))
    }

    static func keyboard(_ key: KeyEquivalent, characters: String, modifiers: EventModifiers) -> ActRequest.Action? {
        let blocked = !modifiers.intersection([.command, .control, .option]).isEmpty
        let name: String? = switch key {
        case .return: "Enter"
        case .delete: "Backspace"
        case .deleteForward: "Delete"
        case .tab: "Tab"
        case .escape: "Escape"
        case .upArrow: "ArrowUp"
        case .downArrow: "ArrowDown"
        case .leftArrow: "ArrowLeft"
        case .rightArrow: "ArrowRight"
        default: nil
        }
        switch WorkbenchWorkflow.keyboard(blocked: blocked, key: name != nil, text: characters,
            controls: characters.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)) {
        case .key: return try? .init(op: .key, key: name)
        case .text: return try? .init(op: .type, text: characters)
        case .reject: return nil
        }
    }
}

extension WorkbenchViewModel {
    func guestKeyFocus(_ source: PreviewInputSource, active: Bool) {
        if active { focusedGuestKeys = source }
        else if focusedGuestKeys == source { focusedGuestKeys = nil }
    }

    func previewInputSource(for id: String) -> PreviewInputSource? {
        guard !stageInputSuspended, let target = targetState(id: id), console(for: target)?.blocksInput != true,
              WorkbenchWorkflow.acceptsInput(focused: id == focusedTargetId, interactive: activeLens == .focus || activeLens == .compare,
                  browser: isBrowserCompareActive, pin: isPinModeEnabled, draft: pendingPinDraft != nil, held: isLiveFrameHeld,
                  asleep: target.isAsleep, busy: target.isBusy, applying: target.isApplying, error: target.mediaError != nil,
                  offline: target.statusWord == .offline),
              let session = target.sessionId, let ticket = target.mediaTicket, let frame = target.lastGoodFrame,
              WorkbenchWorkflow.inputFrame(frame.header, session: session, actual: frame.sessionId, epoch: target.epoch,
                  generation: target.frameGeneration, sequence: target.frameSeq, size: frame.pixelSize == frame.declaredHeaderSize)
        else { return nil }
        return PreviewInputSource(targetID: id, session: session, ticket: ticket, epoch: target.epoch,
                                  width: frame.cgImage.width, height: frame.cgImage.height)
    }

    /// Preserve ordering across a tap that focuses a field and the following keys.
    /// Never retry or redirect an action to another target after a context change.
    func enqueuePreviewInput(_ action: ActRequest.Action, from source: PreviewInputSource) {
        let current = previewInputSource(for: source.targetID) == source
        switch previewQueue.enqueue(action, source: source, current: current) {
        case .append: break
        case .reject, .merge: return
        case .cancel:
            if let i = targets.firstIndex(where: { $0.id == source.targetID }) {
                targets[i].lastError = "Input is delayed. Pending actions were cancelled. Check the preview before continuing."
                targets[i].statusWord = .issues
            }
            return
        }
        guard previewDispatch == nil else { return }
        previewDispatch = Task { @MainActor [weak self] in
            var changed = [String: PreviewInputSource]()
            while let self, let (source, action) = self.previewQueue.take() {
                guard WorkbenchWorkflow.drain(current: self.previewInputSource(for: source.targetID) == source, head: true) == .send else { continue }
                do {
                    let request = try PreviewInputRequest(session: source.session, epoch: source.epoch,
                        width: source.width, height: source.height, action: action)
                    // The daemon expires snapshot references before dispatch. Pin
                    // placement and overlays must not reuse the previous scene.
                    if let i = self.targets.firstIndex(where: { $0.id == source.targetID }) {
                        self.targets[i].inspectionTicket = UUID()
                        self.targets[i].awaitingInputInspection = true
                        changed[source.targetID] = source
                        self.targets[i].latestObservation = nil
                        self.targets[i].contrastReport = nil
                        self.targets[i].auditReceipt = nil
                        if self.hover?.target == source.targetID { self.hover = nil }
                    }
                    try await self.daemonClient.previewInput(request)
                } catch {
                    self.previewQueue.failed(source)
                    guard WorkbenchWorkflow.drain(current: self.previewInputSource(for: source.targetID) == source, head: true) == .send else { continue }
                    await self.handlePostDispatchFailure(error, targetId: source.targetID, actionKind: "preview.input")
                }
            }
            guard let self else { return }
            self.previewDispatch = nil
            // Remote control does not require accessibility. Explicit inspection
            // overlays refresh after a burst, and semantic pins inspect on demand.
            guard self.inspectionOverlay != .off else { return }
            for source in changed.values where self.previewInputSource(for: source.targetID) == source {
                self.inspectAfterInput(source)
            }
        }
    }

    /// Coalesce a burst of keys. An inspection must never block the next dispatch.
    private func inspectAfterInput(_ source: PreviewInputSource) {
        guard let i = targets.firstIndex(where: { $0.id == source.targetID && $0.sessionId == source.session &&
            $0.epoch == source.epoch && $0.mediaTicket == source.ticket }) else { return }
        let ticket = UUID()
        targets[i].inspectionTicket = ticket
        targets[i].awaitingInputInspection = true
        let context = projectContext
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, self.projectContext == context, let target = self.targetState(id: source.targetID),
                  target.inspectionTicket == ticket, target.mediaTicket == source.ticket else { return }
            await self.refreshInspectionAndAudit(targetId: source.targetID, sessionId: source.session, epoch: source.epoch)
        }
    }
}

/// Only the image rectangle receives input. In 1:1 view the enclosing native
/// scroll view owns wheel events for panning the enlarged image.
struct PreviewInputLayer: View {
    let source: PreviewInputSource
    let forwardsWheel: Bool
    let send: (ActRequest.Action, PreviewInputSource) -> Void
    let onFocus: (PreviewInputSource, Bool) -> Void
    @FocusState private var acceptsKeys: Bool
    @State private var pointer: CGPoint?
    @State private var began: Date?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if forwardsWheel {
                    ScrollView([.horizontal, .vertical]) {
                        Color.clear.frame(
                            width: WorkbenchMetrics.scrollWheelCanvasExtent,
                            height: WorkbenchMetrics.scrollWheelCanvasExtent
                        )
                    }
                    .focusable(false)
                    .defaultScrollAnchor(.center)
                    .scrollIndicators(.hidden)
                    .onScrollGeometryChange(for: CGRect.self) {
                        CGRect(origin: $0.contentOffset, size: $0.containerSize)
                    } action: { old, new in
                        // A layout can recenter the scroll view without a wheel event.
                        guard old.size == new.size, old.width > 0, old.height > 0, let pointer,
                              size.width > 0, size.height > 0 else { return }
                        let dx = (new.minX - old.minX) * CGFloat(source.width) / size.width
                        let dy = (new.minY - old.minY) * CGFloat(source.height) / size.height
                        guard abs(dx) + abs(dy) > 0, abs(dx) < CGFloat(source.width), abs(dy) < CGFloat(source.height),
                              let action = try? ActRequest.Action(op: .scroll, norm: [pointer.x, pointer.y],
                                                                  delta: [dx, dy]) else { return }
                        send(action, source)
                    }
                } else {
                    Color.clear
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                if case .active(let location) = phase {
                    pointer = normalized(location, in: size)
                } else {
                    pointer = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if began == nil { began = value.time }
                }
                .onEnded { value in
                    defer { began = nil }
                    guard let began, let start = normalized(value.startLocation, in: size),
                          let end = normalized(value.location, in: size) else { return }
                    let action: ActRequest.Action?
                    if WorkbenchWorkflow.tap(x: value.translation.width, y: value.translation.height) {
                        action = try? .init(op: .tap, norm: [start.x, start.y])
                    } else {
                        action = try? source.swipe(from: start, to: end, duration: value.time.timeIntervalSince(began))
                    }
                    guard let action else { return }
                    acceptsKeys = true
                    send(action, source)
                })
            .focusable()
            .focused($acceptsKeys)
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard acceptsKeys, let action = PreviewInputSource.keyboard(press.key, characters: press.characters,
                                                                            modifiers: press.modifiers) else { return .ignored }
                send(action, source)
                return .handled
            }
            .onChange(of: acceptsKeys) { _, active in onFocus(source, active) }
            .onDisappear { onFocus(source, false) }
            .onChange(of: source) { old, _ in
                onFocus(old, false)
                began = nil
                acceptsKeys = false
            }
            .accessibilityLabel("Interact with live preview")
        }
    }

    private func normalized(_ location: CGPoint, in size: CGSize) -> CGPoint? {
        guard size.width > 0, size.height > 0, CGRect(origin: .zero, size: size).contains(location) else { return nil }
        return CGPoint(x: location.x / size.width, y: location.y / size.height)
    }
}
