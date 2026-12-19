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
            [min(Double(width - 1), max(0, point.x * Double(width))),
             min(Double(height - 1), max(0, point.y * Double(height)))]
        }
        return try .init(op: .swipe, xy: pixel(start), endXY: pixel(end),
                         durationMs: UInt(min(1500, max(80, duration * 1000))))
    }

    static func keyboard(_ key: KeyEquivalent, characters: String, modifiers: EventModifiers) -> ActRequest.Action? {
        guard modifiers.intersection([.command, .control, .option]).isEmpty else { return nil }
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
        if let name { return try? .init(op: .key, key: name) }
        guard !characters.isEmpty, !characters.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || (0xF700...0xF8FF).contains($0.value)
        }) else { return nil }
        return try? .init(op: .type, text: characters)
    }
}

extension WorkbenchViewModel {
    func previewInputSource(for id: String) -> PreviewInputSource? {
        guard let target = targetState(id: id),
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
        var merged: ActRequest.Action?
        let effect = WorkbenchWorkflow.previewEffect(current: previewInputSource(for: source.targetID) == source,
            same: previewQueue.last?.0 == source, scroll: action.op == .scroll, previous: previewQueue.last?.1.op == .scroll)
        guard effect != .reject else { return }
        if effect == .merge, let a = previewQueue.last?.1.delta, let b = action.delta {
            merged = try? ActRequest.Action(op: .scroll, norm: action.norm, delta: [a[0] + b[0], a[1] + b[1]])
        }
        switch WorkbenchWorkflow.input(current: true,
                                       merge: merged != nil, count: previewQueue.count) {
        case .append: break
        case .reject: return
        case .merge:
            if let merged { previewQueue[previewQueue.count - 1].1 = merged }
            return
        case .cancel:
            previewQueue.removeAll()
            if let i = targets.firstIndex(where: { $0.id == source.targetID }) {
                targets[i].lastError = "Input is delayed. Pending actions were cancelled. Check the preview before continuing."
                targets[i].statusWord = .issues
            }
            return
        }
        previewQueue.append((source, action))
        guard previewDispatch == nil else { return }
        previewDispatch = Task { @MainActor [weak self] in
            while let self, !self.previewQueue.isEmpty {
                let (source, action) = self.previewQueue.removeFirst()
                guard WorkbenchWorkflow.previewEffect(current: self.previewInputSource(for: source.targetID) == source) == .dispatch else { continue }
                do {
                    let request = try PreviewInputRequest(session: source.session, epoch: source.epoch,
                        width: source.width, height: source.height, action: action)
                    // The daemon expires snapshot references before dispatch. Pin
                    // placement and overlays must not reuse the previous scene.
                    if let i = self.targets.firstIndex(where: { $0.id == source.targetID }) {
                        self.targets[i].latestObservation = nil
                        self.targets[i].contrastReport = nil
                        self.targets[i].auditReceipt = nil
                        self.hoveredNode = nil
                        self.hoveredSiblingGapPt = nil
                    }
                    try await self.daemonClient.previewInput(request)
                } catch {
                    self.previewQueue.removeAll { $0.0 == source }
                    guard WorkbenchWorkflow.previewEffect(current: self.previewInputSource(for: source.targetID) == source) == .dispatch else { continue }
                    await self.handlePostDispatchFailure(error, targetId: source.targetID, actionKind: "preview.input")
                }
            }
            self?.previewDispatch = nil
        }
    }
}

/// Only the image rectangle receives input. In 1:1 view the enclosing native
/// scroll view owns wheel events for panning the enlarged image.
struct PreviewInputLayer: View {
    let source: PreviewInputSource
    let forwardsWheel: Bool
    let send: (ActRequest.Action, PreviewInputSource) -> Void
    @FocusState private var acceptsKeys: Bool
    @State private var pointer: CGPoint?
    @State private var began: Date?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            Group {
                if forwardsWheel {
                    ScrollView([.horizontal, .vertical]) {
                        Color.clear.frame(width: 65536, height: 65536)
                    }
                    .defaultScrollAnchor(.center)
                    .scrollIndicators(.hidden)
                    .onScrollGeometryChange(for: CGPoint.self) { $0.contentOffset } action: { old, new in
                        guard let pointer, size.width > 0, size.height > 0 else { return }
                        let dx = (new.x - old.x) * CGFloat(source.width) / size.width
                        let dy = (new.y - old.y) * CGFloat(source.height) / size.height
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
                    if hypot(value.translation.width, value.translation.height) < 4 {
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
            .onChange(of: source) { _, _ in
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
