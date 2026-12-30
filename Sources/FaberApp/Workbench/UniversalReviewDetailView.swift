import FaberPluginHostUI
import FaberProtocol
import SwiftUI
import UniformTypeIdentifiers

/// Pure declarative SwiftUI renderer for live `review-view.v1` Universal Artifact Reviewer packets
/// backed by `review.v2` RPCs. Zero hardcoded fixtures, zero direct engine imports.
struct UniversalReviewView: View {
    static let heroFirstSurfaces: Set<String> = [
        "image", "icon-layers", "score-staves", "timeline-lanes", "waveform",
    ]

    static func isHeroFirstSurface(_ surface: String?) -> Bool {
        guard let surface else { return false }
        return heroFirstSurfaces.contains(surface)
    }

    /// Priority ordering for the Founder 1-Page Control Surface (`#377 §2.5`):
    /// visual surfaces keep the hero artifact first; non-visual/document surfaces surface
    /// findings, inspector summary, blade actions, and anchored notes above raw `view.items`.
    static func sectionOrder(for surface: String?) -> [UniversalReviewSection] {
        if isHeroFirstSurface(surface) {
            return [
                .packetHeader,
                .metricsStrip,
                .surfaceHero,
                .inspectorSummary,
                .bladeActions,
                .checkFindings,
                .anchoredNotes,
            ]
        }
        return [
            .packetHeader,
            .metricsStrip,
            .checkFindings,
            .inspectorSummary,
            .bladeActions,
            .anchoredNotes,
            .surfaceItems,
        ]
    }

    @Environment(\.displayScale) private var displayScale
    @Bindable var model: UniversalReviewModel
    var showsPacketPicker: Bool = true

    init(model: UniversalReviewModel, showsPacketPicker: Bool = true) {
        self.model = model
        self.showsPacketPicker = showsPacketPicker
    }

    init(
        transport: any FaberReviewV2Transport,
        projectRootURL: URL? = nil,
        fallbackProvider: (any FaberReviewFallbackProviding)? = nil,
        errorMirror: (any FaberGUIErrorMirroring)? = nil,
        showsPacketPicker: Bool = true
    ) {
        self.model = UniversalReviewModel(
            transport: transport,
            projectRootURL: projectRootURL,
            errorStateStore: errorMirror,
            fallbackProvider: fallbackProvider
        )
        self.showsPacketPicker = showsPacketPicker
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: WorkbenchMetrics.hairlineWidth)
            if model.packets.isEmpty {
                emptyStateView
            } else {
                if showsPacketPicker {
                    packetPickerBar
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(height: WorkbenchMetrics.hairlineWidth)
                }
                ScrollView(.vertical) {
                    if let packet = model.activePacket {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
                            ForEach(Self.sectionOrder(for: model.activeView?.surface), id: \.self) { section in
                                sectionView(section, packet: packet)
                            }
                            if !model.decisions.isEmpty || !model.patches.isEmpty || !model.scars.isEmpty {
                                historySection
                            }
                            if let chip = model.lastChipJSON {
                                mochieChipCard(chip)
                            }
                            if let banner = model.statusBanner {
                                statusBannerView(banner, isError: model.statusIsError)
                            }
                        }
                        .padding(WorkbenchMetrics.spaceXL)
                    }
                }
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: WorkbenchMetrics.hairlineWidth)
                if let packet = model.activePacket {
                    actionDock(packet)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            await model.refreshAll()
        }
        .background {
            ZStack {
                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .fileImporter(
                        isPresented: $model.isShowingImporter,
                        allowedContentTypes: [.item, .folder],
                        allowsMultipleSelection: false
                    ) { result in
                        switch result {
                        case .success(let urls):
                            if let url = urls.first {
                                Task { await model.openArtifact(at: url) }
                            }
                        case .failure(let error):
                            model.handleImporterFailure(error)
                        }
                    }

                Color.clear
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .sheet(item: $model.activeSheet) { sheet in
                        Group {
                            switch sheet {
                            case .patchPreview:
                                patchPreviewSheet
                            case .scarPromotion:
                                scarPromotionSheet
                            }
                        }
                        .frame(
                            minWidth: WorkbenchMetrics.universalSheetMinWidth,
                            idealWidth: WorkbenchMetrics.universalSheetIdealWidth,
                            minHeight: WorkbenchMetrics.universalSheetMinHeight,
                            idealHeight: WorkbenchMetrics.universalSheetIdealHeight
                        )
                    }
            }
        }
        .alert(
            "Confirm Destructive Action",
            isPresented: $model.showDestructiveConfirmAlert,
            presenting: model.pendingDestructiveAction
        ) { action in
            Button("Cancel", role: .cancel) {
                model.cancelDestructiveAction()
            }
            Button("Continue to Dry-Run Preview", role: .destructive) {
                Task { await model.confirmDestructiveAction() }
            }
        } message: { action in
            Text(action.description ?? "'\(action.label)' is marked destructive. A dry-run preview will be shown before any CAS commit.")
        }
    }

    // MARK: - Top Header Bar

    var headerBar: some View {
        HStack(spacing: WorkbenchMetrics.spaceMD) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Circle()
                    .fill(model.engineSource.dotColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text(model.engineSource.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Text("\(model.blades.count) \(model.blades.count == 1 ? "blade" : "blades")")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            Text("\(model.packets.count) \(model.packets.count == 1 ? "artifact" : "artifacts")")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
            Button {
                Task { await model.refreshAll(probeDaemon: true) }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(model.isLoading)
            .keyboardShortcut("r", modifiers: [.command])

            Button {
                model.isShowingImporter = true
            } label: {
                Label("Open / Inspect Artifact…", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
    }

    // MARK: - Empty State

    var emptyStateView: some View {
        VStack(spacing: WorkbenchMetrics.spaceLG) {
            Spacer(minLength: 0)
            ContentUnavailableView {
                Label("No Review Artifacts", systemImage: "doc.viewfinder")
            } description: {
                if let err = model.lastError {
                    Text(err)
                } else {
                    Text("Open a local document, diff, icon bundle, PNG, score, timeline, or audio file to inspect it with live Review v2 blades.")
                }
            } actions: {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    Button {
                        model.isShowingImporter = true
                    } label: {
                        Label("Open / Inspect Artifact…", systemImage: "doc.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)

                    Button("Refresh") {
                        Task { await model.refreshAll(probeDaemon: true) }
                    }
                    .buttonStyle(.bordered)
                }
            }
            if !model.blades.isEmpty {
                registeredBladesGrid
                    .padding(.horizontal, WorkbenchMetrics.spaceXXL)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var registeredBladesGrid: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("Registered Blades")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if let notice = model.daemonBladesFallbackNotice {
                    Label(notice, systemImage: "info.circle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: WorkbenchMetrics.reviewCellMinWidth), spacing: WorkbenchMetrics.spaceSM)],
                spacing: WorkbenchMetrics.spaceSM
            ) {
                ForEach(model.blades) { blade in
                    HStack(spacing: WorkbenchMetrics.spaceSM) {
                        Image(systemName: model.symbolName(for: blade.id))
                            .font(.callout)
                            .foregroundStyle(Color.accentColor)
                            .frame(width: WorkbenchMetrics.targetIconWidth)
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                            Text(blade.displayName)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(bladeMetadataLine(blade))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(WorkbenchMetrics.spaceSM)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
                    }
                }
            }
        }
    }

    func bladeMetadataLine(_ blade: BladeManifestV1) -> String {
        let tier = blade.uiTier?.rawValue ?? "tier0_ir"
        return "\(blade.version) · \(tier)"
    }

    // MARK: - Live Packet Picker

    var packetPickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                ForEach(model.packets, id: \.packetId) { packet in
                    let isSelected = model.activePacket?.packetId == packet.packetId
                    Button {
                        Task { await model.selectPacket(packet) }
                    } label: {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Image(systemName: model.symbolName(for: packet.bladeId))
                                .font(.caption)
                            Text(packet.sourceTitle ?? model.bladeDisplayName(for: packet.bladeId))
                                .font(.callout.weight(isSelected ? .semibold : .regular))
                                .lineLimit(1)
                            statusDot(model.checkStatus(for: packet))
                        }
                        .padding(.horizontal, WorkbenchMetrics.spaceMD)
                        .padding(.vertical, WorkbenchMetrics.spaceSMTight)
                        .background(
                            isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: Capsule()
                        )
                        .overlay {
                            Capsule()
                                .strokeBorder(
                                    isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                                    lineWidth: WorkbenchMetrics.borderWidth
                                )
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Inspect \(packet.sourceTitle ?? packet.packetId)")
                }
            }
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
        }
    }

    // MARK: - Header & Metrics

    func packetHeader(_ packet: ReviewPacketV2) -> some View {
        HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
            Image(systemName: model.symbolName(for: packet.bladeId, surface: model.activeView?.surface))
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: WorkbenchMetrics.stageHUDHeight, height: WorkbenchMetrics.stageHUDHeight)
                .background(
                    Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                )
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text(model.activeView?.title ?? packet.sourceTitle ?? model.bladeDisplayName(for: packet.bladeId))
                    .font(.title3.weight(.semibold))
                Text(model.activeView?.subtitle ?? "\(model.bladeDisplayName(for: packet.bladeId)) · \(packet.sourceRef.mediaType)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Packet \(packet.packetId) · Rev \(packet.revisionId) · Round \(packet.round)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Button {
                Task { await model.openTrace(for: packet) }
            } label: {
                Label("Trace", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Inspect 1-Operation-ID trace timeline")
            .popover(isPresented: $model.showTracePopover, arrowEdge: .bottom) {
                tracePopoverView
                    .frame(
                        width: WorkbenchMetrics.tracePopoverWidth,
                        height: WorkbenchMetrics.tracePopoverHeight
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("faber.review.trace-popover")
            }
            statusBadge(model.checkStatus(for: packet))
        }
    }

    @ViewBuilder
    func sectionView(_ section: UniversalReviewSection, packet: ReviewPacketV2) -> some View {
        switch section {
        case .packetHeader:
            packetHeader(packet)
        case .metricsStrip:
            metricsStrip(packet)
        case .surfaceHero:
            if let view = model.activeView {
                surfaceRenderer(view, packet: packet)
            } else {
                missingViewNotice(packet)
            }
        case .checkFindings:
            findingsSection(packet)
        case .inspectorSummary:
            if let schema = model.bladeManifest(for: packet.bladeId)?.inspectorSchema,
               !schema.sections.isEmpty {
                declarativeInspectorSection(schema, packet: packet)
            }
        case .bladeActions:
            if let actions = model.bladeManifest(for: packet.bladeId)?.actions,
               !actions.isEmpty {
                declarativeActionsBar(actions)
            }
        case .anchoredNotes:
            overlaysAndAnchorsSection(packet)
        case .surfaceItems:
            if let view = model.activeView {
                collapsibleSurfaceItems(view, packet: packet)
            } else {
                missingViewNotice(packet)
            }
        }
    }

    @ViewBuilder
    func collapsibleSurfaceItems(_ view: ReviewViewIR, packet: ReviewPacketV2) -> some View {
        if view.items.isEmpty {
            surfaceRenderer(view, packet: packet)
        } else {
            DisclosureGroup(isExpanded: $model.isRawItemsExpanded) {
                surfaceRenderer(view, packet: packet)
                    .padding(.top, WorkbenchMetrics.spaceSM)
            } label: {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Text("Raw View Items")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Text("\(view.items.count)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity), in: Capsule())
                }
            }
            .padding(WorkbenchMetrics.spaceMD)
            .background(
                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
            )
            .overlay {
                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
            }
        }
    }


    func traceStageCount(_ label: String, count: Int) -> some View {
        HStack(spacing: WorkbenchMetrics.spaceXXS) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceSMTight)
        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
        .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity), in: Capsule())
    }

    func traceStageSymbol(_ stage: String) -> String {
        switch stage {
        case "packet": return "shippingbox"
        case "revision": return "clock.arrow.circlepath"
        case "check": return "checkmark.shield"
        case "finding": return "exclamationmark.triangle"
        case "anchor": return "pin"
        case "patch": return "square.and.pencil"
        case "decision": return "hand.thumbsup"
        case "scar": return "shield.lefthalf.filled.badge.checkmark"
        default: return "circle"
        }
    }

    func traceStageColor(_ stage: String, status: String?) -> Color {
        if let status {
            let upper = status.uppercased()
            if upper == "FAIL" || upper == "BLOCKING" || upper == "REJECTED" { return .red }
            if upper == "PASS" || upper == "APPROVE" || upper == "COMMITTED" || upper == "PROMOTED" { return .green }
            if upper == "SKIPPED" || upper == "ADVISORY" || upper == "REQUESTCHANGES" { return .orange }
        }
        switch stage {
        case "packet", "revision": return .accentColor
        default: return .secondary
        }
    }

    static let metricCardMinWidth: CGFloat = 120
    static let metricValueMinScaleFactor: CGFloat = 0.85

    func metricsStrip(_ packet: ReviewPacketV2) -> some View {
        let metrics: [ReviewViewMetric] = {
            if let rendered = model.activeView?.metrics, !rendered.isEmpty {
                return rendered
            }
            return [
                ReviewViewMetric(id: "bytes", label: "Size", value: ByteCountFormatter.string(fromByteCount: Int64(packet.sourceRef.bytes), countStyle: .file), status: "info"),
                ReviewViewMetric(id: "anchors", label: "Anchors", value: "\(model.anchors.count)", status: "info"),
                ReviewViewMetric(id: "check", label: "Status", value: model.checkStatus(for: packet).rawValue, status: model.checkStatus(for: packet) == .pass ? "pass" : (model.checkStatus(for: packet) == .fail ? "fail" : "skipped")),
            ]
        }()

        return LazyVGrid(
            columns: [GridItem(.adaptive(minimum: Self.metricCardMinWidth), spacing: WorkbenchMetrics.spaceMD)],
            alignment: .leading,
            spacing: WorkbenchMetrics.spaceMD
        ) {
            ForEach(metrics) { metric in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(metric.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(metric.value)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(colorForMetric(metric.status))
                            .lineLimit(1)
                            .minimumScaleFactor(Self.metricValueMinScaleFactor)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceSM)
                .background(
                    Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
                }
            }
        }
    }

    // MARK: - Live Surface Renderers (`review-view.v1`)

    func missingViewNotice(_ packet: ReviewPacketV2) -> some View {
        ContentUnavailableView(
            "Blade Render Unavailable",
            systemImage: model.symbolName(for: packet.bladeId),
            description: Text("Source blob \(packet.sourceRef.digest.prefix(WorkbenchMetrics.shaPrefixLength))… is recorded in the ledger, but the blade did not return view items.")
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, WorkbenchMetrics.spaceLG)
    }

    @ViewBuilder
    func surfaceRenderer(_ view: ReviewViewIR, packet: ReviewPacketV2) -> some View {
        if view.surface == "image" {
            imageSurface(view, packet: packet)
        } else if view.items.isEmpty {
            ContentUnavailableView(
                view.title,
                systemImage: model.symbolName(for: view.bladeId, surface: view.surface),
                description: Text(view.subtitle ?? "No structured items reported by \(model.bladeDisplayName(for: view.bladeId)).")
            )
            .frame(maxWidth: .infinity)
            .padding(.vertical, WorkbenchMetrics.spaceMD)
        } else {
            switch view.surface {
            case "document":
                documentSurface(view.items)
            case "diff-hunks":
                diffHunksSurface(view.items)
            case "icon-layers":
                iconLayersSurface(view.items)
            case "score-staves":
                timelineSurface(view.items, label: "Rational Playhead")
            case "timeline-lanes":
                timelineSurface(view.items, label: "Timecode Scrubber")
            case "waveform":
                waveformSurface(view)
            default:
                genericItemsSurface(view.items)
            }
        }
    }

    func imageSurface(_ view: ReviewViewIR, packet: ReviewPacketV2) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("CAS Image Preview")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if let digest = UniversalReviewModel.imageDigest(for: view, packet: packet) {
                    Text(String(digest.prefix(WorkbenchMetrics.shaPrefixLength)))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
                Spacer(minLength: 0)
                Toggle("1:1 Pixels", isOn: $model.imageActualSize)
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Group {
                switch model.imageState {
                case .idle, .loading:
                    ProgressView("Loading verified image blob…")
                        .frame(maxWidth: .infinity, minHeight: WorkbenchMetrics.focusStageMinHeight)
                case .unavailable(_, let reason):
                    ContentUnavailableView(
                        "Image Blob Unavailable",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text(reason)
                    )
                    .frame(maxWidth: .infinity, minHeight: WorkbenchMetrics.reviewCellPreviewHeight)
                case .loaded(let loadedDigest, let width, let height, _):
                    let activeDigest = UniversalReviewModel.imageDigest(for: view, packet: packet)
                    if loadedDigest == activeDigest,
                       let cgImage = model.cachedImage(forDigest: loadedDigest) {
                        let imageCanvas = ZStack(alignment: .topLeading) {
                            Image(decorative: cgImage, scale: model.imageActualSize ? max(displayScale, 1.0) : 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            GeometryReader { proxy in
                                let fitted = UniversalReviewModel.fittedImageRect(
                                    imageSize: CGSize(width: width, height: height),
                                    in: proxy.size
                                )
                                ForEach(view.overlays) { overlay in
                                    if let rect = UniversalReviewModel.parseNormalizedRect(fromAnchor: overlay.anchor),
                                       fitted.width > 0, fitted.height > 0 {
                                        let mapped = UniversalReviewModel.overlayFrame(normalizedRect: rect, fittedRect: fitted)
                                        let isSelected = model.selectedAnchor == overlay.anchor
                                        let color: Color = overlay.severity == "blocking" ? .red : .accentColor
                                        Button {
                                            model.selectedAnchor = overlay.anchor
                                        } label: {
                                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                                                .fill(color.opacity(isSelected ? WorkbenchMetrics.overlayHitOpacity : WorkbenchMetrics.cardFillOpacity))
                                                .overlay {
                                                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                                                        .strokeBorder(color, lineWidth: isSelected ? WorkbenchMetrics.highlightStrokeWidth : WorkbenchMetrics.borderWidth)
                                                }
                                        }
                                        .buttonStyle(.plain)
                                        .help("\(overlay.label) (\(overlay.anchor))")
                                        .frame(width: mapped.width, height: mapped.height)
                                        .position(x: mapped.midX, y: mapped.midY)
                                    }
                                }
                            }
                        }
                        if model.imageActualSize {
                            let pointSize = UniversalReviewModel.actualPixelPointSize(
                                pixelWidth: width,
                                pixelHeight: height,
                                displayScale: displayScale
                            )
                            ScrollView([.horizontal, .vertical]) {
                                imageCanvas
                                    .frame(width: pointSize.width, height: pointSize.height)
                            }
                            .frame(maxWidth: .infinity, minHeight: WorkbenchMetrics.focusStageMinHeight)
                        } else {
                            imageCanvas
                                .frame(maxWidth: .infinity, maxHeight: WorkbenchMetrics.focusStageMinHeight)
                        }
                    } else {
                        ContentUnavailableView(
                            "Image Decode Failed",
                            systemImage: "exclamationmark.triangle",
                            description: Text("Verified CAS bytes could not be decoded into a CGImage.")
                        )
                        .frame(maxWidth: .infinity, minHeight: WorkbenchMetrics.reviewCellPreviewHeight)
                    }
                }
            }
            .padding(WorkbenchMetrics.spaceSM)
            .background(
                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
            )
            .overlay {
                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                    .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
            }
        }
        .task(id: "\(packet.packetId)-\(UniversalReviewModel.imageDigest(for: view, packet: packet) ?? "")") {
            await model.loadActiveImageIfNeeded()
        }
    }

    // MARK: - Declarative Inspector Schema (All 8 Field Kinds)

    func declarativeInspectorSection(_ schema: BladeInspectorSchema, packet: ReviewPacketV2) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text(schema.title ?? "Inspector")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if !model.stagedPatchParams.isEmpty {
                    Text("\(model.stagedPatchParams.count) staged")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                    Spacer(minLength: 0)
                    Button("Clear Staged") {
                        model.clearStagedPatchParams()
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                }
            }
            ForEach(schema.sections) { section in
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    Text(section.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    ForEach(section.fields, id: \.key) { field in
                        inspectorFieldRow(field, packet: packet)
                    }
                }
                .padding(WorkbenchMetrics.spaceMD)
                .background(
                    Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
                }
            }
        }
    }

    @ViewBuilder
    func inspectorFieldRow(_ field: BladeInspectorField, packet: ReviewPacketV2) -> some View {
        let value = model.resolvedInspectorValue(for: field, packet: packet)
        let isEditable = (field.readOnly == false)
        if let diagnostic = model.inspectorFieldDiagnostic(for: field) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(field.label)
                    .font(.caption.weight(.medium))
                Spacer(minLength: 0)
                Text(diagnostic)
                    .font(.caption.monospaced())
                    .foregroundStyle(.orange)
            }
            .padding(.vertical, WorkbenchMetrics.spaceXXS)
        } else {
            HStack(spacing: WorkbenchMetrics.spaceMD) {
                Text(field.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: WorkbenchMetrics.universalClipMinWidth, alignment: .leading)
                Spacer(minLength: 0)
                switch field.kind {
                case "text":
                    if isEditable {
                        TextField(
                            field.label,
                            text: Binding(
                                get: { UniversalReviewModel.jsonString(value) ?? "" },
                                set: { _ = model.stageInspectorValue(.string($0), for: field) }
                            )
                        )
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(maxWidth: WorkbenchMetrics.compareColumnMinWidth)
                    } else {
                        Text(UniversalReviewModel.jsonString(value) ?? "—")
                            .font(.caption)
                            .textSelection(.enabled)
                    }
                case "number":
                    let current = UniversalReviewModel.jsonDouble(value)
                    if isEditable, let range = UniversalReviewModel.safeSliderRange(min: field.min, max: field.max, current: current) {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Slider(
                                value: Binding(
                                    get: { min(max(current ?? range.lowerBound, range.lowerBound), range.upperBound) },
                                    set: { _ = model.stageInspectorValue(.number($0), for: field) }
                                ),
                                in: range
                            )
                            .frame(maxWidth: WorkbenchMetrics.diffSliderWidth)
                            Text(Self.formatNumber(current, unit: field.unit))
                                .font(.caption.monospacedDigit())
                        }
                    } else {
                        Text(Self.formatNumber(current, unit: field.unit))
                            .font(.caption.monospacedDigit())
                    }
                case "boolean":
                    let boolVal = UniversalReviewModel.jsonBool(value) ?? false
                    if isEditable {
                        Toggle(
                            field.label,
                            isOn: Binding(
                                get: { boolVal },
                                set: { _ = model.stageInspectorValue(.bool($0), for: field) }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    } else {
                        Text(boolVal ? "true" : "false")
                            .font(.caption.monospaced())
                            .foregroundStyle(boolVal ? .green : .secondary)
                    }
                case "enum":
                    let options = field.options ?? []
                    let current = UniversalReviewModel.jsonString(value) ?? options.first ?? ""
                    if isEditable && !options.isEmpty {
                        Picker(
                            field.label,
                            selection: Binding(
                                get: { current },
                                set: { _ = model.stageInspectorValue(.string($0), for: field) }
                            )
                        ) {
                            ForEach(options, id: \.self) { opt in
                                Text(opt).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                    } else {
                        Text(current.isEmpty ? "—" : current)
                            .font(.caption.monospaced())
                            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                            .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity), in: Capsule())
                    }
                case "color":
                    let rawColor = UniversalReviewModel.jsonString(value) ?? ""
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                            .fill(Self.parseColorSwatch(rawColor) ?? Color.secondary.opacity(WorkbenchMetrics.cardFillOpacity))
                            .frame(width: WorkbenchMetrics.targetIconWidth, height: WorkbenchMetrics.targetIconWidth)
                            .overlay {
                                RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                                    .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.hairlineWidth)
                            }
                        if isEditable {
                            TextField(
                                "srgb:… or #RRGGBB",
                                text: Binding(
                                    get: { rawColor },
                                    set: { _ = model.stageInspectorValue(.string($0), for: field) }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .frame(maxWidth: WorkbenchMetrics.compareDevicePickerWidth)
                        } else {
                            Text(rawColor.isEmpty ? "—" : rawColor)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                case "badge":
                    let text = UniversalReviewModel.jsonString(value) ?? "—"
                    let color = Self.badgeColor(for: text)
                    Text(text)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(color.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                case "anchor":
                    let anc = UniversalReviewModel.jsonString(value) ?? ""
                    if anc.isEmpty {
                        Text("—")
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                    } else {
                        Button {
                            model.selectedAnchor = anc
                            model.emitChip(anchor: anc, excerpt: field.label, note: nil)
                        } label: {
                            Label(anc, systemImage: "pin")
                                .font(.caption2.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                case "path":
                    Text(UniversalReviewModel.jsonString(value) ?? "—")
                        .font(.caption2.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                default:
                    Text("Unsupported field kind: \(field.kind)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                }
            }
            .padding(.vertical, WorkbenchMetrics.spaceXXS)
        }
    }

    // MARK: - Declarative Actions Bar

    func declarativeActionsBar(_ actions: [BladeActionDescriptor]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            Text("Blade Actions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: WorkbenchMetrics.spaceSM) {
                    ForEach(actions) { action in
                        let dryRun = action.dryRunDefault ?? true
                        Button(role: action.destructive == true ? .destructive : nil) {
                            Task { await model.triggerAction(action) }
                        } label: {
                            HStack(spacing: WorkbenchMetrics.spaceXS) {
                                Text(action.label)
                                if action.hook == "edit" && dryRun {
                                    Text("Dry-Run")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(action.description ?? "\(action.hook) action")
                    }
                }
            }
        }
    }

    // MARK: - Structured Findings Panel (`checkReceipt.findings[]`)

    func findingsSection(_ packet: ReviewPacketV2) -> some View {
        let all = model.allFindings(for: packet)
        let filtered = model.filteredFindings(for: packet)
        let shown = model.visibleFindings(for: packet)
        let headerCount: String = {
            if filtered.count == all.count {
                return shown.count < filtered.count ? "\(shown.count) of \(all.count)" : "\(all.count)/\(all.count)"
            }
            return shown.count < filtered.count ? "\(shown.count) of \(filtered.count) (\(all.count) total)" : "\(filtered.count)/\(all.count)"
        }()
        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Text("Check Findings (\(headerCount))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                if model.findingsTruncated(for: packet) {
                    Text("Truncated")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.orange.opacity(WorkbenchMetrics.warningFillOpacity), in: Capsule())
                }
                Spacer(minLength: 0)
                if !all.isEmpty {
                    Picker("Severity", selection: $model.findingsSeverityFilter) {
                        Text("All").tag("all")
                        Text("Blocking").tag("blocking")
                        Text("Advisory").tag("advisory")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: WorkbenchMetrics.compareDevicePickerWidth)
                    .controlSize(.small)
                }
            }
            if shown.isEmpty {
                Text(all.isEmpty ? "No structured findings reported by blade checks." : "No findings match the selected severity filter.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(shown) { finding in
                    let isBlocking = finding.severity.lowercased() == "blocking"
                    let sevColor: Color = isBlocking ? .red : .orange
                    HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
                        Text(finding.severity.uppercased())
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(sevColor)
                            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                            .background(sevColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                            HStack(spacing: WorkbenchMetrics.spaceXS) {
                                if let ruleId = finding.ruleId, !ruleId.isEmpty {
                                    Text(ruleId)
                                        .font(.caption.monospaced().weight(.semibold))
                                }
                                if let file = finding.file, !file.isEmpty {
                                    Text(finding.line.map { "\(file):\($0)" } ?? file)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(finding.message)
                                .font(.callout)
                            if let excerpt = finding.excerpt, !excerpt.isEmpty {
                                Text(excerpt)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if let remediation = finding.remediation, !remediation.isEmpty {
                                Text("Fix: \(remediation)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let anchor = finding.anchor, !anchor.isEmpty {
                                Text(anchor)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        Spacer(minLength: 0)
                        if let anchor = finding.anchor, !anchor.isEmpty {
                            Button("Anchor Chip") {
                                model.selectedAnchor = anchor
                                model.emitChip(anchor: anchor, excerpt: finding.message, note: finding.remediation)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(WorkbenchMetrics.spaceMD)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            .strokeBorder(
                                finding.anchor != nil && model.selectedAnchor == finding.anchor
                                    ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity)
                                    : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                                lineWidth: WorkbenchMetrics.borderWidth
                            )
                    }
                }
                if filtered.count > UniversalReviewModel.defaultInlineFindingsLimit {
                    Button(model.showAllFindings ? "Show fewer" : "Show all \(filtered.count)") {
                        model.showAllFindings.toggle()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
    }

    func documentSurface(_ items: [[String: JSONValue]]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let anchor = Self.string(item["anchor"]) ?? "doc.v1:node-\(idx)"
                let tag = Self.string(item["kind"])?.uppercased() ?? "NODE"
                let text = Self.string(item["text"]) ?? Self.string(item["title"]) ?? Self.string(item["nodeId"]) ?? anchor
                let lineStart = Self.int(item["lineStart"]).map { "L\($0)" } ?? tag
                Button {
                    model.selectedAnchor = anchor
                } label: {
                    HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
                        Text(lineStart)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: WorkbenchMetrics.universalClipMinWidth, alignment: .leading)
                        Text(text)
                            .font(tag == "HEADING" ? .headline : .body)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .padding(WorkbenchMetrics.spaceMD)
                    .background(
                        model.selectedAnchor == anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            .strokeBorder(
                                model.selectedAnchor == anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                                lineWidth: WorkbenchMetrics.borderWidth
                            )
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    func diffHunksSurface(_ items: [[String: JSONValue]]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let anchor = Self.string(item["anchor"]) ?? "code:hunk-\(idx)"
                let header = Self.string(item["header"]) ?? Self.string(item["file"]) ?? anchor
                let lines = Self.stringArray(item["lines"])
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                    Button {
                        model.selectedAnchor = anchor
                    } label: {
                        HStack {
                            Text(header)
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                            Text(Self.string(item["file"]) ?? "")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        HStack(spacing: 0) {
                            Text(line)
                                .font(.caption.monospaced())
                                .foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, WorkbenchMetrics.spaceSM)
                        .padding(.vertical, WorkbenchMetrics.spaceXXS)
                        .background(diffLineColor(line), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS))
                    }
                }
                .padding(WorkbenchMetrics.spaceMD)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
                .overlay {
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        .strokeBorder(
                            model.selectedAnchor == anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                            lineWidth: WorkbenchMetrics.borderWidth
                        )
                }
            }
        }
    }

    func iconLayersSurface(_ items: [[String: JSONValue]]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let anchor = Self.string(item["anchor"]) ?? "asset:macos:shared:layer-\(idx)"
                let name = Self.string(item["name"]) ?? Self.string(item["imageName"]) ?? "Layer \(idx)"
                let scaleText = Self.double(item["scale"]).map { String(format: "scale %.3f", $0) } ?? "layer"
                Button {
                    model.selectedAnchor = anchor
                } label: {
                    HStack(spacing: WorkbenchMetrics.spaceMD) {
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM, style: .continuous)
                            .fill(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity))
                            .frame(width: WorkbenchMetrics.stageHUDHeight, height: WorkbenchMetrics.stageHUDHeight)
                            .overlay {
                                Image(systemName: idx == 0 ? "square.stack.3d.up.fill" : "square.on.square")
                                    .foregroundStyle(Color.accentColor)
                            }
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                            Text(name)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(.primary)
                            Text(anchor)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text(scaleText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(WorkbenchMetrics.spaceMD)
                    .background(
                        model.selectedAnchor == anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    func timelineSurface(_ items: [[String: JSONValue]], label: String) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(value: $model.playheadFraction, in: 0...1)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let anchor = Self.string(item["anchor"]) ?? "ext:item-\(idx)"
                let tag = Self.string(item["track"]) ?? Self.string(item["part"]) ?? Self.string(item["kind"]) ?? "Item"
                let text = Self.string(item["caption"]) ?? Self.string(item["name"]) ?? Self.string(item["text"]) ?? anchor
                Button {
                    model.selectedAnchor = anchor
                } label: {
                    HStack(spacing: WorkbenchMetrics.spaceMD) {
                        Text(tag)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: WorkbenchMetrics.universalClipMinWidth, alignment: .leading)
                        HStack {
                            Text(text)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, WorkbenchMetrics.spaceMD)
                        .frame(height: WorkbenchMetrics.universalLaneHeight)
                        .background(
                            model.selectedAnchor == anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                        )
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
    }

    static func waveformBarHeight(for peak: Double) -> CGFloat {
        max(WorkbenchMetrics.spaceXS, CGFloat(min(1, max(0, peak))) * WorkbenchMetrics.universalWaveformHeight)
    }

    func waveformSurface(_ view: ReviewViewIR) -> some View {
        let peaks: [Double] = view.items.compactMap { Self.double($0["peak"]) }
        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if !peaks.isEmpty {
                HStack(alignment: .bottom, spacing: WorkbenchMetrics.spaceXS) {
                    ForEach(Array(peaks.enumerated()), id: \.offset) { _, peak in
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                            .fill(Color.accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: Self.waveformBarHeight(for: peak))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: WorkbenchMetrics.universalWaveformHeight, alignment: .bottom)
            } else {
                genericItemsSurface(view.items)
            }
            Slider(value: $model.playheadFraction, in: 0...1)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
        )
    }

    func genericItemsSurface(_ items: [[String: JSONValue]]) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                let anchor = Self.string(item["anchor"]) ?? "ext:row-\(idx)"
                let summary = Self.string(item["name"]) ?? Self.string(item["title"]) ?? Self.string(item["text"]) ?? anchor
                Button {
                    model.selectedAnchor = anchor
                } label: {
                    HStack {
                        Text(summary)
                            .font(.callout)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                        Text(anchor)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(WorkbenchMetrics.spaceSM)
                    .background(
                        model.selectedAnchor == anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Live Overlays, Anchors & History

    func overlaysAndAnchorsSection(_ packet: ReviewPacketV2) -> some View {
        let overlays = model.activeView?.overlays ?? []
        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            Text("Anchored Findings & Notes (\(overlays.count + model.anchors.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)

            if overlays.isEmpty && model.anchors.isEmpty {
                Text("No pinned anchors yet. Select an item above or add a note below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.anchors, id: \.anchorId) { rec in
                    anchorRow(
                        anchor: rec.uri,
                        label: rec.note,
                        detail: "\(rec.scheme) · \(rec.status)",
                        severity: rec.kind
                    )
                }
                ForEach(overlays) { overlay in
                    anchorRow(
                        anchor: overlay.anchor,
                        label: overlay.label,
                        detail: overlay.detail,
                        severity: overlay.severity
                    )
                }
            }
        }
    }

    func anchorRow(anchor: String, label: String, detail: String?, severity: String) -> some View {
        HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
            Image(systemName: severity == "blocking" ? "xmark.octagon.fill" : "pin.fill")
                .foregroundStyle(severity == "blocking" ? Color.red : Color.accentColor)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text(label)
                    .font(.callout.weight(.medium))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(anchor)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            Button("Send Chip") {
                model.emitChip(anchor: anchor, excerpt: label, note: detail)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
    }

    var historySection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            Text("Recorded Activity")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            ForEach(model.decisions, id: \.decisionId) { decision in
                Text("Decision: \(decision.action) · Round \(decision.round) · \(decision.note.isEmpty ? "No note" : decision.note)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            ForEach(model.patches, id: \.patchId) { patch in
                Text("Patch: \(patch.opName) · \(patch.committed ? "CAS committed" : "dry-run")")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            ForEach(model.scars, id: \.scarId) { scar in
                Text("Scar: \(scar.ruleId) · \(scar.status)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    func mochieChipCard(_ chip: String) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Label("Mochie Canvas Anchor Chip Emitted", systemImage: "arrow.left.arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(chip)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
            }
            Spacer(minLength: 0)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(
            Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
    }

    func statusBannerView(_ text: String, isError: Bool) -> some View {
        let color: Color = isError ? .red : .green
        return Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
            .background(
                color.opacity(isError ? WorkbenchMetrics.errorFillOpacity : WorkbenchMetrics.warningFillOpacity),
                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
            )
    }

    // MARK: - Bottom Action Dock

    func actionDock(_ packet: ReviewPacketV2) -> some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if !model.selectedAnchor.isEmpty {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(model.selectedAnchor)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Clear") { model.selectedAnchor = "" }
                        .buttonStyle(.plain)
                        .font(.caption2)
                }
            }
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                TextField("Add directional note for the agent…", text: $model.composerNote)
                    .textFieldStyle(.roundedBorder)
                Button("Pin Note") {
                    Task { await model.pinNote() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Patch Preview") {
                    Task { await model.previewPatch() }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!model.supportsEdit(for: packet))
                Button("Promote to Scar") {
                    model.scarStatusText = nil
                    model.showScarSheet = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Request Changes") {
                    Task { await model.recordDecision(.requestChanges) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Approve") {
                    Task { await model.recordDecision(.approve) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.vertical, WorkbenchMetrics.spaceMD)
    }


    // MARK: - Helpers

    func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") { return Color.green.opacity(WorkbenchMetrics.warningFillOpacity) }
        if line.hasPrefix("-") { return Color.red.opacity(WorkbenchMetrics.errorFillOpacity) }
        return Color.clear
    }

    func colorForMetric(_ status: String) -> Color {
        switch status {
        case "pass": .green
        case "fail": .red
        case "skipped": .orange
        default: .primary
        }
    }

    static func badgeColor(for text: String) -> Color {
        switch text.lowercased() {
        case "pass", "approved", "ok", "promoted": return .green
        case "fail", "blocking", "rejected", "error": return .red
        case "skipped", "advisory", "warn", "warning", "pending": return .orange
        default: return .accentColor
        }
    }

    static func formatNumber(_ value: Double?, unit: String?) -> String {
        guard let value, value.isFinite else { return "—" }
        let formatted: String
        if let exactInt = Int(exactly: value) {
            formatted = String(exactInt)
        } else if value.rounded() == value && abs(value) >= 1e9 {
            formatted = String(format: "%.6g", value)
        } else {
            formatted = String(format: "%.2f", value)
        }
        if let unit, !unit.isEmpty {
            return "\(formatted) \(unit)"
        }
        return formatted
    }

    static func parseColorSwatch(_ raw: String) -> Color? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("srgb:") {
            let comps = trimmed.dropFirst("srgb:".count).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if comps.count == 4 {
                return Color(.sRGB, red: comps[0], green: comps[1], blue: comps[2], opacity: comps[3])
            }
        }
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            if hex.count == 6, let n = UInt32(hex, radix: 16) {
                return Color(
                    .sRGB,
                    red: Double((n >> 16) & 0xFF) / 255.0,
                    green: Double((n >> 8) & 0xFF) / 255.0,
                    blue: Double(n & 0xFF) / 255.0,
                    opacity: 1.0
                )
            }
        }
        return nil
    }

    func attentionReasonStrip(_ item: ReviewAttentionItemV2) -> some View {
        HStack(spacing: WorkbenchMetrics.spaceXS) {
            if item.blockingCount > 0 {
                Text("\(item.blockingCount) blocking")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.red)
            } else if item.checkFailed {
                Text("Failed")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.red)
            }
            if !item.approved {
                Text("Unapproved")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.orange)
            }
            if item.openIssuesCount > 0 {
                Text("\(item.openIssuesCount) open")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    func statusDot(_ status: ReviewCheckStatus) -> some View {
        Circle()
            .fill(status == .pass ? Color.green : (status == .fail ? Color.red : Color.orange))
            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
    }

    func statusBadge(_ status: ReviewCheckStatus) -> some View {
        let color: Color = status == .pass ? .green : (status == .fail ? .red : .orange)
        return Text(status.rawValue)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
            .background(color.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
    }

    static func string(_ value: JSONValue?) -> String? {
        if case .string(let s) = value { return s }
        return nil
    }

    static func int(_ value: JSONValue?) -> Int? {
        switch value {
        case .integer(let n): Int(n)
        case .unsigned(let n): Int(n)
        case .number(let n): Int(n)
        default: nil
        }
    }

    static func double(_ value: JSONValue?) -> Double? {
        switch value {
        case .number(let n): n
        case .integer(let n): Double(n)
        case .unsigned(let n): Double(n)
        default: nil
        }
    }

    static func stringArray(_ value: JSONValue?) -> [String] {
        guard case .array(let arr) = value else { return [] }
        return arr.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
    }
}
