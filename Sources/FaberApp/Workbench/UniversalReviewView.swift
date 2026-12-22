import FaberProtocol
import Foundation
import SwiftUI

/// Pure declarative SwiftUI renderer for `review-view.v1` Universal Artifact Reviewer packets
/// across UI/Visual, Icon & Asset, Document (`doc.v1`), Code & Diff, Music Score (`score-v1`),
/// Video Timeline (`OTIO`), and Standalone Media blades. Zero WebView or AppKit chrome.
struct UniversalReviewView: View {
    @State var packets: [UniversalArtifactSample]
    @State private var selectedIndex: Int = 0
    @State private var selectedAnchor: String = ""
    @State private var composerNote: String = ""
    @State private var pendingRevisionReady: Bool = false
    @State private var showPatchSheet: Bool = false
    @State private var showScarSheet: Bool = false
    @State private var scarTier: String = "project_rule"
    @State private var scarRationale: String = ""
    @State private var scarStatusText: String?
    @State private var decisionBanner: String?
    @State private var lastChipJSON: String?
    @State private var playheadFraction: Double = 0.25

    init(initialScene: String? = nil) {
        let samples = UniversalArtifactSample.catalog()
        _packets = State(initialValue: samples)
        if let scene = initialScene {
            switch scene {
            case "doc": _selectedIndex = State(initialValue: 0)
            case "code": _selectedIndex = State(initialValue: 1)
            case "icon": _selectedIndex = State(initialValue: 2)
            case "score": _selectedIndex = State(initialValue: 3)
            case "video": _selectedIndex = State(initialValue: 4)
            case "media": _selectedIndex = State(initialValue: 5)
            case "composer":
                _selectedIndex = State(initialValue: 0)
                _selectedAnchor = State(initialValue: samples[0].view.overlays.first?.anchor ?? "doc.v1:sec-2-architecture#9f3a1c")
                _composerNote = State(initialValue: "Tighten the latency budget to match the measured P99 benchmark before merging.")
                _pendingRevisionReady = State(initialValue: true)
            case "patch":
                _selectedIndex = State(initialValue: 1)
                _showPatchSheet = State(initialValue: true)
            case "scar":
                _selectedIndex = State(initialValue: 4)
                _scarRationale = State(initialValue: "Keep spoken captions under 20 chars/sec so viewers can read cleanly.")
                _showScarSheet = State(initialValue: true)
            default: break
            }
        }
    }

    private var active: UniversalArtifactSample {
        packets[min(max(selectedIndex, 0), max(packets.count - 1, 0))]
    }

    var body: some View {
        VStack(spacing: 0) {
            bladePickerBar
            Divider()
            if pendingRevisionReady {
                holdOnComposeBanner
                Divider()
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceLG) {
                    packetHeader
                    metricsStrip
                    surfaceRenderer
                    overlaysSection
                    if let chip = lastChipJSON {
                        mochieChipCard(chip)
                    }
                    if let banner = decisionBanner {
                        Text(banner)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                            .padding(.horizontal, WorkbenchMetrics.spaceMD)
                            .padding(.vertical, WorkbenchMetrics.spaceSM)
                            .background(Color.green.opacity(WorkbenchMetrics.warningFillOpacity),
                                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
                    }
                }
                .padding(WorkbenchMetrics.spaceXL)
            }
            Divider()
            actionDock
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showPatchSheet) {
            patchPreviewSheet
                .frame(
                    minWidth: WorkbenchMetrics.universalSheetMinWidth,
                    idealWidth: WorkbenchMetrics.universalSheetIdealWidth,
                    minHeight: WorkbenchMetrics.universalSheetMinHeight,
                    idealHeight: WorkbenchMetrics.universalSheetIdealHeight
                )
        }
        .sheet(isPresented: $showScarSheet) {
            scarPromotionSheet
                .frame(
                    minWidth: WorkbenchMetrics.universalSheetMinWidth,
                    idealWidth: WorkbenchMetrics.universalSheetIdealWidth,
                    minHeight: WorkbenchMetrics.universalSheetMinHeight,
                    idealHeight: WorkbenchMetrics.universalSheetIdealHeight
                )
        }
    }

    // MARK: - Blade Picker

    private var bladePickerBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                ForEach(Array(packets.enumerated()), id: \.element.id) { index, sample in
                    let isSelected = index == selectedIndex
                    Button {
                        selectedIndex = index
                        selectedAnchor = sample.view.overlays.first?.anchor ?? ""
                        decisionBanner = nil
                    } label: {
                        HStack(spacing: WorkbenchMetrics.spaceXS) {
                            Image(systemName: sample.symbolName)
                                .font(.caption)
                            Text(sample.bladeLabel)
                                .font(.callout.weight(isSelected ? .semibold : .regular))
                            statusDot(sample.checkStatus)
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
                    .accessibilityLabel("Switch to \(sample.bladeLabel) blade")
                }
            }
            .padding(.horizontal, WorkbenchMetrics.spaceLG)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
        }
    }

    private var holdOnComposeBanner: some View {
        HStack(spacing: WorkbenchMetrics.spaceMD) {
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(.orange)
            Text("New revision ready — holding current frame while you compose feedback.")
                .font(.caption.weight(.medium))
            Spacer(minLength: 0)
            Button("Show Latest") {
                pendingRevisionReady = false
                decisionBanner = "Switched to latest verified revision."
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.vertical, WorkbenchMetrics.spaceSM)
        .background(Color.orange.opacity(WorkbenchMetrics.warningFillOpacity))
    }

    // MARK: - Header & Metrics

    private var packetHeader: some View {
        HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
            Image(systemName: active.symbolName)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: WorkbenchMetrics.stageHUDHeight, height: WorkbenchMetrics.stageHUDHeight)
                .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                Text(active.view.title)
                    .font(.title3.weight(.semibold))
                if let subtitle = active.view.subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text("Packet \(active.packet.packetId) · Rev \(active.packet.revisionId) · Round \(active.packet.round)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            statusBadge(active.checkStatus)
        }
    }

    private var metricsStrip: some View {
        HStack(spacing: WorkbenchMetrics.spaceMD) {
            ForEach(active.view.metrics) { metric in
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(metric.label)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(metric.value)
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(colorForMetric(metric.status))
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, WorkbenchMetrics.spaceMD)
                .padding(.vertical, WorkbenchMetrics.spaceSM)
                .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
                .overlay {
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                        .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
                }
            }
        }
    }

    // MARK: - Surface Renderers (Tier-1 review-view.v1 IR)

    @ViewBuilder
    private var surfaceRenderer: some View {
        switch active.view.surface {
        case "document":
            documentSurface
        case "diff-hunks":
            diffHunksSurface
        case "icon-layers":
            iconLayersSurface
        case "score-staves":
            scoreStavesSurface
        case "timeline-lanes":
            timelineLanesSurface
        case "waveform":
            waveformSurface
        default:
            genericSurface
        }
    }

    private var documentSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            ForEach(active.surfaceLines) { row in
                Button {
                    selectedAnchor = row.anchor
                } label: {
                    HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
                        Text(row.tag)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: WorkbenchMetrics.universalClipMinWidth, alignment: .leading)
                        Text(row.text)
                            .font(row.emphasized ? .headline : .body)
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if row.flagged {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(WorkbenchMetrics.spaceMD)
                    .background(
                        selectedAnchor == row.anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            .strokeBorder(
                                selectedAnchor == row.anchor ? Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity),
                                lineWidth: WorkbenchMetrics.borderWidth
                            )
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var diffHunksSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
            ForEach(active.surfaceLines) { row in
                Button {
                    selectedAnchor = row.anchor
                } label: {
                    HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
                        Text(row.tag)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: WorkbenchMetrics.universalClipMinWidth, alignment: .trailing)
                        Text(row.text)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.horizontal, WorkbenchMetrics.spaceMD)
                    .padding(.vertical, WorkbenchMetrics.spaceXS)
                    .background(diffRowColor(row), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
        .overlay {
            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD)
                .strokeBorder(Color.primary.opacity(WorkbenchMetrics.cardBorderOpacity), lineWidth: WorkbenchMetrics.borderWidth)
        }
    }

    private var iconLayersSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            ForEach(active.surfaceLines) { row in
                HStack(spacing: WorkbenchMetrics.spaceMD) {
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM, style: .continuous)
                        .fill(row.flagged ? Color.orange.opacity(WorkbenchMetrics.badgeFillOpacity) : Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity))
                        .frame(width: WorkbenchMetrics.stageHUDHeight, height: WorkbenchMetrics.stageHUDHeight)
                        .overlay {
                            Image(systemName: row.emphasized ? "square.stack.3d.up.fill" : "square.on.square")
                                .foregroundStyle(row.flagged ? Color.orange : Color.accentColor)
                        }
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(row.text)
                            .font(.callout.weight(.medium))
                        Text(row.anchor)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text(row.tag)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(WorkbenchMetrics.spaceMD)
                .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            }
        }
    }

    private var scoreStavesSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                Text("Rational Playhead")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(value: $playheadFraction, in: 0...1)
                Text("Bar \(Int(playheadFraction * 16) + 1)")
                    .font(.caption.monospacedDigit())
            }
            ForEach(active.surfaceLines) { row in
                HStack(spacing: WorkbenchMetrics.spaceMD) {
                    Text(row.tag)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: WorkbenchMetrics.universalClipMinWidth, alignment: .leading)
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        ForEach(0..<8, id: \.self) { beat in
                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                                .fill(row.flagged && beat == 4 ? Color.orange.opacity(WorkbenchMetrics.selectionBorderOpacity) : Color.accentColor.opacity(beat % 2 == 0 ? WorkbenchMetrics.selectionFillOpacity : WorkbenchMetrics.cardFillOpacity))
                                .frame(height: WorkbenchMetrics.universalStaffRowHeight)
                                .overlay {
                                    if beat == 2 || beat == 5 {
                                        Circle()
                                            .fill(row.flagged ? Color.orange : Color.accentColor)
                                            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                                    }
                                }
                        }
                    }
                    Text(row.text)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
    }

    private var timelineLanesSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack {
                Text("Timecode Scrubber (24/1 fps rational)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Slider(value: $playheadFraction, in: 0...1)
                Text("\(Int(playheadFraction * 90))/1 s")
                    .font(.caption.monospacedDigit())
            }
            ForEach(active.surfaceLines) { row in
                Button {
                    selectedAnchor = row.anchor
                } label: {
                    HStack(spacing: WorkbenchMetrics.spaceMD) {
                        Text(row.tag)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: WorkbenchMetrics.universalClipMinWidth, alignment: .leading)
                        HStack {
                            Text(row.text)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            if row.flagged {
                                Text("CPS > 20")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                    .padding(.vertical, WorkbenchMetrics.spaceXXS)
                                    .background(Color.red, in: Capsule())
                            }
                        }
                        .padding(.horizontal, WorkbenchMetrics.spaceMD)
                        .frame(height: WorkbenchMetrics.universalLaneHeight)
                        .background(
                            row.flagged ? Color.red.opacity(WorkbenchMetrics.errorFillOpacity) : Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                .strokeBorder(
                                    row.flagged ? Color.red.opacity(WorkbenchMetrics.errorBorderOpacity) : Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity),
                                    lineWidth: WorkbenchMetrics.borderWidth
                                )
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
    }

    private var waveformSurface: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(alignment: .bottom, spacing: WorkbenchMetrics.spaceXS) {
                ForEach(Array(active.waveformPeaks.enumerated()), id: \.offset) { idx, peak in
                    RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                        .fill(peak > 0.95 ? Color.red : (Double(idx) / Double(max(active.waveformPeaks.count, 1)) <= playheadFraction ? Color.accentColor : Color.secondary.opacity(WorkbenchMetrics.selectionBorderOpacity)))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(WorkbenchMetrics.spaceXS, CGFloat(peak) * WorkbenchMetrics.universalWaveformHeight))
                }
            }
            .frame(maxWidth: .infinity, minHeight: WorkbenchMetrics.universalWaveformHeight, alignment: .bottom)
            Slider(value: $playheadFraction, in: 0...1)
        }
        .padding(WorkbenchMetrics.spaceMD)
        .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusMD))
    }

    private var genericSurface: some View {
        ContentUnavailableView(active.view.title, systemImage: active.symbolName, description: Text(active.view.subtitle ?? ""))
    }

    // MARK: - Overlays & Mochie Chip

    private var overlaysSection: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            Text("Anchored Findings & Notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            ForEach(active.view.overlays) { overlay in
                HStack(alignment: .top, spacing: WorkbenchMetrics.spaceMD) {
                    Image(systemName: overlay.severity == "blocking" ? "xmark.octagon.fill" : "pin.fill")
                        .foregroundStyle(overlay.severity == "blocking" ? Color.red : Color.accentColor)
                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        Text(overlay.label)
                            .font(.callout.weight(.medium))
                        if let detail = overlay.detail {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text(overlay.anchor)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    Button("Send Chip") {
                        let chip = MochieAnchorChip(
                            packetId: active.packet.packetId,
                            revisionId: active.packet.revisionId,
                            bladeId: active.packet.bladeId,
                            anchor: overlay.anchor,
                            excerpt: overlay.label,
                            note: overlay.detail
                        )
                        if let data = try? JSONEncoder().encode(chip),
                           let str = String(data: data, encoding: .utf8) {
                            lastChipJSON = str
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(WorkbenchMetrics.spaceMD)
                .background(Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            }
        }
    }

    private func mochieChipCard(_ chip: String) -> some View {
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
        .background(Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity),
                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
    }

    // MARK: - Bottom Action Dock

    private var actionDock: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if !selectedAnchor.isEmpty {
                HStack(spacing: WorkbenchMetrics.spaceXS) {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(selectedAnchor)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Clear") { selectedAnchor = "" }
                        .buttonStyle(.plain)
                        .font(.caption2)
                }
            }
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                TextField("Add directional note for the agent…", text: $composerNote)
                    .textFieldStyle(.roundedBorder)
                Button("Pin Note") {
                    guard !composerNote.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                    let anchor = selectedAnchor.isEmpty ? (active.view.overlays.first?.anchor ?? "ext:\(active.packet.bladeId):root") : selectedAnchor
                    packets[selectedIndex].view.overlays.insert(
                        ReviewViewOverlay(id: UUID().uuidString, anchor: anchor, label: composerNote, severity: "taste"),
                        at: 0
                    )
                    composerNote = ""
                    decisionBanner = "Pinned note on \(anchor)."
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Patch Preview") { showPatchSheet = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!active.supportsEdit)
                Button("Promote to Scar") { showScarSheet = true }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Request Changes") {
                    decisionBanner = "Requested changes — round advanced to \(active.packet.round + 1)."
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                Button("Approve") {
                    decisionBanner = "Approved \(active.packet.revisionId) (explicit human sign-off)."
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, WorkbenchMetrics.spaceLG)
        .padding(.vertical, WorkbenchMetrics.spaceMD)
    }

    // MARK: - Sheets

    private var patchPreviewSheet: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            HStack {
                Label("Dry-Run Patch Preview", systemImage: "square.and.pencil")
                    .font(.headline)
                Spacer(minLength: 0)
                Text("Zero Silent Mutation")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                    .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                    .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
            }
            Text("Base Digest: \(active.packet.sourceRef.digest.prefix(WorkbenchMetrics.shaPrefixLength))…")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Text("Before").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    Text(active.patchBefore).font(.caption.monospaced())
                    Spacer(minLength: 0)
                }
                .padding(WorkbenchMetrics.spaceSM)
                .background(Color.red.opacity(WorkbenchMetrics.errorFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
                Text("After (CAS Candidate)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HStack(spacing: 0) {
                    Text(active.patchAfter).font(.caption.monospaced())
                    Spacer(minLength: 0)
                }
                .padding(WorkbenchMetrics.spaceSM)
                .background(Color.green.opacity(WorkbenchMetrics.warningFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM))
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { showPatchSheet = false }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button("Commit to CAS Candidate") {
                    decisionBanner = "Staged immutable CAS candidate patch (source untouched)."
                    showPatchSheet = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(WorkbenchMetrics.spaceXL)
    }

    private var scarPromotionSheet: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceMD) {
            Label("Promote Issue to Scar", systemImage: "shield.lefthalf.filled.badge.checkmark")
                .font(.headline)
            VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                Text("Rule Tier")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Rule Tier", selection: $scarTier) {
                    Text("Project Rule (.faber/scars/)").tag("project_rule")
                    Text("Spec Rule (official citation)").tag("spec_rule")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Text("Originating Blade: \(active.bladeLabel)")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Rationale / producer invariant…", text: $scarRationale, axis: .vertical)
                .lineLimit(WorkbenchMetrics.compactLineLimit...WorkbenchMetrics.detailLineLimit)
                .textFieldStyle(.roundedBorder)
            Text("Stage B Gate: bad fixture must fail, good fixture must pass, clean corpus must have 0 false positives.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let scarStatusText {
                Text(scarStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Close") { showScarSheet = false }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button("Run Stage B & Activate") {
                    scarStatusText = "PROMOTED (\(scarTier)): Stage B passed (bad fail / good pass / clean 0 FP)."
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(WorkbenchMetrics.spaceXL)
    }

    // MARK: - Helpers

    private func diffRowColor(_ row: UniversalSurfaceLine) -> Color {
        if row.tag.hasPrefix("+") { return Color.green.opacity(WorkbenchMetrics.warningFillOpacity) }
        if row.tag.hasPrefix("-") { return Color.red.opacity(WorkbenchMetrics.errorFillOpacity) }
        return Color.clear
    }

    private func colorForMetric(_ status: String) -> Color {
        switch status {
        case "pass": .green
        case "fail": .red
        case "skipped": .orange
        default: .primary
        }
    }

    private func statusDot(_ status: ReviewCheckStatus) -> some View {
        Circle()
            .fill(status == .pass ? Color.green : (status == .fail ? Color.red : Color.orange))
            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
    }

    private func statusBadge(_ status: ReviewCheckStatus) -> some View {
        let color: Color = status == .pass ? .green : (status == .fail ? .red : .orange)
        return Text(status.rawValue)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
            .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
            .background(color.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
    }
}

// MARK: - View Support Types

struct UniversalSurfaceLine: Identifiable, Sendable {
    let id: String
    let tag: String
    let text: String
    let anchor: String
    var emphasized: Bool = false
    var flagged: Bool = false
}

struct UniversalArtifactSample: Identifiable, Sendable {
    var id: String { packet.packetId }
    let bladeLabel: String
    let symbolName: String
    let supportsEdit: Bool
    var packet: ReviewPacketV2
    var view: ReviewViewIR
    let surfaceLines: [UniversalSurfaceLine]
    let waveformPeaks: [Double]
    let patchBefore: String
    let patchAfter: String

    var checkStatus: ReviewCheckStatus {
        packet.checkReceipts.first?.status ?? .skipped
    }

    static func catalog() -> [UniversalArtifactSample] {
        [
            UniversalArtifactSample(
                bladeLabel: "Document",
                symbolName: "doc.text",
                supportsEdit: true,
                packet: ReviewPacketV2(
                    packetId: "pkt_doc_01", outputId: "out_doc", revisionId: "rev_4_9f3a1c", sequence: 4,
                    bladeId: "faber.doc-v1",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "a", count: 64), mediaType: "text/markdown", bytes: 46383),
                    checkReceipts: [ReviewCheckReceiptV2(source: "faber.doc-v1", status: .pass, blocking: 0, advisory: 1, digest: String(repeating: "b", count: 64))]
                ),
                view: ReviewViewIR(
                    bladeId: "faber.doc-v1", packetId: "pkt_doc_01", revisionId: "rev_4_9f3a1c",
                    surface: "document", compareMode: "structural",
                    title: "faber-universal-reviewer-rfc.md",
                    subtitle: "421 lines · 68 AST nodes · content-bound doc.v1 anchors",
                    metrics: [
                        ReviewViewMetric(id: "nodes", label: "AST Nodes", value: "68", status: "info"),
                        ReviewViewMetric(id: "links", label: "Broken Links", value: "0", status: "pass"),
                        ReviewViewMetric(id: "mermaid", label: "Diagrams", value: "1", status: "pass"),
                    ],
                    overlays: [
                        ReviewViewOverlay(id: "ov1", anchor: "doc.v1:sec-2-architecture#9f3a1c", label: "Pin the exact P99 latency target for 4K video scrubbing.", detail: "Matches extreme-perf framework table.", severity: "advisory"),
                    ]
                ),
                surfaceLines: [
                    UniversalSurfaceLine(id: "d1", tag: "H1", text: "RFC: Faber Universal Reviewer — Post-Editor Architecture", anchor: "doc.v1:sec-1#a1b2c3", emphasized: true),
                    UniversalSurfaceLine(id: "d2", tag: "H2", text: "The Swiss-Army-Knife Architecture (Handle + Blades)", anchor: "doc.v1:sec-2-architecture#9f3a1c", emphasized: true, flagged: true),
                    UniversalSurfaceLine(id: "d3", tag: "TASK", text: "[x] Phase 1: Pure Rust core/anchor + core/blade-abi + review-shm", anchor: "doc.v1:p-18#44cc11"),
                    UniversalSurfaceLine(id: "d4", tag: "TASK", text: "[ ] Phase 2–4: Core & Creative Blades + Live Deploy", anchor: "doc.v1:p-19#88ee22"),
                ],
                waveformPeaks: [],
                patchBefore: "- [ ] Phase 2–4: Core & Creative Blades + Live Deploy",
                patchAfter: "- [x] Phase 2–4: Core & Creative Blades + Live Deploy"
            ),
            UniversalArtifactSample(
                bladeLabel: "Code & Diff",
                symbolName: "chevron.left.forwardslash.chevron.right",
                supportsEdit: true,
                packet: ReviewPacketV2(
                    packetId: "pkt_code_02", outputId: "out_code", revisionId: "rev_2_c4e71a", sequence: 2,
                    bladeId: "faber.code-diff",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "c", count: 64), mediaType: "text/x-diff", bytes: 4210),
                    checkReceipts: [ReviewCheckReceiptV2(source: "faber.code-diff", status: .pass, blocking: 0, advisory: 0, digest: String(repeating: "d", count: 64))]
                ),
                view: ReviewViewIR(
                    bladeId: "faber.code-diff", packetId: "pkt_code_02", revisionId: "rev_2_c4e71a",
                    surface: "diff-hunks", compareMode: "side-by-side",
                    title: "conformance/asset_gate.py",
                    subtitle: "Fix #2745 direct .icon bundle path resolution (+7/-1)",
                    metrics: [
                        ReviewViewMetric(id: "hunks", label: "Hunks", value: "1", status: "info"),
                        ReviewViewMetric(id: "secrets", label: "Secret Leaks", value: "0", status: "pass"),
                        ReviewViewMetric(id: "tests", label: "Gate Tests", value: "3/3", status: "pass"),
                    ],
                    overlays: [
                        ReviewViewOverlay(id: "ov2", anchor: "code:conformance/asset_gate.py:253-260@59f2e89", label: "Preserve .icon/ and .appiconset/ segment for evaluate('asset-family').", detail: "Decision #363 regression resolved.", severity: "info"),
                    ]
                ),
                surfaceLines: [
                    UniversalSurfaceLine(id: "c1", tag: "252", text: "root_resolved = root.resolve()", anchor: "code:conformance/asset_gate.py:252@59f2e89"),
                    UniversalSurfaceLine(id: "c2", tag: "+254", text: "rel_base = root_resolved.parent if root_resolved.suffix.lower() in ('.icon', '.appiconset') else root_resolved", anchor: "code:conformance/asset_gate.py:254@59f2e89"),
                    UniversalSurfaceLine(id: "c3", tag: "-264", text: "    rel = _rel(path, root_resolved)", anchor: "code:conformance/asset_gate.py:264@59f2e89"),
                    UniversalSurfaceLine(id: "c4", tag: "+264", text: "    rel = _rel(path, rel_base)", anchor: "code:conformance/asset_gate.py:264@59f2e89"),
                ],
                waveformPeaks: [],
                patchBefore: "rel = _rel(path, root_resolved)",
                patchAfter: "rel = _rel(path, rel_base)"
            ),
            UniversalArtifactSample(
                bladeLabel: "Icon & Asset",
                symbolName: "app.dashed",
                supportsEdit: true,
                packet: ReviewPacketV2(
                    packetId: "pkt_icon_03", outputId: "out_icon", revisionId: "rev_1_7b2d90", sequence: 1,
                    bladeId: "faber.icon-asset",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "e", count: 64), mediaType: "application/vnd.apple.icon", bytes: 1840),
                    checkReceipts: [ReviewCheckReceiptV2(source: "faber.icon-asset", status: .pass, blocking: 0, advisory: 0, digest: String(repeating: "f", count: 64))]
                ),
                view: ReviewViewIR(
                    bladeId: "faber.icon-asset", packetId: "pkt_icon_03", revisionId: "rev_1_7b2d90",
                    surface: "icon-layers", compareMode: "wipe",
                    title: "Tonus.icon",
                    subtitle: "Direct bundle audit PASS · optical ink 0.728 inside [0.72, 0.86]",
                    metrics: [
                        ReviewViewMetric(id: "ink", label: "Optical Ink", value: "72.8%", status: "pass"),
                        ReviewViewMetric(id: "groups", label: "Groups", value: "2", status: "info"),
                        ReviewViewMetric(id: "ios", label: "iOS Check", value: "PASS", status: "pass"),
                    ],
                    overlays: [
                        ReviewViewOverlay(id: "ov3", anchor: "asset:macos:shared:tonus_pick_fg.png@0.14,0.14,0.72,0.72", label: "Verified macOS & iOS keyline optical ink.", severity: "info"),
                    ]
                ),
                surfaceLines: [
                    UniversalSurfaceLine(id: "i1", tag: "scale 0.73", text: "Foreground — tonus_pick_fg.png", anchor: "asset:macos:shared:tonus_pick_fg.png", emphasized: true),
                    UniversalSurfaceLine(id: "i2", tag: "full-bleed", text: "Background — automatic-gradient plate", anchor: "asset:macos:shared:background"),
                ],
                waveformPeaks: [],
                patchBefore: "\"scale\": 0.728",
                patchAfter: "\"scale\": 0.745"
            ),
            UniversalArtifactSample(
                bladeLabel: "Music Score",
                symbolName: "music.note.list",
                supportsEdit: true,
                packet: ReviewPacketV2(
                    packetId: "pkt_score_04", outputId: "out_score", revisionId: "rev_3_442a01", sequence: 3,
                    bladeId: "ludus.music-score",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "1", count: 64), mediaType: "application/vnd.ludus.score+json", bytes: 12900),
                    checkReceipts: [ReviewCheckReceiptV2(source: "ludus.music-score", status: .pass, blocking: 0, advisory: 1, digest: String(repeating: "2", count: 64))]
                ),
                view: ReviewViewIR(
                    bladeId: "ludus.music-score", packetId: "pkt_score_04", revisionId: "rev_3_442a01",
                    surface: "score-staves", compareMode: "playback",
                    title: "prelude-study.score.json",
                    subtitle: "Ludus score-v1 · 3 parts · 112 BPM · rational beat anchors",
                    metrics: [
                        ReviewViewMetric(id: "bpm", label: "Tempo", value: "112 BPM", status: "info"),
                        ReviewViewMetric(id: "bars", label: "Measures", value: "16", status: "info"),
                        ReviewViewMetric(id: "xruns", label: "Audio XRuns", value: "0", status: "pass"),
                    ],
                    overlays: [
                        ReviewViewOverlay(id: "ov4", anchor: "score:part=guitar:m12:b3/4:v1", label: "Check consecutive fifth entering measure 12.", detail: "Zero-float rational beat anchor.", severity: "advisory"),
                    ]
                ),
                surfaceLines: [
                    UniversalSurfaceLine(id: "s1", tag: "Vocal", text: "m1..m16 · D4–A5", anchor: "score:part=vocal:m1:b1/1:v1"),
                    UniversalSurfaceLine(id: "s2", tag: "Guitar", text: "m12:b3/4 · Parallel 5th", anchor: "score:part=guitar:m12:b3/4:v1", flagged: true),
                    UniversalSurfaceLine(id: "s3", tag: "Bass", text: "m1..m16 · E2–G3", anchor: "score:part=bass:m1:b1/1:v1"),
                ],
                waveformPeaks: [],
                patchBefore: "\"bpm\": 112",
                patchAfter: "\"bpm\": 108"
            ),
            UniversalArtifactSample(
                bladeLabel: "Video Timeline",
                symbolName: "film.stack",
                supportsEdit: true,
                packet: ReviewPacketV2(
                    packetId: "pkt_video_05", outputId: "out_video", revisionId: "rev_2_98ab11", sequence: 2,
                    bladeId: "faber.video-timeline",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "3", count: 64), mediaType: "application/vnd.otio+json", bytes: 48210),
                    checkReceipts: [ReviewCheckReceiptV2(source: "faber.video-timeline", status: .fail, blocking: 1, advisory: 0, digest: String(repeating: "4", count: 64))]
                ),
                view: ReviewViewIR(
                    bladeId: "faber.video-timeline", packetId: "pkt_video_05", revisionId: "rev_2_98ab11",
                    surface: "timeline-lanes", compareMode: "playback",
                    title: "launch-trailer.otio",
                    subtitle: "3 tracks · 90/1 s · 30000/1001 fps rational time",
                    metrics: [
                        ReviewViewMetric(id: "tracks", label: "Tracks", value: "3", status: "info"),
                        ReviewViewMetric(id: "cps", label: "Subtitle CPS", value: "26.4", status: "fail"),
                        ReviewViewMetric(id: "gaps", label: "Long Gaps", value: "0", status: "pass"),
                    ],
                    overlays: [
                        ReviewViewOverlay(id: "ov5", anchor: "video:sub:c4:12000/1000..14000/1000@30000/1001", label: "Subtitle exceeds 20 chars/sec ceiling.", detail: "Promote to project_rule scar to block future cuts automatically.", ruleId: "VIDEO-SUBTITLE-CPS", severity: "blocking"),
                    ]
                ),
                surfaceLines: [
                    UniversalSurfaceLine(id: "v1", tag: "Video 1", text: "intro (0/1..15/1)  |  demo (15/1..75/1)  |  outro (75/1..90/1)", anchor: "video:v1:intro:0/1..15/1@30000/1001"),
                    UniversalSurfaceLine(id: "v2", tag: "Subtitle", text: "c4: \"This subtitle is far too fast for viewers to read cleanly.\"", anchor: "video:sub:c4:12000/1000..14000/1000@30000/1001", flagged: true),
                    UniversalSurfaceLine(id: "v3", tag: "Audio 1", text: "narration-stem.wav (-14.0 LUFS, 48000 Hz)", anchor: "media:a1:0..90000@48000Hz#s0..s4320000"),
                ],
                waveformPeaks: [],
                patchBefore: "\"caption\": \"This subtitle is far too fast for viewers to read cleanly.\"",
                patchAfter: "\"caption\": \"Ship faster with Faber.\""
            ),
            UniversalArtifactSample(
                bladeLabel: "Media",
                symbolName: "waveform",
                supportsEdit: false,
                packet: ReviewPacketV2(
                    packetId: "pkt_media_06", outputId: "out_media", revisionId: "rev_1_5512cc", sequence: 1,
                    bladeId: "faber.media",
                    sourceRef: ReviewArtifactRef(digest: String(repeating: "5", count: 64), mediaType: "audio/wav", bytes: 17280044),
                    checkReceipts: [ReviewCheckReceiptV2(source: "faber.media", status: .pass, blocking: 0, advisory: 0, digest: String(repeating: "6", count: 64))]
                ),
                view: ReviewViewIR(
                    bladeId: "faber.media", packetId: "pkt_media_06", revisionId: "rev_1_5512cc",
                    surface: "waveform", compareMode: "a-b-audio",
                    title: "master-stem-48k.wav",
                    subtitle: "2ch · 48000 Hz · lossless sample-accurate anchor",
                    metrics: [
                        ReviewViewMetric(id: "sr", label: "Sample Rate", value: "48 kHz", status: "pass"),
                        ReviewViewMetric(id: "clip", label: "Clipped", value: "0", status: "pass"),
                        ReviewViewMetric(id: "edit", label: "Edit Mode", value: "Read-only", status: "info"),
                    ],
                    overlays: [
                        ReviewViewOverlay(id: "ov6", anchor: "media:a1:14200..15800@48000Hz#s681600..s758400", label: "Clean transient onset with zero clipping.", severity: "info"),
                    ]
                ),
                surfaceLines: [],
                waveformPeaks: (0..<48).map { i in
                    let x = sin(Double(i) * 0.45) * 0.55 + 0.35
                    return min(0.92, max(0.08, abs(x)))
                },
                patchBefore: "",
                patchAfter: ""
            ),
        ]
    }
}
