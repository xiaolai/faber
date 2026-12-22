import FaberPluginHostUI
import FaberProtocol
import SwiftUI

struct PNGReviewStage: View {
    @Bindable var session: PNGReviewSession
    let close: () -> Void
    @FocusState private var composing: Bool
    @State private var confirmingRevoke = false

    var body: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            header
            if let problem = session.writeProblem ?? session.problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let frame = session.frame {
                canvas(frame)
                if session.output != nil {
                    composer
                } else if session.previewOnly {
                    HStack {
                        Label("Preview only · Local changes appear automatically", systemImage: "photo")
                            .foregroundStyle(.secondary)
                            .font(.callout)
                        if session.canEnableReview {
                            Button("Enable Review") { session.startReview() }
                                .help("Give the local Faber daemon and connected agents access to this PNG.")
                        }
                    }
                }
            } else if session.revoked {
                ContentUnavailableView("Review Access Removed", systemImage: "lock",
                                       description: Text("Choose a PNG to start a new review."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.problem != nil {
                ContentUnavailableView("PNG Unavailable", systemImage: "photo.badge.exclamationmark",
                                       description: Text("Use File → Open Project or PNG to choose another image."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Opening PNG…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(WorkbenchMetrics.spaceLG)
        .confirmationDialog("Remove access to this review?", isPresented: $confirmingRevoke, titleVisibility: .visible) {
            Button("Remove Access", role: .destructive) {
                Task { await session.changeAccess(.revokeAccess) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops updates and blocks access to the image, its versions and review notes.")
        }
    }

    private var header: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Button(action: close) {
                Label("Close Review", systemImage: "xmark.circle")
                    .labelStyle(.iconOnly)
                    .frame(width: WorkbenchMetrics.iconButtonSize, height: WorkbenchMetrics.iconButtonSize)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Close Review")
            .buttonStyle(.borderless)
            .help("Close Review and return to devices")
            .disabled(!session.canLeave)

            Text(session.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            if let output = session.output {
                if session.hasNewer {
                    Button("Show Latest") {
                        composing = false
                        session.select(nil)
                    }
                    .disabled(!session.canLeave)
                }
                Menu {
                    ForEach(session.revisions.reversed(), id: \.id) { version in
                        Button("Version \(version.sequence) · \(version.width) × \(version.height)") {
                            session.select(version.id == output.revisionId ? nil : version)
                        }
                        .disabled(!session.canLeave)
                    }
                    if session.hasEarlierHistory {
                        Button("Load Earlier History") { session.loadEarlierHistory() }
                    }
                } label: {
                    Text("Version \(session.frame?.revision.sequence ?? 0)")
                        .monospacedDigit()
                }
                .fixedSize()
                .disabled(session.frame == nil)
                .accessibilityLabel("Version History")
            }
            if session.frame != nil {
                Picker("Zoom", selection: $session.zoom) {
                    Text("Fit").tag(1.0)
                    ForEach([2.0, 4.0, 8.0], id: \.self) { value in
                        Text("\(Int(value))×").tag(value)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Zoom")
            }
            if let output = session.output {
                Menu {
                    Button(output.following ? "Stop Following" : "Resume Following") {
                        Task { await session.changeAccess(output.following ? .stop : .follow) }
                    }
                    Section {
                        Button("Remove Access…", role: .destructive) { confirmingRevoke = true }
                    }
                } label: {
                    Label(output.following ? "Following" : "Stopped",
                          systemImage: output.following ? "arrow.triangle.2.circlepath" : "pause.circle")
                }
                .fixedSize()
                .disabled(!session.canLeave)
                .help("Manage updates and access for the local daemon and connected agents")
            }
        }
        .frame(minHeight: WorkbenchMetrics.headerHeight)
    }

    private func canvas(_ frame: PNGReviewSession.Frame) -> some View {
        GeometryReader { geometry in
            let ratio = CGFloat(frame.image.width) / CGFloat(frame.image.height)
            let width = min(geometry.size.width, geometry.size.height * ratio) * session.zoom
            let height = width / ratio
            ScrollView([.horizontal, .vertical]) {
                Image(decorative: frame.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: width, height: height)
                    .accessibilityLabel(session.title)
                    .overlay {
                        ForEach(session.visibleIssues, id: \.id) { issue in
                            if let x = issue.x, let y = issue.y {
                                marker(symbol: "text.bubble.fill", label: issue.note,
                                       at: CGPoint(x: width * x, y: height * y), in: CGSize(width: width, height: height))
                            }
                        }
                        if let pin = session.pin {
                            marker(symbol: "plus.circle.fill", label: "New note",
                                   at: CGPoint(x: width * pin.x, y: height * pin.y), in: CGSize(width: width, height: height))
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard width > 0, height > 0 else { return }
                            session.placePin(CGPoint(x: value.location.x / width, y: value.location.y / height))
                        }
                        .onEnded { _ in
                            if session.pin != nil { composing = true }
                        }, isEnabled: session.output != nil && !session.busy)
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
            }
            .defaultScrollAnchor(.center, for: .alignment)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func marker(symbol: String, label: String, at point: CGPoint, in size: CGSize) -> some View {
        let side = min(WorkbenchMetrics.pinMarkerSize, min(size.width, size.height))
        let bubble = Self.markerCenter(at: point, in: size, side: side)
        return ZStack {
            Path { path in
                path.move(to: point)
                path.addLine(to: bubble)
            }
            .stroke(Color.accentColor, lineWidth: WorkbenchMetrics.borderWidth)
            .allowsHitTesting(false)
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color(nsColor: .textBackgroundColor), Color.accentColor)
                .frame(width: side, height: side)
                .accessibilityLabel(label)
                .help(label)
                .position(bubble)
        }
    }

    static func markerCenter(at point: CGPoint, in size: CGSize, side: CGFloat) -> CGPoint {
        func shift(_ coordinate: CGFloat, _ extent: CGFloat) -> CGFloat {
            let offset = coordinate >= extent - side * 2 ? -side : side
            return min(extent - side / 2, max(side / 2, coordinate + offset))
        }
        return CGPoint(x: shift(point.x, size.width), y: shift(point.y, size.height))
    }

    private var composer: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            if session.hasDraft {
                Button("Cancel") {
                    composing = false
                    session.clearDraft()
                }
                .keyboardShortcut(.cancelAction)
            }
            TextField(session.pin == nil ? "Add a note or click the image to pin it" : "Add a note at this point",
                      text: $session.draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...WorkbenchMetrics.detailLineLimit)
                .focused($composing)
                .onChange(of: composing) { _, active in
                    if active { session.hold() }
                    else if session.canLeave && !session.hasNewer { session.select(nil) }
                }
                .accessibilityLabel("Review Note")
            Button(session.writeProblem == nil ? "Save Note" : "Retry Save") {
                composing = false
                Task { await session.save() }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(session.busy)
        .controlSize(.large)
    }
}

struct PNGReviewSidebar: View {
    let session: PNGReviewSession
    let open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Button(action: open) {
                Label("Open Project or PNG…", systemImage: "folder.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .disabled(!session.canLeave)
            if session.output != nil {
                Text("Version History").font(.headline)
                ScrollView {
                    LazyVStack(spacing: WorkbenchMetrics.spaceXS) {
                        ForEach(session.revisions.reversed(), id: \.id) { version in
                            let selected = session.frame?.revision.id == version.id
                            Button {
                                session.select(session.output?.revisionId == version.id ? nil : version)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                                        Text("Version \(version.sequence)").font(.body.weight(.medium))
                                        Text("\(version.width) × \(version.height) px")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if session.output?.revisionId == version.id {
                                        Text("Latest").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .monospacedDigit()
                                .padding(WorkbenchMetrics.spaceSM)
                                .background(selected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : .clear,
                                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .disabled(!session.canLeave)
                        }
                    }
                }
            } else {
                Text(session.title).font(.headline)
                Spacer()
            }
        }
        .padding(WorkbenchMetrics.spaceLG)
    }
}

struct PNGReviewNotes: View {
    let session: PNGReviewSession

    var body: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Text("Review Notes").font(.headline)
            if session.revoked {
                ContentUnavailableView("Notes Hidden", systemImage: "lock",
                                       description: Text("Access to this review has been removed."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if session.issues.isEmpty {
                ContentUnavailableView(session.output == nil ? "Preview Only" : "No Notes Yet",
                    systemImage: "text.bubble",
                    description: Text(session.output == nil
                        ? "Notes and agent replies require a connected review."
                        : "Click a point on the image or write a note about the whole version."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXL) {
                        ForEach(session.issues.reversed(), id: \.id) { issue in
                            thread(issue)
                        }
                    }
                }
            }
        }
        .padding(WorkbenchMetrics.spaceLG)
    }

    private func thread(_ issue: ReviewIssue) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if let version = session.revisions.first(where: { $0.id == issue.revisionId }) {
                Button("Version \(version.sequence)") {
                    session.zoom = issue.zoom ?? 1
                    session.select(version)
                }
                .buttonStyle(.link)
                .disabled(!session.canLeave)
            }
            Text(issue.note).textSelection(.enabled)
            if let agent = issue.agent, (issue.expiresAt ?? 0) > Date().timeIntervalSince1970 {
                Label("Claimed by \(agent)", systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary).font(.caption)
            }
            ForEach(session.replies.filter { $0.issueId == issue.id }, id: \.sequence) { reply in
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    Text(reply.agent ?? "Agent").font(.caption.weight(.semibold))
                    if reply.op == .deliver {
                        Text("Delivery reported").font(.caption).foregroundStyle(.secondary)
                    }
                    if let note = reply.note { Text(note).textSelection(.enabled) }
                }
                .padding(.leading, WorkbenchMetrics.spaceMD)
            }
        }
    }
}
