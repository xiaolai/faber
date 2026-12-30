import AppKit
import FaberPluginHostUI
import FaberCore
import FaberProtocol
import SwiftUI

struct BrowserParityStageView: View {
    private struct ScrollDraft: Equatable {
        let target: BrowserParityViewModel.ScrollTarget
        let value: Double
    }

    @Bindable var model: BrowserParityViewModel
    let suggestedURL: String?
    @FocusState private var addressFocused: Bool
    @State private var scrollDraft: ScrollDraft?
    @State private var showingBoards = false

    var body: some View {
        workspace
            .onAppear { model.seedAddress(suggestedURL) }
            .task(id: model.isArchived ? nil : model.boardID) {
                guard model.boardID != nil, !model.isArchived else { return }
                await model.monitor()
            }
            .onDisappear { model.deactivate() }
    }

    private var workspace: some View {
        VStack(spacing: WorkbenchMetrics.spaceMD) {
            if model.reviewedNoteID != nil {
                historicalBar
            } else {
                addressBar
                if model.isArchived {
                    archivedBar
                } else {
                    viewingConditions
                }
                if let issue = model.issue ?? model.refreshIssue, !issue.isEmpty {
                    feedback(issue, symbol: "exclamationmark.triangle")
                }
                if let finding = model.evidence?.receipt.findings.first {
                    findingsBanner(finding)
                }
                if model.isPinning {
                    feedback(model.isRefreshing ? "Waiting for the current capture…" : "Click a browser preview to place your note.",
                             symbol: "mappin.and.ellipse")
                }
            }
            ForEach(model.closeFailures.keys.sorted(), id: \.self) { id in
                if let message = model.closeFailures[id] {
                    HStack {
                        feedback("Could not close board \(id). \(message)", symbol: "exclamationmark.triangle")
                        Button("Retry Close") { Task { await model.retryClose(id) } }
                            .disabled(interactionLocked || model.closingBoards.contains(id))
                    }
                }
            }
            if let evidence = model.shownEvidence {
                browserGrid(evidence)
                if model.reviewedNoteID == nil && !model.isArchived {
                    comparisonControls
                }
            } else if model.reviewedNoteID != nil {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    model.isWorking ? "Opening Browsers…" : "Open a Page to Compare",
                    systemImage: "rectangle.split.3x1",
                    description: Text(model.isWorking
                        ? "The daemon is preparing three browser surfaces."
                        : "Enter a development or published URL, or join a board opened by an agent.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.bottom, WorkbenchMetrics.spaceLG)
        .onChange(of: model.scrollTarget) { _, _ in scrollDraft = nil }
        .sheet(isPresented: Binding(
            get: { model.pinDraft != nil },
            set: { if !$0 { model.cancelDraft() } }
        )) {
            pinEditor
                .frame(
                    minWidth: WorkbenchMetrics.pinPopoverWidth,
                    idealWidth: WorkbenchMetrics.pinPopoverWidth,
                    minHeight: WorkbenchMetrics.pinEditorMinHeight,
                    idealHeight: WorkbenchMetrics.pinEditorIdealHeight
                )
                .interactiveDismissDisabled(model.isWorking)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("faber.browser.pin-editor-sheet")
        }
        .task(id: scrollDraft) {
            guard let draft = scrollDraft else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                await model.scroll(to: draft.value, target: draft.target)
                if !Task.isCancelled { scrollDraft = nil }
            } catch {}
        }
    }

    private var addressBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Image(systemName: "globe")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Page URL", text: $model.address, prompt: Text("http://localhost:3000"))
                .focused($addressFocused)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submitAddress() }
                .disabled(interactionLocked)
            Button(addressActionTitle) { submitAddress() }
                .buttonStyle(.borderedProminent)
                .disabled(interactionLocked || model.address.isEmpty)
            if !model.isArchived {
                Button {
                    Task { await model.reload() }
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                        .labelStyle(.iconOnly)
                }
                .help("Reload the page in \(model.isSynced ? "all browsers" : "the focused browser") (⌘R)")
                .accessibilityLabel("Reload Page")
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.boardID == nil || interactionLocked)
            }
            Button {
                showingBoards.toggle()
            } label: {
                Label("Boards", systemImage: "rectangle.stack")
            }
            .help("Browse open and saved browser boards")
            .popover(isPresented: $showingBoards, arrowEdge: .bottom) {
                boardsPopover
                    .frame(width: WorkbenchMetrics.pinPopoverWidth, height: WorkbenchMetrics.pinPopoverHeight)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("faber.browser.boards-popover")
            }
            .disabled(model.isWorking || model.pinDraft != nil)
        }
    }

    private var addressActionTitle: String {
        if model.isArchived { return "Open New Board" }
        return model.boardID == nil ? "Open" : "Go"
    }

    private var interactionLocked: Bool {
        model.isWorking || model.pinDraft != nil || model.reviewedNoteID != nil
    }

    private func submitAddress() {
        addressFocused = false
        Task { await model.submitAddress() }
    }

    private var viewingConditions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                modeSelector
                conditionMenus
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                modeSelector
                conditionMenus
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(interactionLocked)
    }

    private var modeSelector: some View {
        Picker("Comparison Mode", selection: Binding(
            get: { model.mode },
            set: { mode in Task { await model.selectMode(mode) } }
        )) {
            Text("Live Preview").tag(ParityMode.preview)
            Text("Browser Verification").tag(ParityMode.verify)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: WorkbenchMetrics.browserModePickerWidth)
        .help("Compare preview engines or verify in Safari, Chrome and Firefox")
    }

    private var conditionMenus: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Menu {
                ForEach(BrowserViewportPreset.allCases, id: \.self) { preset in
                    Button(preset.title) { Task { await model.selectViewport(preset) } }
                }
            } label: {
                Text("\(model.width) × \(model.height)").monospacedDigit()
            }
            .accessibilityLabel("Viewport, \(model.width) by \(model.height)")
            .help("Choose viewport dimensions in CSS pixels")

            Picker("Appearance", selection: Binding(
                get: { model.theme }, set: { selection in Task { await model.selectTheme(selection) } }
            )) {
                Text("System Appearance").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
            .labelsHidden()
            .help("Set the preferred color scheme for all browsers")

            Picker("Locale", selection: Binding(
                get: { model.locale }, set: { selection in Task { await model.selectLocale(selection) } }
            )) {
                Text("System Locale").tag("system")
                ForEach(Self.locales, id: \.self) { locale in Text(locale).tag(locale) }
                if model.locale != "system", !Self.locales.contains(model.locale) {
                    Text(model.locale).tag(model.locale)
                }
            }
            .labelsHidden()
            .help("Set the locale for all browsers")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private static let locales = ["en-US", "en-GB", "de-DE", "fr-FR", "ja-JP", "zh-CN", "ar-SA"]

    private var boardsPopover: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack {
                Text("Browser Boards").font(.headline)
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await model.listBoards() }
                }
                .labelStyle(.iconOnly)
                .accessibilityLabel("Refresh Browser Boards")
            }
            if let id = model.boardID {
                HStack {
                    ShareLink(item: id) {
                        Label("Share Board ID", systemImage: "square.and.arrow.up")
                    }
                    Spacer()
                    if !model.isArchived {
                        Button("Close Board") {
                            showingBoards = false
                            Task { await model.closeCurrentBoard() }
                        }
                        .help("End these browser sessions for all clients. Pinned evidence stays available.")
                    }
                }
                Text(model.isArchived
                     ? "Agents can use this board ID to inspect saved notes and captures."
                     : "Agents can use this board ID to reload, inspect, and pin notes. Their changes appear here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(id).font(.caption.monospaced()).textSelection(.enabled)
            }
            if model.boards.isEmpty {
                Text("No open or saved boards.")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                        boardGroup("Open", boards: model.boards.filter { !$0.archived })
                        boardGroup("Saved", boards: model.boards.filter(\.archived))
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .task { await model.listBoards() }
    }

    @ViewBuilder
    private func boardGroup(_ title: String, boards: [ParityBoardInfo]) -> some View {
        if !boards.isEmpty {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(boards, id: \.id) { board in
                Button {
                    showingBoards = false
                    Task { await model.join(board.id) }
                } label: {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(board.url).lineLimit(1).truncationMode(.middle)
                        Text(board.mode == .preview ? "Live Preview" : "Browser Verification")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(board.id == model.boardID)
            }
        }
    }

    private var archivedBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Label("Saved Board", systemImage: "archivebox")
                    .fontWeight(.semibold)
                if let receipt = model.evidence?.receipt {
                    evidenceSettings(receipt)
                }
            }
            Spacer()
            if let notes = model.evidence?.receipt.notes, !notes.isEmpty {
                Menu("Pinned Notes (\(notes.count))") {
                    ForEach(notes.reversed(), id: \.id) { note in
                        Button {
                            Task { await model.review(note) }
                        } label: {
                            Text("\(note.browser.title(in: note.mode)) · \(note.note)")
                                .lineLimit(1)
                        }
                    }
                }
                .fixedSize()
                .disabled(interactionLocked)
            }
        }
        .font(.caption)
    }

    private func browserGrid(_ evidence: BrowserParityViewModel.Evidence) -> some View {
        let candidates = model.isEnlarged ? [model.focusedBrowser] : ParityBrowser.allCases
        return GeometryReader { geometry in
            let minWidth = model.isEnlarged ? 0 : WorkbenchMetrics.browserColumnMinWidth
            let count = CGFloat(candidates.count)
            let spacing = WorkbenchMetrics.spaceSM
            let width = max(minWidth, (geometry.size.width - spacing * (count - 1)) / count)
            let content = HStack(spacing: spacing) {
                ForEach(candidates, id: \.self) { browser in
                    browserCard(browser, evidence: evidence)
                        .frame(width: width, height: geometry.size.height)
                }
            }
            if width * count + spacing * (count - 1) > geometry.size.width {
                ScrollView(.horizontal) { content }
            } else {
                content
            }
        }
        .frame(minHeight: WorkbenchMetrics.browserViewportMinHeight)
    }

    private func browserCard(_ browser: ParityBrowser, evidence: BrowserParityViewModel.Evidence) -> some View {
        let column = evidence.receipt.columns.first { $0.browser == browser }
        let title = browser.title(in: evidence.receipt.mode)
        let isFocused = model.focusedBrowser == browser
        let outline = RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        return VStack(spacing: .zero) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Button {
                    model.focus(browser)
                } label: {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                        if let version = column?.version {
                            Text(version).font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isFocused ? .isSelected : [])
                .help("Focus \(title)")
                Spacer(minLength: 0)
                if model.reviewedNoteID == nil, !model.isArchived,
                   let column, !links(in: column, receipt: evidence.receipt).isEmpty {
                    linksMenu(column, receipt: evidence.receipt)
                }
                Button {
                    model.focus(browser)
                    model.isEnlarged.toggle()
                } label: {
                    Label(
                        model.isEnlarged ? "Show All Browsers" : "Enlarge \(title)",
                        systemImage: model.isEnlarged ? "rectangle.split.3x1" : "arrow.up.left.and.arrow.down.right"
                    )
                    .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .help(model.isEnlarged ? "Show All Browsers" : "Enlarge \(title)")
            }
            .padding(WorkbenchMetrics.spaceSM)
            .background(isFocused ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : .clear)

            if let image = evidence.frames[browser] {
                BrowserParityFrameView(
                    image: image,
                    title: title,
                    markers: Self.markers(for: browser, in: evidence.receipt, draft: model.pinDraft),
                    onTap: { x, y in
                        guard !interactionLocked else { return }
                        if model.isPinning { model.startPin(browser: browser, x: x, y: y) }
                        else if !model.isArchived, let column { openLink(atX: x, y: y, in: column, receipt: evidence.receipt) }
                        else { model.focus(browser) }
                    }
                )
                .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity))
                .accessibilityActions {
                    if model.canPin && !interactionLocked {
                        Button("Pin a note to \(title)") {
                            model.startPin(browser: browser, x: 0.5, y: 0.5)
                        }
                    }
                }
            } else {
                VStack(spacing: WorkbenchMetrics.spaceSM) {
                    Image(systemName: "exclamationmark.rectangle").foregroundStyle(.secondary)
                    Text(column?.problem ?? (model.isArchived || model.reviewedNoteID != nil
                        ? "No saved capture for \(title)." : "No capture available. Reload to try again."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                .padding(WorkbenchMetrics.spaceMD)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if let column {
                browserFooter(column)
            }
        }
        .background(Color(nsColor: .textBackgroundColor), in: outline)
        .clipShape(outline)
        .overlay {
            outline.strokeBorder(
                isFocused ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color(nsColor: .separatorColor),
                lineWidth: WorkbenchMetrics.borderWidth
            )
            .allowsHitTesting(false)
        }
    }

    private func browserFooter(_ column: ParityColumn) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Text(column.url).font(.caption)
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .help(column.url)
                if let warning = column.warnings.first {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                        .lineLimit(WorkbenchMetrics.compactLineLimit)
                        .help(column.warnings.joined(separator: "\n"))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(WorkbenchMetrics.spaceSM)
    }

    private func links(in column: ParityColumn, receipt: ParityReceipt) -> [ParityElement] {
        HostPolicy.links(column.elements, width: receipt.width, height: receipt.height).visible
    }

    private func linksMenu(_ column: ParityColumn, receipt: ParityReceipt) -> some View {
        Menu {
            ForEach(links(in: column, receipt: receipt), id: \.key) { element in
                if let href = element.href, let url = model.linkURL(href, in: column) {
                    Button(element.text.isEmpty ? url : element.text) {
                        Task { await model.navigate(to: url, from: column.browser) }
                    }
                }
            }
        } label: {
            Label("Page Links", systemImage: "link")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Open a visible link in \(column.title)")
        .disabled(interactionLocked || model.isPinning)
    }

    private func openLink(atX x: Double, y: Double, in column: ParityColumn, receipt: ParityReceipt) {
        let link = HostPolicy.links(column.elements, width: receipt.width, height: receipt.height, x: x, y: y).selected
        if let href = link?.href, let url = model.linkURL(href, in: column) {
            Task { await model.navigate(to: url, from: column.browser) }
        } else {
            model.focus(column.browser)
        }
    }

    static func markers(
        for browser: ParityBrowser, in receipt: ParityReceipt, draft: BrowserParityViewModel.PinDraft?
    ) -> [CGPoint] {
        BrowserParityViewModel.markers(for: browser, in: receipt, draft: draft)
    }

    private var comparisonControls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                followControls
                scrollControl
                Spacer(minLength: 0)
                pinControl
            }
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
                HStack {
                    followControls
                    Spacer()
                    pinControl
                }
                scrollControl
            }
        }
    }

    private var pinEditor: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Text("Pin a Browser Note").font(.headline)
            if let draft = model.pinDraft {
                Text(draft.browser.title(in: model.mode))
                    .foregroundStyle(.secondary)
            }
            TextEditor(text: $model.noteText)
                .font(.body)
                .frame(height: WorkbenchMetrics.browserNoteEditorHeight)
                .border(Color(nsColor: .separatorColor))
                .accessibilityLabel("Browser Note")
            if model.draftUnavailable {
                feedback("This board is closed. Copy your note before closing the editor.",
                         symbol: "exclamationmark.triangle")
            } else if let issue = model.issue {
                feedback(issue, symbol: "exclamationmark.triangle")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.cancelDraft() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isWorking)
                Button("Pin Note") {
                    Task { await model.sendNote() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(model.isWorking || model.draftUnavailable
                          || model.noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(WorkbenchMetrics.spaceXL)
    }

    private var followControls: some View {
        HStack(spacing: WorkbenchMetrics.spaceMD) {
            Toggle("Sync", isOn: $model.isSynced)
                .help("Navigate, reload, and scroll all browsers together")
            Toggle("Live", isOn: $model.isLive)
                .help("Follow changes from your development server. Use Reload for static pages.")
        }
        .toggleStyle(.switch)
        .disabled(interactionLocked)
    }

    private var scrollControl: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            Text(model.isSynced ? "Scroll" : "Scroll \(model.focusedBrowser.title(in: model.mode))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Slider(
                value: Binding(
                    get: { scrollDraft?.value ?? model.focusedScroll },
                    set: { value in
                        guard let target = model.scrollTarget else { return }
                        scrollDraft = ScrollDraft(target: target, value: value)
                    }
                ),
                in: 0...1
            )
            .labelsHidden()
            .frame(width: WorkbenchMetrics.browserScrollSliderWidth)
            .accessibilityLabel(model.isSynced ? "Scroll All Browsers" : "Scroll \(model.focusedBrowser.title(in: model.mode))")
            .accessibilityValue((scrollDraft?.value ?? model.focusedScroll).formatted(.percent.precision(.fractionLength(0))))
        }
        .disabled(interactionLocked || model.isPinning)
    }

    private var pinControl: some View {
        Toggle(isOn: $model.isPinning) {
            Label("Pin Note", systemImage: "mappin.and.ellipse")
        }
        .toggleStyle(.button)
        .disabled(!model.canPin || interactionLocked)
        .help("Pin a note to a point on the current capture")
    }

    private var historicalBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceSM) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Label(
                    model.historicalEvidence == nil ? "Loading pinned evidence…" : "Pinned Evidence",
                    systemImage: "clock.arrow.circlepath"
                )
                if let receipt = model.historicalEvidence?.receipt {
                    evidenceSettings(receipt)
                }
            }
            Spacer()
            Button(model.isArchived ? "Back to Saved Board" : "Back to Browsers") { model.stopReviewing() }
        }
        .font(.caption)
    }

    private func evidenceSettings(_ receipt: ParityReceipt) -> some View {
        Text("\(receipt.width) × \(receipt.height) · \(receipt.theme.capitalized) · \(receipt.locale == "system" ? "System Locale" : receipt.locale)")
            .monospacedDigit()
            .foregroundStyle(.secondary)
    }

    private func findingsBanner(_ first: String) -> some View {
        HStack(alignment: .top) {
            feedback(first, symbol: "exclamationmark.magnifyingglass")
            if let findings = model.evidence?.receipt.findings, findings.count > 1 {
                Menu("Findings (\(findings.count))") {
                    ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(finding, forType: .string)
                        } label: {
                            Text(finding)
                        }
                        .help("Copy finding to clipboard")
                    }
                }
                .fixedSize()
            }
        }
    }

    private func feedback(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BrowserParityFrameView: View {
    let image: CGImage
    let title: String
    let markers: [CGPoint]
    let onTap: (Double, Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / CGFloat(image.width), geometry.size.height / CGFloat(image.height))
            let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
                .overlay(alignment: .topLeading) {
                    ForEach(Array(markers.enumerated()), id: \.offset) { _, point in
                        Image(systemName: "mappin.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .font(.title3)
                            .position(x: point.x * size.width, y: point.y * size.height)
                    }
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard size.width > 0, size.height > 0 else { return }
                    onTap(min(max(tap.location.x / size.width, 0), 1), min(max(tap.location.y / size.height, 0), 1))
                })
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(title) page capture")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
