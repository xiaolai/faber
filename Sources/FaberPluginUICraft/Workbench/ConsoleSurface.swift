import FaberPluginHostUI
import FaberProtocol
import FaberRust
import SwiftUI

private struct ConsoleTile: Equatable {
    let context: WorkbenchViewModel.ProjectContext
    let id: String
    let session: String?
    let epoch: UInt64
}

extension WorkbenchViewModel {
    func focusFrozenConsole(_ targetID: String, userInitiated: Bool) {
        let focusedAfter = userInitiated ? (targetState(id: targetID) != nil || focusedTargetId == targetID)
            : (focusedTargetId == targetID)
        let plan = faber_workbench_focus_frozen_v1(
            userInitiated,
            focusedGuestKeys?.targetID == targetID,
            hover?.target == targetID,
            pendingPinDraft?.targetId == targetID,
            pendingPinDraft?.note.isEmpty ?? false,
            focusedAfter
        )
        if plan.focus_target { focusTarget(targetID) }
        if plan.clear_guest_keys { focusedGuestKeys = nil }
        if plan.clear_hover { hover = nil }
        if plan.clear_empty_pin_draft { pendingPinDraft = nil }
        if plan.disable_pin_mode { isPinModeEnabled = false }
    }
}

extension View {
    @MainActor
    func consoleSurface(target: WorkbenchTargetState, viewModel: WorkbenchViewModel) -> some View {
        let console = viewModel.console(for: target)
        let tile = ConsoleTile(context: viewModel.projectContext, id: target.id, session: target.sessionId, epoch: target.epoch)
        return self
            .allowsHitTesting(console?.blocksInput != true)
            .overlay {
                if let console, let token = console.token, let image = console.image {
                    FrozenConsole(console: console, token: token, image: image,
                                  isFocused: viewModel.focusedTargetId == target.id) {
                        viewModel.focusFrozenConsole(target.id, userInitiated: true)
                    }
                    .id(token)
                } else if let console, console.blocksInput {
                    ZStack {
                        Color.clear
                        if console.busy { ProgressView() }
                        else { Label("Frozen frame unavailable", systemImage: "pause.fill") }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { viewModel.focusFrozenConsole(target.id, userInitiated: true) }
                }
            }
            .overlay(alignment: .top) {
                if let console, let warning = console.warning {
                    Button { console.warning = nil } label: {
                        Label(warning, systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .background(.regularMaterial)
                }
            }
            .onChange(of: console?.blocksInput == true, initial: true) { _, blocked in
                if blocked { viewModel.focusFrozenConsole(target.id, userInitiated: false) }
            }
            .task(id: tile) {
                await viewModel.observeConsole(targetID: tile.id, session: tile.session, epoch: tile.epoch, context: tile.context)
            }
    }
}

struct ConsoleOverlayButton: View {
    @Bindable var viewModel: WorkbenchViewModel

    var body: some View {
        let console = viewModel.focusedConsole
        let frozen = console?.canDismissFrozenFrame == true
        let held = viewModel.isLiveFrameHeld
        let mutex = faber_workbench_annotate_mutex_v1(
            console != nil, console?.busy == true, frozen, held
        )
        let isActive = frozen || held
        let helpText: String = {
            if frozen && held {
                return "Resume live stream and clear hold (Esc)"
            }
            if frozen {
                return "Return to live input (Esc)"
            }
            if held {
                return "Resume live frame (Space)"
            }
            return "Freeze frame to inspect and annotate (⇧⌘A)"
        }()
        Button {
            Task {
                if mutex == 2, let console {
                    await console.dismiss()
                    if held && !console.canDismissFrozenFrame {
                        viewModel.isLiveFrameHeld = false
                    }
                } else if held {
                    viewModel.toggleHoldLiveFrame()
                } else if mutex == 1, let console {
                    await console.activate()
                }
            }
        } label: {
            Label(
                isActive ? "Resume" : "Freeze & Annotate",
                systemImage: isActive ? "play.fill" : "pencil.tip.crop.circle"
            )
            .font(.caption.weight(.medium))
        }
        .keyboardShortcut("a", modifiers: [.command, .shift])
        .disabled(console?.busy == true || (!isActive && mutex == 0))
        .help(helpText)
        .accessibilityLabel(isActive ? "Resume live frame" : "Freeze and annotate frame")
    }
}

struct FrozenConsole: View {
    @Bindable var console: ConsolePresentation
    let token: String
    let image: NSImage
    let isFocused: Bool
    let select: () -> Void
    @FocusState private var surfaceFocused: Bool
    @State private var draft: CGRect?
    @State private var editing = false

    static func region(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect? {
        guard size.width > 0, size.height > 0, CGRect(origin: .zero, size: size).contains(start) else { return nil }
        let a = CGPoint(x: start.x / size.width, y: start.y / size.height)
        let b = CGPoint(x: min(1, max(0, end.x / size.width)), y: min(1, max(0, end.y / size.height)))
        if abs(end.x - start.x) < WorkbenchMetrics.spaceXS && abs(end.y - start.y) < WorkbenchMetrics.spaceXS {
            return CGRect(origin: a, size: .zero)
        }
        let width = max(abs(a.x - b.x), min(1, 1 / size.width))
        let height = max(abs(a.y - b.y), min(1, 1 / size.height))
        return CGRect(x: min(a.x, b.x, 1 - width), y: min(a.y, b.y, 1 - height), width: width, height: height)
    }

    var body: some View {
        VStack {
            HStack {
                Label("Frozen", systemImage: "pause.fill")
                Spacer()
                Text(console.draftText.isEmpty ? "Click or drag to annotate" : "Unsaved note · select an area to edit").foregroundStyle(.secondary)
                Button("Resume") { select(); Task { await console.dismiss() } }
                    .keyboardShortcut(isFocused && !editing ? .cancelAction : nil)
            }
            .font(.caption)
            .padding(.horizontal, WorkbenchMetrics.spaceSM)
            Image(nsImage: image).resizable().scaledToFit()
                .overlay {
                    GeometryReader { proxy in
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            ForEach(console.notes.filter { $0.token == token }, id: \.id) { note in
                                ConsoleMark(rect: note.rect, size: proxy.size).help(note.note)
                            }
                            if let draft { ConsoleMark(rect: draft, size: proxy.size) }
                        }
                        .contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged {
                                if !isFocused || draft == nil { select() }
                                draft = Self.region(from: $0.startLocation, to: $0.location, size: proxy.size)
                            }
                            .onEnded {
                                draft = Self.region(from: $0.startLocation, to: $0.location, size: proxy.size)
                                editing = draft != nil
                            })
                    }
                }
                .popover(isPresented: $editing) {
                    VStack(alignment: .leading) {
                        TextField("Visual note", text: $console.draftText, axis: .vertical)
                            .lineLimit(WorkbenchMetrics.compactLineLimit...WorkbenchMetrics.consoleNoteLines)
                            .accessibilityLabel("Visual note")
                        HStack {
                            Button("Cancel") { console.draftText = ""; editing = false }.keyboardShortcut(.cancelAction)
                            Spacer()
                            Button("Save Note") {
                                guard let draft else { return }
                                let submitted = console.draftText
                                Task {
                                    if await console.save(region: draft, text: submitted, on: token) {
                                        editing = false
                                    }
                                }
                            }
                            .keyboardShortcut(.defaultAction)
                            .disabled(!console.canSave(draft, text: console.draftText, on: token))
                        }
                        if let warning = console.warning { Text(warning).foregroundStyle(.red) }
                    }
                    .padding(WorkbenchMetrics.spaceLG)
                    .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.consoleEditorHeight)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("faber.console.note-popover")
                }
                .onChange(of: editing) { _, value in
                    if !value { draft = nil }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        // A CLI freeze can replace the keyboard-focused input layer without
        // a mouse event. Move focus onto the frame, never the underlying guest.
        .focusable()
        .focused($surfaceFocused)
        .task(id: isFocused && !editing) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            surfaceFocused = isFocused && !editing
        }
        .onKeyPress(.escape) {
            guard isFocused, !editing else { return .ignored }
            Task { await console.dismiss() }
            return .handled
        }
        .onExitCommand {
            if editing { editing = false }
            else if isFocused { Task { await console.dismiss() } }
        }
    }
}

private extension ConsoleAnnotation {
    var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

private struct ConsoleMark: View {
    let rect: CGRect
    let size: CGSize

    var body: some View {
        Group {
            if rect.isEmpty {
                Image(systemName: "pin.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.white, Color.accentColor)
            } else {
                Rectangle().strokeBorder(Color.accentColor, lineWidth: WorkbenchMetrics.borderWidth)
                    .background(Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity))
                    .frame(width: size.width * rect.width, height: size.height * rect.height)
            }
        }
        .position(x: size.width * rect.midX, y: size.height * rect.midY)
    }
}

struct ConsoleNotesSidebar: View {
    let viewModel: WorkbenchViewModel
    @State private var selection: Evidence?

    private struct Evidence: Identifiable {
        let note: ConsoleAnnotation
        let image: NSImage
        var id: String { note.id }
    }

    var body: some View {
        if !viewModel.noteSources.isEmpty {
            VStack(alignment: .leading) {
                Text("Visual Notes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(viewModel.noteSources, id: \.id) { console in
                    ForEach(console.notes, id: \.id) { note in
                        Button {
                            Task {
                                if let image = await console.replay(note), viewModel.noteSources.contains(where: { $0 === console }) {
                                    selection = Evidence(note: note, image: image)
                                }
                            }
                        } label: {
                            Label(note.note, systemImage: "photo")
                                .lineLimit(WorkbenchMetrics.compactLineLimit)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .sheet(item: $selection) { evidence in
                VStack {
                    Image(nsImage: evidence.image).resizable().scaledToFit().overlay {
                        GeometryReader { proxy in
                            ConsoleMark(rect: evidence.note.rect, size: proxy.size)
                        }
                    }
                    Text(evidence.note.note).textSelection(.enabled)
                    Button("Done") { selection = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(WorkbenchMetrics.spaceLG)
                .frame(width: WorkbenchMetrics.compareOverflowWidth, height: WorkbenchMetrics.compareOverflowHeight)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("faber.console.evidence-sheet")
            }
        }
    }
}
