import CryptoKit
import FaberDaemonCore
import FaberPluginHostUI
import FaberProtocol
import FaberRuntime
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Live engine source indicator surfaced honestly in the Artifacts lens (`⌘5`).
enum UniversalReviewEngineSource: Equatable, Sendable {
    case loading
    case daemon
    case readOnlyProjection
    case unavailable

    var label: String {
        switch self {
        case .loading: "Connecting…"
        case .daemon: "Daemon Live"
        case .readOnlyProjection: "Read-Only"
        case .unavailable: "Unavailable"
        }
    }

    var dotColor: Color {
        switch self {
        case .loading: .secondary
        case .daemon: .green
        case .readOnlyProjection: .blue
        case .unavailable: .orange
        }
    }
}

/// View model backing `UniversalReviewView` (`⌘5` Artifacts lens).
/// Queries real `review.v2` RPCs through `faberd` (sole SQLite writer) and falls back
/// strictly to read-only projection over `faberd`'s authoritative database when offline.
@Observable
@MainActor
final class UniversalReviewModel {
    let transport: any FaberReviewV2Transport
    let projectRootURL: URL?

    var engineSource: UniversalReviewEngineSource = .loading
    var blades: [BladeManifestV1] = []
    var packets: [ReviewPacketV2] = []
    var selectedPacketId: String?
    var activeView: ReviewViewIR?
    var anchors: [ReviewAnchorRecord] = []
    var decisions: [ReviewDecisionRecord] = []
    var patches: [ReviewPatchRecord] = []
    var scars: [ReviewScarRecord] = []

    var selectedAnchor: String = ""
    var composerNote: String = ""
    var isLoading: Bool = false
    var isShowingImporter: Bool = false
    var showPatchSheet: Bool = false
    var showScarSheet: Bool = false
    var scarTier: String = "project_rule"
    var scarRuleId: String = ""
    var scarDetectPattern: String = ""
    var scarRationale: String = ""
    var scarStatusText: String?
    var pendingPatch: ReviewPatchRecord?
    var lastError: String? {
        didSet {
            errorStateStore?.mirrorGUIError(action: "universal-review.error", message: lastError)
        }
    }
    var daemonBladesFallbackNotice: String?
    var statusBanner: String?
    var statusIsError: Bool = false
    var lastChipJSON: String?
    var playheadFraction: Double = 0

    /// Persisted map of `outputId -> absolute source URL path` so Patch Preview & CAS commit survive restart.
    private(set) var sourcePathsByOutputId: [String: String] = [:]
    private let sourcePathsStoreURL: URL
    private let errorStateStore: LiveWallStateStore?
    /// Short circuit window avoiding repeated daemon-socket timeouts when `faberd` is offline.
    private var daemonOfflineUntil: Date = .distantPast
    private let localBladesFallbackProvider: (@Sendable (String?) async -> [BladeManifestV1])?

    static var defaultSourcePathsStoreURL: URL {
        FaberRuntimeProfile.current.dataDir.appendingPathComponent("review-source-paths.json", isDirectory: false)
    }

    init(
        transport: any FaberReviewV2Transport,
        projectRootURL: URL? = nil,
        localBladesFallbackProvider: (@Sendable (String?) async -> [BladeManifestV1])? = nil,
        sourcePathsStoreURL: URL? = nil,
        errorStateStore: LiveWallStateStore? = LiveWallStateStore.defaultForGUIErrorMirror()
    ) {
        self.transport = transport
        self.projectRootURL = projectRootURL
        self.localBladesFallbackProvider = localBladesFallbackProvider
        self.sourcePathsStoreURL = (sourcePathsStoreURL ?? Self.defaultSourcePathsStoreURL).standardizedFileURL
        self.errorStateStore = errorStateStore
        self.sourcePathsByOutputId = Self.loadSourcePaths(from: self.sourcePathsStoreURL)
    }

    private static func loadSourcePaths(from url: URL) -> [String: String] {
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        return (try? store.withLock(exclusive: false) {
            guard let data = try store.readDataUnlocked() else { return [:] }
            return try JSONDecoder().decode([String: String].self, from: data)
        }) ?? [:]
    }

    private func persistSourcePath(outputId: String, path: String) {
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: sourcePathsStoreURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        do {
            let merged: [String: String] = try store.withLock(exclusive: true) {
                var current: [String: String]
                if let data = try store.readDataUnlocked() {
                    current = try JSONDecoder().decode([String: String].self, from: data)
                } else {
                    current = [:]
                }
                current[outputId] = path
                try store.writeUnlocked(current)
                return current
            }
            sourcePathsByOutputId = merged
        } catch {
            sourcePathsByOutputId[outputId] = path
            let formatted = Self.formatError(error)
            lastError = "Could not persist source path mapping: \(formatted)"
            setBanner("Opened locally, but failed to persist source path mapping: \(formatted)", isError: true)
        }
    }

    var activePacket: ReviewPacketV2? {
        guard let id = selectedPacketId else { return packets.first }
        return packets.first { $0.packetId == id } ?? packets.first
    }

    func bladeManifest(for bladeId: String) -> BladeManifestV1? {
        blades.first { $0.id == bladeId }
    }

    func bladeDisplayName(for bladeId: String) -> String {
        bladeManifest(for: bladeId)?.displayName ?? bladeId
    }

    func symbolName(for bladeId: String, surface: String? = nil) -> String {
        switch surface ?? bladeId {
        case "document", "faber.doc-v1": return "doc.text"
        case "diff-hunks", "faber.code-diff": return "chevron.left.forwardslash.chevron.right"
        case "icon-layers", "faber.icon-asset": return "app.dashed"
        case "score-staves", "ludus.music-score": return "music.note.list"
        case "timeline-lanes", "faber.video-timeline": return "film.stack"
        case "waveform", "faber.media": return "waveform"
        case "image", "faber.ui-visual": return "photo"
        default: return "doc.viewfinder"
        }
    }

    func supportsEdit(for packet: ReviewPacketV2) -> Bool {
        bladeManifest(for: packet.bladeId)?.capabilities.edit ?? false
    }

    func checkStatus(for packet: ReviewPacketV2) -> ReviewCheckStatus {
        packet.checkReceipts.first?.status ?? .skipped
    }

    func refreshAll(probeDaemon: Bool = false) async {
        isLoading = true
        defer { isLoading = false }
        lastError = nil
        if probeDaemon {
            daemonOfflineUntil = .distantPast
        }

        let projectRoot = projectRootURL?.path
        do {
            let bladesReceipt = try await execute(ReviewV2Request(op: .blades, projectRoot: projectRoot))
            if bladesReceipt.ok {
                if engineSource == .daemon && bladesReceipt.blades.isEmpty {
                    let localBlades = await loadLocalBundledBlades(projectRoot: projectRoot)
                    if !localBlades.isEmpty {
                        blades = localBlades
                        daemonBladesFallbackNotice = "Daemon reports 0 blades — showing local bundled blades."
                    } else {
                        blades = []
                        daemonBladesFallbackNotice = "Daemon reports 0 blades."
                    }
                } else {
                    blades = bladesReceipt.blades
                    daemonBladesFallbackNotice = nil
                }
            }
            let listReceipt = try await execute(ReviewV2Request(op: .list))
            if listReceipt.ok {
                packets = listReceipt.packets
                if let current = selectedPacketId, !packets.contains(where: { $0.packetId == current }) {
                    selectedPacketId = packets.first?.packetId
                } else if selectedPacketId == nil {
                    selectedPacketId = packets.first?.packetId
                }
                if let active = activePacket {
                    await loadPacketDetails(for: active)
                } else {
                    clearActiveDetails()
                }
            } else {
                lastError = listReceipt.message.isEmpty ? "Unable to list review packets." : listReceipt.message
                clearActiveDetails()
            }
        } catch {
            engineSource = .unavailable
            lastError = Self.formatError(error)
            clearActiveDetails()
        }
    }

    func selectPacket(_ packet: ReviewPacketV2) async {
        selectedPacketId = packet.packetId
        selectedAnchor = ""
        lastChipJSON = nil
        statusBanner = nil
        await loadPacketDetails(for: packet)
    }

    func loadPacketDetails(for packet: ReviewPacketV2) async {
        // Verify persisted local source file digest before supplying it so an edited file
        // can never masquerade under an immutable review revision; otherwise render CAS.
        let verifiedPath: String? = sourcePathsByOutputId[packet.outputId].flatMap { candidate in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: candidate)) else { return nil }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return digest == packet.sourceRef.digest ? candidate : nil
        }
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .packet,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    path: verifiedPath
                )
            )
            if receipt.ok {
                if let updated = receipt.packet,
                   let idx = packets.firstIndex(where: { $0.packetId == updated.packetId }) {
                    packets[idx] = updated
                }
                activeView = receipt.view
                anchors = receipt.anchors
                decisions = receipt.decisions
                patches = receipt.patches
                scars = receipt.scars
            } else {
                lastError = receipt.message
            }
        } catch {
            lastError = Self.formatError(error)
        }
    }

    func openArtifact(at url: URL) async {
        isLoading = true
        defer { isLoading = false }
        lastError = nil
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .open,
                    path: url.path,
                    projectRoot: projectRootURL?.path
                )
            )
            guard receipt.ok, let packet = receipt.packet else {
                setBanner(receipt.message.isEmpty ? "Failed to open \(url.lastPathComponent)." : receipt.message, isError: true)
                return
            }
            persistSourcePath(outputId: packet.outputId, path: url.path)
            selectedPacketId = packet.packetId
            activeView = receipt.view
            if let idx = packets.firstIndex(where: { $0.packetId == packet.packetId }) {
                packets[idx] = packet
            } else {
                packets.insert(packet, at: 0)
            }
            setBanner("Opened \(url.lastPathComponent) via \(bladeDisplayName(for: packet.bladeId)).", isError: false)
            await loadPacketDetails(for: packet)
        } catch {
            setBanner("Open failed: \(Self.formatError(error))", isError: true)
        }
    }

    func pinNote() async {
        guard let packet = activePacket else { return }
        let note = composerNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { return }
        let fallbackAnchor = activeView?.overlays.first?.anchor ?? "ext:\(packet.bladeId):root"
        let anchor = selectedAnchor.isEmpty ? fallbackAnchor : selectedAnchor
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .mark,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    revisionId: packet.revisionId,
                    anchor: anchor,
                    note: note
                )
            )
            guard receipt.ok else {
                setBanner(receipt.message, isError: true)
                return
            }
            composerNote = ""
            if let chip = receipt.anchorChip,
               let data = try? JSONEncoder().encode(chip),
               let text = String(data: data, encoding: .utf8) {
                lastChipJSON = text
            }
            setBanner("Pinned anchor on \(anchor).", isError: false)
            await loadPacketDetails(for: packet)
        } catch {
            setBanner("Pin failed: \(Self.formatError(error))", isError: true)
        }
    }

    func previewPatch() async {
        guard let packet = activePacket else { return }
        guard let path = sourcePathsByOutputId[packet.outputId] else {
            setBanner("Re-open the source file to generate a dry-run patch preview.", isError: true)
            return
        }
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .patchPreview,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    bladeId: packet.bladeId,
                    path: path,
                    anchor: selectedAnchor.isEmpty ? nil : selectedAnchor,
                    dryRun: true,
                    baseDigest: packet.sourceRef.digest
                )
            )
            guard receipt.ok, let patch = receipt.patch else {
                setBanner(receipt.message.isEmpty ? "Patch preview unavailable." : receipt.message, isError: true)
                return
            }
            pendingPatch = patch
            showPatchSheet = true
        } catch {
            setBanner("Patch preview failed: \(Self.formatError(error))", isError: true)
        }
    }

    func commitPendingPatch() async {
        guard let packet = activePacket, let patch = pendingPatch else { return }
        guard let path = sourcePathsByOutputId[packet.outputId] else {
            setBanner("Original source path unavailable for CAS commit.", isError: true)
            return
        }
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .patch,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    bladeId: packet.bladeId,
                    path: path,
                    anchor: patch.anchorUri.isEmpty ? nil : patch.anchorUri,
                    dryRun: false,
                    confirm: true,
                    baseDigest: patch.baseDigest,
                    patchOp: patch.opName
                )
            )
            guard receipt.ok else {
                setBanner(receipt.message, isError: true)
                return
            }
            showPatchSheet = false
            pendingPatch = nil
            setBanner(receipt.message.isEmpty ? "Staged immutable CAS candidate patch (source untouched)." : receipt.message, isError: false)
            await loadPacketDetails(for: packet)
        } catch {
            setBanner("CAS commit failed: \(Self.formatError(error))", isError: true)
        }
    }

    func recordDecision(_ op: ReviewV2Op) async {
        guard let packet = activePacket else { return }
        let note = composerNote.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: op,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    revisionId: packet.revisionId,
                    note: note.isEmpty ? nil : note
                )
            )
            guard receipt.ok else {
                setBanner(receipt.message, isError: true)
                return
            }
            if !note.isEmpty { composerNote = "" }
            setBanner(receipt.message, isError: false)
            await loadPacketDetails(for: packet)
        } catch {
            setBanner("Decision failed: \(Self.formatError(error))", isError: true)
        }
    }

    func promoteScar() async {
        guard let packet = activePacket else { return }
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .promoteScar,
                    outputId: packet.outputId,
                    issueId: anchors.first?.anchorId,
                    bladeId: packet.bladeId,
                    note: scarRationale.isEmpty ? "Promoted from Artifacts lens" : scarRationale,
                    ruleTier: scarTier,
                    ruleId: scarRuleId.isEmpty ? nil : scarRuleId,
                    detect: scarDetectPattern.isEmpty ? nil : scarDetectPattern,
                    rationale: scarRationale.isEmpty ? nil : scarRationale,
                    projectRoot: projectRootURL?.path,
                    apply: true
                )
            )
            scarStatusText = receipt.message
            setBanner(receipt.message, isError: !receipt.ok)
            await loadPacketDetails(for: packet)
        } catch {
            let formatted = Self.formatError(error)
            scarStatusText = formatted
            setBanner("Scar promotion failed: \(formatted)", isError: true)
        }
    }

    func emitChip(anchor: String, excerpt: String, note: String?) {
        guard let packet = activePacket else { return }
        let chip = MochieAnchorChip(
            packetId: packet.packetId,
            revisionId: packet.revisionId,
            bladeId: packet.bladeId,
            anchor: anchor,
            excerpt: excerpt,
            note: note
        )
        if let data = try? JSONEncoder().encode(chip),
           let text = String(data: data, encoding: .utf8) {
            lastChipJSON = text
        }
    }

    private func clearActiveDetails() {
        activeView = nil
        anchors = []
        decisions = []
        patches = []
        scars = []
        selectedAnchor = ""
    }

    private func setBanner(_ message: String, isError: Bool) {
        statusBanner = message
        statusIsError = isError
        errorStateStore?.mirrorGUIError(
            action: "universal-review.bannerError",
            message: isError ? message : nil
        )
    }

    private static func formatError(_ error: Error) -> String {
        let presentation = FaberErrorCatalog.describe(error)
        if let remediation = presentation.remediation, !remediation.isEmpty {
            return "\(presentation.summary) \(remediation)"
        }
        return presentation.summary
    }

    private func loadLocalBundledBlades(projectRoot: String?) async -> [BladeManifestV1] {
        if let localBladesFallbackProvider {
            return await localBladesFallbackProvider(projectRoot)
        }
        return await Task.detached(priority: .userInitiated) {
            BladeRegistry().discover(projectRoot: projectRoot.map { URL(fileURLWithPath: $0) }).map(\.manifest)
        }.value
    }

    private func execute(_ request: ReviewV2Request) async throws -> ReviewV2Receipt {
        // Fast-path when no daemon socket exists or after a recent offline probe,
        // avoiding multi-second timeout stalls on sequential RPCs.
        let shouldTryDaemon = !transport.usesLiveDaemonSocket || (transport.controlSocketExists && Date() >= daemonOfflineUntil)

        if shouldTryDaemon {
            do {
                let receipt = try await transport.reviewV2(request)
                if receipt.code != "unsupported" {
                    daemonOfflineUntil = .distantPast
                    engineSource = .daemon
                    return receipt
                }
            } catch {
                daemonOfflineUntil = Date().addingTimeInterval(10)
            }
        }

        // Single-writer discipline: never open a writable SQLite connection from Faber.app.
        if request.op == .blades {
            let blades = await loadLocalBundledBlades(projectRoot: request.projectRoot)
            engineSource = .readOnlyProjection
            return ReviewV2Receipt(blades: blades)
        }
        guard request.op.isReadOnly else {
            engineSource = .unavailable
            return .failure("daemonRequired", "Start faberd to mutate review artifacts.")
        }
        let localReceipt = try await Task.detached(priority: .userInitiated) {
            let paths = DaemonPaths.standard
            guard FileManager.default.fileExists(atPath: paths.databaseURL.path) else {
                return request.op == .list
                    ? ReviewV2Receipt(packets: [])
                    : .failure("gap", "No review database found. Start faberd first.")
            }
            let ledger = try SQLiteLedger(url: paths.databaseURL, readOnly: true)
            let artifacts = ArtifactStore(root: paths.artifactsURL)
            return ReviewV2Engine(ledger: ledger, artifacts: artifacts).run(request)
        }.value
        engineSource = .readOnlyProjection
        return localReceipt
    }
}

/// Pure declarative SwiftUI renderer for live `review-view.v1` Universal Artifact Reviewer packets
/// backed by `ReviewV2Engine` / daemon `review.v2.run` RPCs. Zero hardcoded fixtures.
struct UniversalReviewView: View {
    @State private var model: UniversalReviewModel

    init(transport: any FaberReviewV2Transport, projectRootURL: URL? = nil) {
        _model = State(initialValue: UniversalReviewModel(transport: transport, projectRootURL: projectRootURL))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if model.packets.isEmpty {
                emptyStateView
            } else {
                packetPickerBar
                Divider()
                ScrollView(.vertical) {
                    if let packet = model.activePacket {
                        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceLG) {
                            packetHeader(packet)
                            metricsStrip(packet)
                            if let view = model.activeView {
                                surfaceRenderer(view)
                            } else {
                                missingViewNotice(packet)
                            }
                            overlaysAndAnchorsSection(packet)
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
                Divider()
                if let packet = model.activePacket {
                    actionDock(packet)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task {
            await model.refreshAll()
        }
        .fileImporter(
            isPresented: $model.isShowingImporter,
            allowedContentTypes: [.item, .folder],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                Task { await model.openArtifact(at: url) }
            }
        }
        .sheet(isPresented: $model.showPatchSheet) {
            patchPreviewSheet
                .frame(
                    minWidth: WorkbenchMetrics.universalSheetMinWidth,
                    idealWidth: WorkbenchMetrics.universalSheetIdealWidth,
                    minHeight: WorkbenchMetrics.universalSheetMinHeight,
                    idealHeight: WorkbenchMetrics.universalSheetIdealHeight
                )
        }
        .sheet(isPresented: $model.showScarSheet) {
            scarPromotionSheet
                .frame(
                    minWidth: WorkbenchMetrics.universalSheetMinWidth,
                    idealWidth: WorkbenchMetrics.universalSheetIdealWidth,
                    minHeight: WorkbenchMetrics.universalSheetMinHeight,
                    idealHeight: WorkbenchMetrics.universalSheetIdealHeight
                )
        }
    }

    // MARK: - Top Header Bar

    private var headerBar: some View {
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

    private var emptyStateView: some View {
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

    private var registeredBladesGrid: some View {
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

    private func bladeMetadataLine(_ blade: BladeManifestV1) -> String {
        let tier = blade.uiTier?.rawValue ?? "tier0_ir"
        return "\(blade.version) · \(tier)"
    }

    // MARK: - Live Packet Picker

    private var packetPickerBar: some View {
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

    private func packetHeader(_ packet: ReviewPacketV2) -> some View {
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
            statusBadge(model.checkStatus(for: packet))
        }
    }

    private func metricsStrip(_ packet: ReviewPacketV2) -> some View {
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

        return HStack(spacing: WorkbenchMetrics.spaceMD) {
            ForEach(metrics) { metric in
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

    private func missingViewNotice(_ packet: ReviewPacketV2) -> some View {
        ContentUnavailableView(
            "Blade Render Unavailable",
            systemImage: model.symbolName(for: packet.bladeId),
            description: Text("Source blob \(packet.sourceRef.digest.prefix(WorkbenchMetrics.shaPrefixLength))… is recorded in the ledger, but the blade did not return view items.")
        )
        .frame(maxWidth: .infinity)
        .padding(.vertical, WorkbenchMetrics.spaceLG)
    }

    @ViewBuilder
    private func surfaceRenderer(_ view: ReviewViewIR) -> some View {
        if view.items.isEmpty {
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

    private func documentSurface(_ items: [[String: JSONValue]]) -> some View {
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

    private func diffHunksSurface(_ items: [[String: JSONValue]]) -> some View {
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

    private func iconLayersSurface(_ items: [[String: JSONValue]]) -> some View {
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

    private func timelineSurface(_ items: [[String: JSONValue]], label: String) -> some View {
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

    private func waveformSurface(_ view: ReviewViewIR) -> some View {
        let peaks: [Double] = view.items.compactMap { Self.double($0["peak"]) }
        return VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            if !peaks.isEmpty {
                HStack(alignment: .bottom, spacing: WorkbenchMetrics.spaceXS) {
                    ForEach(Array(peaks.enumerated()), id: \.offset) { _, peak in
                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusXS)
                            .fill(Color.accentColor)
                            .frame(maxWidth: .infinity)
                            .frame(height: max(WorkbenchMetrics.spaceXS, CGFloat(min(1, max(0, peak))) * WorkbenchMetrics.universalWaveformHeight))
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

    private func genericItemsSurface(_ items: [[String: JSONValue]]) -> some View {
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

    private func overlaysAndAnchorsSection(_ packet: ReviewPacketV2) -> some View {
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

    private func anchorRow(anchor: String, label: String, detail: String?, severity: String) -> some View {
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

    private var historySection: some View {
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
        .background(
            Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity),
            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
        )
    }

    private func statusBannerView(_ text: String, isError: Bool) -> some View {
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

    private func actionDock(_ packet: ReviewPacketV2) -> some View {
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
            if let patch = model.pendingPatch {
                Text("Base Digest: \(patch.baseDigest.prefix(WorkbenchMetrics.shaPrefixLength))…")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text(patch.previewSummary)
                    .font(.callout)
                if let snippet = patch.afterSnippet {
                    ScrollView {
                        HStack(spacing: 0) {
                            Text(snippet)
                                .font(.caption.monospaced())
                            Spacer(minLength: 0)
                        }
                        .padding(WorkbenchMetrics.spaceSM)
                        .background(
                            Color.green.opacity(WorkbenchMetrics.warningFillOpacity),
                            in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                        )
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel") { model.showPatchSheet = false }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button("Commit to CAS Candidate") {
                    Task { await model.commitPendingPatch() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.pendingPatch == nil)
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
                Picker("Rule Tier", selection: $model.scarTier) {
                    Text("Project Rule (.faber/scars/)").tag("project_rule")
                    Text("Spec Rule (official citation)").tag("spec_rule")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if let packet = model.activePacket {
                Text("Originating Blade: \(model.bladeDisplayName(for: packet.bladeId))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField("Rule ID (optional)", text: $model.scarRuleId)
                .textFieldStyle(.roundedBorder)
            TextField("Detection pattern (optional regex)", text: $model.scarDetectPattern)
                .textFieldStyle(.roundedBorder)
            TextField("Rationale / producer invariant…", text: $model.scarRationale, axis: .vertical)
                .lineLimit(WorkbenchMetrics.compactLineLimit...WorkbenchMetrics.detailLineLimit)
                .textFieldStyle(.roundedBorder)
            if let scarStatusText = model.scarStatusText {
                Text(scarStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Close") { model.showScarSheet = false }
                    .buttonStyle(.bordered)
                Spacer(minLength: 0)
                Button("Submit to Stage B") {
                    Task { await model.promoteScar() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(WorkbenchMetrics.spaceXL)
    }

    // MARK: - Helpers

    private func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") { return Color.green.opacity(WorkbenchMetrics.warningFillOpacity) }
        if line.hasPrefix("-") { return Color.red.opacity(WorkbenchMetrics.errorFillOpacity) }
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

    private static func string(_ value: JSONValue?) -> String? {
        if case .string(let s) = value { return s }
        return nil
    }

    private static func int(_ value: JSONValue?) -> Int? {
        switch value {
        case .integer(let n): Int(n)
        case .unsigned(let n): Int(n)
        case .number(let n): Int(n)
        default: nil
        }
    }

    private static func double(_ value: JSONValue?) -> Double? {
        switch value {
        case .number(let n): n
        case .integer(let n): Double(n)
        case .unsigned(let n): Double(n)
        default: nil
        }
    }

    private static func stringArray(_ value: JSONValue?) -> [String] {
        guard case .array(let arr) = value else { return [] }
        return arr.compactMap { if case .string(let s) = $0 { return s } else { return nil } }
    }
}
