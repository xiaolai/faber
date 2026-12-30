import FaberPluginHostUI
import FaberProtocol
import Foundation
import ImageIO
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

/// CAS-backed decoded image state for the declarative `"image"` review surface.
enum UniversalReviewImageState: Equatable, Sendable {
    case idle
    case loading(digest: String)
    case loaded(digest: String, width: Int, height: Int, data: Data)
    case unavailable(digest: String, reason: String)
}

struct FrozenPatchPreview: Equatable, Sendable {
    let packetId: String
    let outputId: String
    let revisionId: String
    let bladeId: String
    let sourcePath: String
    let stagedAnchorKey: String
    let patch: ReviewPatchRecord
    let opName: String
    let params: [String: JSONValue]?
    let operationId: String
}

enum UniversalReviewSidebarFilter: String, CaseIterable, Identifiable, Sendable {
    case all
    case attention

    var id: String { rawValue }
}

enum UniversalReviewSection: String, Equatable, Sendable {
    case packetHeader
    case metricsStrip
    case surfaceHero
    case checkFindings
    case inspectorSummary
    case bladeActions
    case anchoredNotes
    case surfaceItems
}

/// View model backing `UniversalReviewView` (`⌘5` Artifacts lens).
/// Queries real `review.v2` RPCs through `faberd` (sole SQLite writer) and falls back
/// strictly through `FaberReviewFallbackProviding` without importing `FaberDaemonCore` or `FaberRuntime`.
@Observable
@MainActor
final class UniversalReviewModel {
    static let supportedInspectorFieldKinds: Set<String> = [
        "text", "number", "boolean", "enum", "color", "badge", "anchor", "path",
    ]
    static let maxInspectorImageBytes = 16 * 1024 * 1024
    static let defaultInlineFindingsLimit = 20

    let transport: any FaberReviewV2Transport
    let projectRootURL: URL?

    var engineSource: UniversalReviewEngineSource = .loading
    var blades: [BladeManifestV1] = []
    var packets: [ReviewPacketV2] = []
    var sidebarFilter: UniversalReviewSidebarFilter = .all
    var attentionQueue: ReviewAttentionQueueV2?
    var selectedPacketId: String?
    private(set) var pinnedSelectedPacket: ReviewPacketV2?
    var activeView: ReviewViewIR?
    var anchors: [ReviewAnchorRecord] = []
    var decisions: [ReviewDecisionRecord] = []
    var patches: [ReviewPatchRecord] = []
    var scars: [ReviewScarRecord] = []
    var isRawItemsExpanded: Bool = false
    var showTracePopover: Bool = false
    var isLoadingTrace: Bool = false
    var activeTrace: ReviewTraceV2?
    var traceError: String?
    private var traceRequestGeneration: UInt64 = 0

    var selectedAnchor: String = ""
    var composerNote: String = ""
    var isLoading: Bool = false
    enum ActiveReviewSheet: String, Identifiable, Equatable, Sendable {
        case patchPreview
        case scarPromotion

        var id: String { rawValue }
    }

    var isShowingImporter: Bool = false
    var activeSheet: ActiveReviewSheet?
    var showPatchSheet: Bool {
        get { activeSheet == .patchPreview }
        set {
            if newValue {
                activeSheet = .patchPreview
            } else if activeSheet == .patchPreview {
                activeSheet = nil
            }
        }
    }
    var showScarSheet: Bool {
        get { activeSheet == .scarPromotion }
        set {
            if newValue {
                activeSheet = .scarPromotion
            } else if activeSheet == .scarPromotion {
                activeSheet = nil
            }
        }
    }
    var scarTier: String = "project_rule"
    var scarRuleId: String = ""
    var scarDetectPattern: String = ""
    var scarRationale: String = ""
    var scarStatusText: String?
    var pendingPatch: ReviewPatchRecord?
    var pendingFrozenPreview: FrozenPatchPreview?
    var pendingActionOp: String?
    var pendingDestructiveAction: BladeActionDescriptor?
    var showDestructiveConfirmAlert: Bool = false
    var stagedPatchParamsByAnchor: [String: [String: JSONValue]] = [:]
    var stagedPatchParams: [String: JSONValue] {
        get { stagedPatchParamsByAnchor[selectedAnchor] ?? [:] }
        set {
            if newValue.isEmpty {
                stagedPatchParamsByAnchor.removeValue(forKey: selectedAnchor)
            } else {
                stagedPatchParamsByAnchor[selectedAnchor] = newValue
            }
        }
    }
    var findingsSeverityFilter: String = "all"
    var showAllFindings: Bool = false
    var imageActualSize: Bool = false
    private var cachedDecodedImage: (digest: String, image: CGImage)?
    var imageState: UniversalReviewImageState = .idle {
        didSet {
            if case .loaded(let loadedDigest, _, _, _) = imageState {
                if cachedDecodedImage?.digest != loadedDigest {
                    cachedDecodedImage = nil
                }
            } else {
                cachedDecodedImage = nil
            }
        }
    }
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
    private var sourcePathPersistGenerations: [String: UInt64] = [:]
    private var sourcePathPersistInFlight: Set<String> = []
    private let sourcePathsStoreURL: URL
    private let hasExplicitSourcePathsStoreURL: Bool
    private let errorStateStore: (any FaberGUIErrorMirroring)?
    private let fallbackProvider: (any FaberReviewFallbackProviding)?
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
        errorStateStore: (any FaberGUIErrorMirroring)? = nil,
        fallbackProvider: (any FaberReviewFallbackProviding)? = nil
    ) {
        self.transport = transport
        self.projectRootURL = projectRootURL
        self.localBladesFallbackProvider = localBladesFallbackProvider
        self.fallbackProvider = fallbackProvider
        let resolvedStore = sourcePathsStoreURL ?? fallbackProvider?.defaultSourcePathsStoreURL ?? Self.defaultSourcePathsStoreURL
        self.hasExplicitSourcePathsStoreURL = (sourcePathsStoreURL != nil)
        self.sourcePathsStoreURL = resolvedStore.standardizedFileURL
        self.errorStateStore = errorStateStore
        self.sourcePathsByOutputId = Self.loadSourcePaths(
            from: self.sourcePathsStoreURL,
            fallbackProvider: fallbackProvider
        )
    }

    private static func validatedSourcePathsMap(_ candidate: [String: String]) -> [String: String]? {
        guard candidate.count <= maxSourcePathEntries else { return nil }
        guard candidate.allSatisfy({ isValidSourcePathEntry(outputId: $0.key, path: $0.value) }) else {
            return nil
        }
        return candidate
    }

    private static func loadSourcePaths(from url: URL, fallbackProvider: (any FaberReviewFallbackProviding)?) -> [String: String] {
        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: url,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        if let stored = try? store.withLock(exclusive: false, {
            guard let data = try store.readDataUnlocked(maxBytes: maxSourcePathsStoreBytes) else {
                return [String: String]?.none
            }
            let decoded = try JSONDecoder().decode([String: String].self, from: data)
            guard let valid = validatedSourcePathsMap(decoded) else { return [String: String]?.some([:]) }
            return valid
        }) {
            return stored
        }
        if FileManager.default.fileExists(atPath: url.path) {
            return [:]
        }
        guard let fallback = fallbackProvider?.loadSourcePaths(),
              let valid = validatedSourcePathsMap(fallback) else {
            return [:]
        }
        return valid
    }

    private static let maxSourcePathEntries = 1024
    private static let maxSourcePathBytes = 4096
    private static let maxSourcePathsStoreBytes = 2 * 1024 * 1024

    private static func isValidSourcePathEntry(outputId: String, path: String) -> Bool {
        let tid = outputId.trimmingCharacters(in: .whitespacesAndNewlines)
        let tpath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        return !tid.isEmpty && tid.utf8.count <= 256 && !tid.utf8.contains(0)
            && !tpath.isEmpty && tpath.utf8.count <= maxSourcePathBytes
            && tpath.hasPrefix("/") && !tpath.utf8.contains(0)
            && !tpath.split(separator: "/").contains("..")
    }

    private func persistSourcePath(outputId: String, path: String) async {
        let nextGen = (sourcePathPersistGenerations[outputId] ?? 0) &+ 1
        sourcePathPersistGenerations[outputId] = nextGen
        sourcePathPersistInFlight.insert(outputId)
        defer {
            if sourcePathPersistGenerations[outputId] == nextGen {
                sourcePathPersistInFlight.remove(outputId)
            }
        }

        // 1. Daemon-authoritative path: write via faberd RPC first; never pre-write ahead of faberd.
        if transport.usesLiveDaemonSocket && transport.controlSocketExists {
            do {
                if let remoteMap = try await transport.persistSourcePath(outputId: outputId, path: path) {
                    guard self.sourcePathPersistGenerations[outputId] == nextGen else { return }
                    var replaced = remoteMap
                    for key in self.sourcePathPersistInFlight where key != outputId {
                        if let inFlightValue = self.sourcePathsByOutputId[key] {
                            replaced[key] = inFlightValue
                        }
                    }
                    self.sourcePathsByOutputId = replaced
                    return
                }
            } catch {
                // Fall through to bounded local fallback only when daemon RPC is genuinely unreachable.
                lastError = "faberd source-path RPC unavailable; using bounded local store (\(Self.formatError(error)))."
            }
        }

        // 2. Offline / isolated fallback: enforce the same validation, 1,024-entry, and 2 MiB caps.
        guard Self.isValidSourcePathEntry(outputId: outputId, path: path) else {
            let msg = "Rejected invalid source path mapping."
            lastError = msg
            setBanner(msg, isError: true)
            return
        }
        if let fallbackProvider, !hasExplicitSourcePathsStoreURL {
            do {
                let merged = try fallbackProvider.persistSourcePath(outputId: outputId, path: path)
                guard self.sourcePathPersistGenerations[outputId] == nextGen else { return }
                self.sourcePathsByOutputId = merged
            } catch {
                let formatted = Self.formatError(error)
                lastError = "Could not persist source path mapping: \(formatted)"
                setBanner("Opened locally, but failed to persist source path mapping: \(formatted)", isError: true)
            }
            return
        }

        let store = AtomicLockedJSONStore<[String: String]>(
            fileURL: sourcePathsStoreURL,
            mode: 0o600,
            directoryMode: 0o700,
            withoutEscapingSlashes: true
        )
        do {
            let merged: [String: String] = try store.withLock(exclusive: true) {
                var current: [String: String]
                if let data = try store.readDataUnlocked(maxBytes: Self.maxSourcePathsStoreBytes) {
                    current = try JSONDecoder().decode([String: String].self, from: data)
                } else {
                    current = [:]
                }
                if current[outputId] == nil && current.count >= Self.maxSourcePathEntries {
                    throw AtomicStoreError.corruptState("Source paths store reached entry cap (\(Self.maxSourcePathEntries)).")
                }
                current[outputId] = path
                let encoded = try store.encode(current)
                guard encoded.count <= Self.maxSourcePathsStoreBytes else {
                    throw AtomicStoreError.corruptState("Source paths store exceeds \(Self.maxSourcePathsStoreBytes) byte limit.")
                }
                try store.writeDataUnlocked(encoded)
                return current
            }
            guard self.sourcePathPersistGenerations[outputId] == nextGen else { return }
            sourcePathsByOutputId = merged
        } catch {
            let formatted = Self.formatError(error)
            lastError = "Could not persist source path mapping: \(formatted)"
            setBanner("Opened locally, but failed to persist source path mapping: \(formatted)", isError: true)
        }
    }

    var activePacket: ReviewPacketV2? {
        if let id = selectedPacketId {
            if let inList = packets.first(where: { $0.packetId == id }) {
                return inList
            }
            if let inAttention = attentionQueue?.items.first(where: { $0.packet.packetId == id })?.packet {
                return inAttention
            }
            if let pinned = pinnedSelectedPacket, pinned.packetId == id {
                return pinned
            }
        }
        return packets.first ?? attentionQueue?.items.first?.packet
    }

    var attentionCount: Int {
        attentionQueue?.attentionCount ?? 0
    }

    var displayedPackets: [ReviewPacketV2] {
        switch sidebarFilter {
        case .all:
            return packets
        case .attention:
            return attentionQueue?.items.map(\.packet) ?? []
        }
    }

    func attentionItem(for packetId: String) -> ReviewAttentionItemV2? {
        attentionQueue?.items.first { $0.packet.packetId == packetId }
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

    // MARK: - Findings

    func allFindings(for packet: ReviewPacketV2) -> [ReviewFindingV2] {
        ReviewFindingV2.disambiguated(packet.checkReceipts.flatMap(\.findings))
    }

    func findingsTruncated(for packet: ReviewPacketV2) -> Bool {
        packet.checkReceipts.contains(where: { $0.truncated == true })
    }

    func filteredFindings(for packet: ReviewPacketV2) -> [ReviewFindingV2] {
        let all = allFindings(for: packet)
        switch findingsSeverityFilter {
        case "blocking":
            return all.filter { $0.severity.lowercased() == "blocking" }
        case "advisory":
            return all.filter { $0.severity.lowercased() != "blocking" }
        default:
            return all
        }
    }

    func visibleFindings(for packet: ReviewPacketV2) -> [ReviewFindingV2] {
        let filtered = filteredFindings(for: packet)
        guard !showAllFindings, filtered.count > Self.defaultInlineFindingsLimit else {
            return filtered
        }
        return Array(filtered.prefix(Self.defaultInlineFindingsLimit))
    }

    func cachedImage(forDigest digest: String) -> CGImage? {
        guard let cachedDecodedImage, cachedDecodedImage.digest == digest else {
            return nil
        }
        return cachedDecodedImage.image
    }

    // MARK: - Declarative Inspector Schema

    func inspectorFieldDiagnostic(for field: BladeInspectorField) -> String? {
        guard Self.supportedInspectorFieldKinds.contains(field.kind) else {
            return "Unsupported field kind: \(field.kind)"
        }
        if let minVal = field.min, !minVal.isFinite {
            return "Invalid non-finite min bound for '\(field.key)'."
        }
        if let maxVal = field.max, !maxVal.isFinite {
            return "Invalid non-finite max bound for '\(field.key)'."
        }
        if let minVal = field.min, let maxVal = field.max, minVal > maxVal {
            return "Invalid slider range (\(minVal) > \(maxVal)) for '\(field.key)'."
        }
        return nil
    }

    static func safeSliderRange(min minBound: Double?, max maxBound: Double?, current: Double?) -> ClosedRange<Double>? {
        if let minBound, !minBound.isFinite { return nil }
        if let maxBound, !maxBound.isFinite { return nil }
        if let minBound, let maxBound, minBound >= maxBound { return nil }
        let safeCurrent = (current?.isFinite == true) ? current : nil
        let lo: Double
        let hi: Double
        if let minBound, let maxBound {
            lo = minBound
            hi = maxBound
        } else if let maxBound {
            lo = min(0, maxBound, safeCurrent ?? maxBound)
            hi = maxBound
        } else if let minBound {
            lo = minBound
            hi = max(minBound + 100, safeCurrent ?? (minBound + 100))
        } else {
            let base = safeCurrent ?? 0
            lo = min(0, base)
            hi = max(lo + 100, base)
        }
        guard lo.isFinite, hi.isFinite, lo < hi else { return nil }
        return lo...hi
    }

    func activeInspectorItem(for view: ReviewViewIR?) -> [String: JSONValue]? {
        guard let view else { return nil }
        if !selectedAnchor.isEmpty,
           let matched = view.items.first(where: { Self.jsonString($0["anchor"]) == selectedAnchor }) {
            return matched
        }
        return view.items.first
    }

    func resolvedInspectorValue(for field: BladeInspectorField, packet: ReviewPacketV2) -> JSONValue? {
        if let staged = stagedPatchParams[field.key] {
            return staged
        }
        if let item = activeInspectorItem(for: activeView), let direct = item[field.key] {
            return direct
        }
        if let metric = activeView?.metrics.first(where: { $0.id == field.key }) {
            return .string(metric.value)
        }
        switch field.key {
        case "status":
            return .string(checkStatus(for: packet).rawValue)
        case "title":
            return .string(activeView?.title ?? packet.sourceTitle ?? packet.packetId)
        case "digest", "sourceDigest":
            return .string(packet.sourceRef.digest)
        case "mediaType":
            return .string(packet.sourceRef.mediaType)
        case "bytes":
            return .integer(Int64(packet.sourceRef.bytes))
        case "path", "sourcePath":
            return sourcePathsByOutputId[packet.outputId].map(JSONValue.string)
        case "anchor":
            let value = selectedAnchor.isEmpty ? activeView?.overlays.first?.anchor : selectedAnchor
            return value.map(JSONValue.string)
        default:
            return nil
        }
    }

    @discardableResult
    func stageInspectorValue(_ value: JSONValue, for field: BladeInspectorField) -> String? {
        if let diag = inspectorFieldDiagnostic(for: field) {
            return diag
        }
        guard field.readOnly == false else {
            return "Field '\(field.key)' is read-only."
        }
        if field.kind == "number", let numeric = Self.jsonDouble(value) {
            var clamped = numeric
            if let minVal = field.min { clamped = max(minVal, clamped) }
            if let maxVal = field.max { clamped = min(maxVal, clamped) }
            stagedPatchParams[field.key] = .number(clamped)
            return nil
        }
        stagedPatchParams[field.key] = value
        return nil
    }

    func clearStagedPatchParams() {
        stagedPatchParamsByAnchor.removeValue(forKey: selectedAnchor)
    }

    // MARK: - Declarative Actions (INV_ZERO_SILENT_MUTATION)

    func triggerAction(_ action: BladeActionDescriptor) async {
        guard let packet = activePacket else { return }
        if action.destructive == true {
            pendingDestructiveAction = action
            showDestructiveConfirmAlert = true
            return
        }
        await performAction(action, packet: packet, confirmedDestructive: false)
    }

    func confirmDestructiveAction() async {
        guard let action = pendingDestructiveAction else { return }
        showDestructiveConfirmAlert = false
        pendingDestructiveAction = nil
        guard let packet = activePacket else { return }
        await performAction(action, packet: packet, confirmedDestructive: true)
    }

    func cancelDestructiveAction() {
        showDestructiveConfirmAlert = false
        pendingDestructiveAction = nil
    }

    private func performAction(
        _ action: BladeActionDescriptor,
        packet: ReviewPacketV2,
        confirmedDestructive: Bool
    ) async {
        switch action.hook {
        case "edit":
            let opName = Self.inferredPatchOp(from: action)
            await previewPatch(
                patchOp: opName,
                extraParams: stagedPatchParams
            )
        case "scar":
            scarStatusText = nil
            showScarSheet = true
        case "inspect", "render", "match":
            await executeReadOnlyBladeAction(action, packet: packet)
        default:
            setBanner("Unsupported action hook '\(action.hook)' on '\(action.label)'.", isError: true)
        }
    }

    private static func inferredPatchOp(from action: BladeActionDescriptor) -> String {
        // Preserve canonical action IDs (e.g. `icon.set-scale`, `icon.set-opacity`) verbatim.
        action.id
    }

    // MARK: - CAS-Backed Image Loading

    static func imageDigest(for view: ReviewViewIR, packet: ReviewPacketV2) -> String? {
        for item in view.items {
            if let d = jsonString(item["digest"]), d.wholeMatch(of: /[a-f0-9]{64}/) != nil {
                return d
            }
        }
        if packet.sourceRef.digest.wholeMatch(of: /[a-f0-9]{64}/) != nil {
            return packet.sourceRef.digest
        }
        return nil
    }

    static func decodeImageDimensions(from data: Data) -> (width: Int, height: Int, image: CGImage)? {
        guard data.count <= maxInspectorImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return (cgImage.width, cgImage.height, cgImage)
    }

    func executeReadOnlyBladeAction(_ action: BladeActionDescriptor, packet: ReviewPacketV2) async {
        let requestedPacketId = packet.packetId
        let verifiedPath = verifiedLocalSourcePath(for: packet)
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .packet,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    path: verifiedPath,
                    projectRoot: projectRootURL?.path,
                    viewMode: action.hook == "render" ? activeView?.compareMode : nil,
                    actionHook: action.hook,
                    actionId: action.id
                )
            )
            guard activePacket?.packetId == requestedPacketId else { return }
            guard receipt.ok else {
                let msg = receipt.message.isEmpty ? "Action '\(action.label)' failed." : receipt.message
                lastError = msg
                setBanner(msg, isError: true)
                return
            }
            if let updated = receipt.packet,
               let idx = packets.firstIndex(where: { $0.packetId == updated.packetId }) {
                packets[idx] = updated
            }
            if action.hook == "render" {
                guard let liveView = receipt.view else {
                    let msg = "Action '\(action.label)' returned no rendered view IR."
                    lastError = msg
                    setBanner(msg, isError: true)
                    return
                }
                activeView = liveView
                await loadActiveImageIfNeeded()
                guard activePacket?.packetId == requestedPacketId else { return }
            } else if let view = receipt.view, activeView == nil {
                activeView = view
                await loadActiveImageIfNeeded()
                guard activePacket?.packetId == requestedPacketId else { return }
            }
            anchors = receipt.anchors
            decisions = receipt.decisions
            patches = receipt.patches
            scars = receipt.scars
            let detail = receipt.message.isEmpty
                ? "Executed \(action.hook) action '\(action.label)'."
                : receipt.message
            lastError = nil
            setBanner(detail, isError: false)
        } catch {
            guard activePacket?.packetId == requestedPacketId else { return }
            let msg = "Action '\(action.label)' failed: \(Self.formatError(error))"
            lastError = msg
            setBanner(msg, isError: true)
        }
    }

    /// Delegates local source path and bundle digest verification out of SwiftUI into `faberd`/core.
    func verifiedLocalSourcePath(for packet: ReviewPacketV2) -> String? {
        let candidate = sourcePathsByOutputId[packet.outputId]
        guard let candidate else { return nil }
        let isBundle = packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" })
        return fallbackProvider?.verifyLocalSourcePath(
            outputId: packet.outputId,
            sourceDigest: packet.sourceRef.digest,
            sourceBytes: packet.sourceRef.bytes,
            isBundle: isBundle,
            candidatePath: candidate
        )
    }

    func verifiedLocalSourcePathAsync(for packet: ReviewPacketV2) async -> String? {
        let candidate = sourcePathsByOutputId[packet.outputId]
        let isBundle = packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" })
        if transport.usesLiveDaemonSocket && transport.controlSocketExists,
           let verified = try? await transport.verifyLocalSourcePath(
               outputId: packet.outputId,
               sourceDigest: packet.sourceRef.digest,
               sourceBytes: packet.sourceRef.bytes,
               isBundle: isBundle,
               candidatePath: candidate
           ) {
            return verified
        }
        return verifiedLocalSourcePath(for: packet)
    }

    /// Computes the rendered aspect-fit rectangle of `imageSize` inside `containerSize`.
    static func fittedImageRect(imageSize: CGSize, in containerSize: CGSize) -> CGRect {
        guard imageSize.width.isFinite, imageSize.height.isFinite,
              containerSize.width.isFinite, containerSize.height.isFinite,
              imageSize.width > 0, imageSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let scale = min(containerSize.width / imageSize.width, containerSize.height / imageSize.height)
        let fittedWidth = imageSize.width * scale
        let fittedHeight = imageSize.height * scale
        return CGRect(
            x: (containerSize.width - fittedWidth) / 2.0,
            y: (containerSize.height - fittedHeight) / 2.0,
            width: fittedWidth,
            height: fittedHeight
        )
    }

    /// Maps a normalized `0...1` overlay rect strictly into the fitted image rectangle.
    static func overlayFrame(normalizedRect: CGRect, fittedRect: CGRect) -> CGRect {
        CGRect(
            x: fittedRect.origin.x + normalizedRect.origin.x * fittedRect.width,
            y: fittedRect.origin.y + normalizedRect.origin.y * fittedRect.height,
            width: normalizedRect.width * fittedRect.width,
            height: normalizedRect.height * fittedRect.height
        )
    }

    /// Converts physical pixel dimensions into SwiftUI points for true Retina `1:1` pixel display.
    static func actualPixelPointSize(pixelWidth: Int, pixelHeight: Int, displayScale: CGFloat) -> CGSize {
        let safeScale = (displayScale.isFinite && displayScale > 0) ? displayScale : 1.0
        return CGSize(
            width: CGFloat(max(0, pixelWidth)) / safeScale,
            height: CGFloat(max(0, pixelHeight)) / safeScale
        )
    }

    /// Parses normalized `@x,y,w,h` coordinates embedded in rational anchor URIs (`0...1`).
    static func parseNormalizedRect(fromAnchor anchor: String) -> CGRect? {
        guard let atIdx = anchor.lastIndex(of: "@") else { return nil }
        let suffix = anchor[anchor.index(after: atIdx)...]
        let head = suffix.split(separator: "#", maxSplits: 1).first ?? suffix
        let parts = head.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 4 else { return nil }
        let (x, y, w, h) = (parts[0], parts[1], parts[2], parts[3])
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        let cx = max(0, min(1, x))
        let cy = max(0, min(1, y))
        let cw = max(0, min(1 - cx, w))
        let ch = max(0, min(1 - cy, h))
        guard cw > 0, ch > 0 else { return nil }
        return CGRect(x: cx, y: cy, width: cw, height: ch)
    }

    func loadActiveImageIfNeeded() async {
        guard let packet = activePacket,
              let view = activeView,
              view.surface == "image" else {
            imageState = .idle
            return
        }
        let expectedPacketId = packet.packetId
        guard let digest = Self.imageDigest(for: view, packet: packet) else {
            imageState = .unavailable(digest: "", reason: "Image view lacks a valid 64-character CAS SHA-256 digest.")
            return
        }
        if case .loaded(let loadedDigest, _, _, _) = imageState,
           loadedDigest == digest,
           cachedDecodedImage?.digest == digest {
            return
        }
        imageState = .loading(digest: digest)
        do {
            let data = try await fetchArtifactData(digest: digest)
            // Guard against stale async completion after switching packets/views.
            guard activePacket?.packetId == expectedPacketId,
                  let liveView = activeView,
                  Self.imageDigest(for: liveView, packet: activePacket!) == digest else {
                return
            }
            guard let data else {
                imageState = .unavailable(digest: digest, reason: "CAS blob \(digest.prefix(WorkbenchMetrics.shaPrefixLength))… unavailable from daemon or local store.")
                return
            }
            guard let decoded = Self.decodeImageDimensions(from: data) else {
                imageState = .unavailable(digest: digest, reason: "CAS blob \(digest.prefix(WorkbenchMetrics.shaPrefixLength))… could not be decoded as an image.")
                return
            }
            cachedDecodedImage = (digest: digest, image: decoded.image)
            imageState = .loaded(digest: digest, width: decoded.width, height: decoded.height, data: data)
        } catch {
            guard activePacket?.packetId == expectedPacketId else { return }
            imageState = .unavailable(digest: digest, reason: Self.formatError(error))
        }
    }

    func fetchArtifactData(digest: String) async throws -> Data? {
        guard digest.wholeMatch(of: /[a-f0-9]{64}/) != nil else { return nil }
        let shouldTryDaemon = !transport.usesLiveDaemonSocket || (transport.controlSocketExists && Date() >= daemonOfflineUntil)
        if shouldTryDaemon {
            if let remote = try? await transport.fetchArtifactData(digest: digest) {
                return remote
            }
        }
        return try await fallbackProvider?.fetchArtifactData(digest: digest)
    }

    // MARK: - Review v2 Operations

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
                if transport.usesLiveDaemonSocket && transport.controlSocketExists,
                   let remoteMap = try? await transport.loadSourcePaths() {
                    // Replace with daemon-authoritative map; only preserve actively in-flight local writes.
                    var replaced = remoteMap
                    for key in sourcePathPersistInFlight {
                        if let inFlightValue = sourcePathsByOutputId[key] {
                            replaced[key] = inFlightValue
                        }
                    }
                    sourcePathsByOutputId = replaced
                }
                packets = listReceipt.packets
                await refreshAttention()
                if let current = selectedPacketId,
                   !packets.contains(where: { $0.packetId == current }),
                   !(attentionQueue?.items.contains(where: { $0.packet.packetId == current }) ?? false),
                   pinnedSelectedPacket?.packetId != current {
                    selectedPacketId = packets.first?.packetId ?? attentionQueue?.items.first?.packet.packetId
                    pinnedSelectedPacket = nil
                } else if selectedPacketId == nil {
                    selectedPacketId = packets.first?.packetId ?? attentionQueue?.items.first?.packet.packetId
                    pinnedSelectedPacket = nil
                }
                if let active = activePacket {
                    await loadPacketDetails(for: active)
                } else {
                    clearActiveDetails()
                }
            } else {
                attentionQueue = nil
                lastError = listReceipt.message.isEmpty ? "Unable to list review packets." : listReceipt.message
                clearActiveDetails()
            }
        } catch {
            engineSource = .unavailable
            attentionQueue = nil
            lastError = Self.formatError(error)
            clearActiveDetails()
        }
    }

    func refreshAttention() async {
        do {
            let receipt = try await execute(ReviewV2Request(op: .attention))
            if receipt.ok, let queue = receipt.attention {
                attentionQueue = queue
            } else if !receipt.ok {
                attentionQueue = nil
            }
        } catch {
            attentionQueue = nil
        }
    }

    func openTrace(for packet: ReviewPacketV2? = nil) async {
        guard let target = packet ?? activePacket else { return }
        traceRequestGeneration &+= 1
        let requestGen = traceRequestGeneration
        showTracePopover = true
        isLoadingTrace = true
        activeTrace = nil
        traceError = nil
        defer {
            if traceRequestGeneration == requestGen {
                isLoadingTrace = false
            }
        }
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .trace,
                    outputId: target.outputId,
                    packetId: target.packetId
                )
            )
            guard traceRequestGeneration == requestGen else { return }
            if receipt.ok, let trace = receipt.trace {
                activeTrace = trace
                traceError = nil
            } else {
                activeTrace = nil
                traceError = receipt.message.isEmpty ? "Trace unavailable for \(target.packetId)." : receipt.message
            }
        } catch {
            guard traceRequestGeneration == requestGen else { return }
            activeTrace = nil
            traceError = Self.formatError(error)
        }
    }

    func selectPacket(_ packet: ReviewPacketV2) async {
        selectedPacketId = packet.packetId
        pinnedSelectedPacket = packet
        selectedAnchor = ""
        stagedPatchParamsByAnchor.removeAll()
        showAllFindings = false
        lastChipJSON = nil
        statusBanner = nil
        imageState = .idle
        isRawItemsExpanded = false
        traceRequestGeneration &+= 1
        showTracePopover = false
        isLoadingTrace = false
        activeTrace = nil
        traceError = nil
        await loadPacketDetails(for: packet)
    }

    @discardableResult
    func loadPacketDetails(for packet: ReviewPacketV2, requestedViewMode: String? = nil) async -> Bool {
        let requestedPacketId = packet.packetId
        let verifiedPath = verifiedLocalSourcePath(for: packet)
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: .packet,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    path: verifiedPath,
                    projectRoot: projectRootURL?.path,
                    viewMode: requestedViewMode
                )
            )
            // Drop stale async responses if the user switched packets while waiting.
            guard activePacket?.packetId == requestedPacketId else {
                return false
            }
            if receipt.ok {
                if let updated = receipt.packet {
                    if let idx = packets.firstIndex(where: { $0.packetId == updated.packetId }) {
                        packets[idx] = updated
                    }
                    if var queue = attentionQueue,
                       let aIdx = queue.items.firstIndex(where: { $0.packet.packetId == updated.packetId }) {
                        queue.items[aIdx].packet = updated
                        attentionQueue = queue
                    }
                    if pinnedSelectedPacket?.packetId == updated.packetId {
                        pinnedSelectedPacket = updated
                    }
                }
                activeView = receipt.view
                anchors = receipt.anchors
                decisions = receipt.decisions
                patches = receipt.patches
                scars = receipt.scars
                await loadActiveImageIfNeeded()
                return true
            } else {
                lastError = receipt.message
                return false
            }
        } catch {
            guard activePacket?.packetId == requestedPacketId else {
                return false
            }
            lastError = Self.formatError(error)
            return false
        }
    }

    func handleImporterFailure(_ error: Error) {
        if (error as? CocoaError)?.code == .userCancelled { return }
        setBanner("Open failed: \(Self.formatError(error))", isError: true)
    }

    func openArtifact(at url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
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
            await persistSourcePath(outputId: packet.outputId, path: url.path)
            selectedPacketId = packet.packetId
            pinnedSelectedPacket = packet
            activeView = receipt.view
            stagedPatchParamsByAnchor.removeAll()
            showAllFindings = false
            imageState = .idle
            if let idx = packets.firstIndex(where: { $0.packetId == packet.packetId }) {
                packets[idx] = packet
            } else {
                packets.insert(packet, at: 0)
            }
            setBanner("Opened \(url.lastPathComponent) via \(bladeDisplayName(for: packet.bladeId)).", isError: false)
            await loadPacketDetails(for: packet)
            await refreshAttention()
        } catch {
            setBanner("Open failed: \(Self.formatError(error))", isError: true)
        }
    }

    func pinNote() async {
        guard let packet = activePacket else { return }
        let originalPacketId = packet.packetId
        let originalNote = composerNote
        let note = originalNote.trimmingCharacters(in: .whitespacesAndNewlines)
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
                if activePacket?.packetId == originalPacketId {
                    setBanner(receipt.message, isError: true)
                }
                return
            }
            if activePacket?.packetId == originalPacketId && composerNote == originalNote {
                composerNote = ""
            }
            if activePacket?.packetId == originalPacketId {
                if let chip = receipt.anchorChip,
                   let data = try? JSONEncoder().encode(chip),
                   let text = String(data: data, encoding: .utf8) {
                    lastChipJSON = text
                }
                setBanner("Pinned anchor on \(anchor).", isError: false)
                await loadPacketDetails(for: packet)
            }
            await refreshAttention()
        } catch {
            if activePacket?.packetId == originalPacketId {
                setBanner("Pin failed: \(Self.formatError(error))", isError: true)
            }
        }
    }

    func previewPatch(
        patchOp: String? = nil,
        extraParams: [String: JSONValue]? = nil
    ) async {
        guard let packet = activePacket else { return }
        guard let path = sourcePathsByOutputId[packet.outputId] else {
            setBanner("Re-open the source file to generate a dry-run patch preview.", isError: true)
            return
        }
        let targetPacketId = packet.packetId
        let targetOutputId = packet.outputId
        let targetRevisionId = packet.revisionId
        let targetBladeId = packet.bladeId
        let targetBaseDigest = packet.sourceRef.digest
        let stagedAnchorKey = selectedAnchor
        let targetAnchor = stagedAnchorKey.isEmpty ? nil : stagedAnchorKey
        let resolvedOp = patchOp
        let mergedParams: [String: JSONValue]? = {
            var merged = stagedPatchParams
            if let item = activeInspectorItem(for: activeView) {
                if merged["layerName"] == nil, merged["id"] == nil, merged["layerId"] == nil {
                    if let name = Self.jsonString(item["layerName"]) ?? Self.jsonString(item["name"]), !name.isEmpty {
                        merged["layerName"] = .string(name)
                    } else if let lid = Self.jsonString(item["id"]), !lid.isEmpty {
                        merged["id"] = .string(lid)
                    }
                }
            }
            if let extraParams {
                for (k, v) in extraParams { merged[k] = v }
            }
            return merged.isEmpty ? nil : merged
        }()
        do {
            // INV_ZERO_SILENT_MUTATION: actions always send dryRun: true, confirm: false first.
            let receipt = try await execute(
                ReviewV2Request(
                    op: .patchPreview,
                    outputId: targetOutputId,
                    packetId: targetPacketId,
                    revisionId: targetRevisionId,
                    bladeId: targetBladeId,
                    path: path,
                    anchor: targetAnchor,
                    dryRun: true,
                    confirm: false,
                    baseDigest: targetBaseDigest,
                    patchOp: resolvedOp,
                    patchParams: mergedParams,
                    projectRoot: projectRootURL?.path
                )
            )
            guard activePacket?.packetId == targetPacketId else {
                return
            }
            guard receipt.ok, let patch = receipt.patch else {
                setBanner(receipt.message.isEmpty ? "Patch preview unavailable." : receipt.message, isError: true)
                return
            }
            let effectiveOp = resolvedOp ?? patch.opName
            pendingPatch = patch
            pendingFrozenPreview = FrozenPatchPreview(
                packetId: targetPacketId,
                outputId: targetOutputId,
                revisionId: targetRevisionId,
                bladeId: targetBladeId,
                sourcePath: path,
                stagedAnchorKey: stagedAnchorKey,
                patch: patch,
                opName: effectiveOp,
                params: mergedParams,
                operationId: "ui_ptc_\(UUID().uuidString.prefix(12).lowercased())"
            )
            pendingActionOp = effectiveOp
            showPatchSheet = true
        } catch {
            guard activePacket?.packetId == targetPacketId else { return }
            setBanner("Patch preview failed: \(Self.formatError(error))", isError: true)
        }
    }

    func commitPendingPatch() async {
        guard let frozen = pendingFrozenPreview else { return }
        do {
            // Submit strictly against the frozen preview target, parameters, and operationId.
            let receipt = try await execute(
                ReviewV2Request(
                    op: .patch,
                    operationId: frozen.operationId,
                    outputId: frozen.outputId,
                    packetId: frozen.packetId,
                    revisionId: frozen.revisionId,
                    bladeId: frozen.bladeId,
                    path: frozen.sourcePath,
                    anchor: frozen.patch.anchorUri.isEmpty ? nil : frozen.patch.anchorUri,
                    dryRun: false,
                    confirm: true,
                    baseDigest: frozen.patch.baseDigest,
                    patchOp: frozen.opName,
                    patchParams: frozen.params,
                    projectRoot: projectRootURL?.path
                )
            )
            guard receipt.ok else {
                setBanner(receipt.message, isError: true)
                return
            }
            showPatchSheet = false
            pendingPatch = nil
            pendingFrozenPreview = nil
            pendingActionOp = nil
            stagedPatchParamsByAnchor.removeValue(forKey: frozen.stagedAnchorKey)
            setBanner(receipt.message.isEmpty ? "Staged immutable CAS candidate patch (source untouched)." : receipt.message, isError: false)
            if let packet = packets.first(where: { $0.packetId == frozen.packetId }), activePacket?.packetId == frozen.packetId {
                await loadPacketDetails(for: packet)
            }
        } catch {
            setBanner("CAS commit failed: \(Self.formatError(error))", isError: true)
        }
    }

    func cancelPendingPatch() {
        showPatchSheet = false
        pendingPatch = nil
        pendingFrozenPreview = nil
        pendingActionOp = nil
    }

    func recordDecision(_ op: ReviewV2Op) async {
        guard let packet = activePacket else { return }
        let originalPacketId = packet.packetId
        let originalNote = composerNote
        let note = originalNote.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let receipt = try await execute(
                ReviewV2Request(
                    op: op,
                    outputId: packet.outputId,
                    packetId: packet.packetId,
                    revisionId: packet.revisionId,
                    note: note.isEmpty ? nil : note,
                    projectRoot: projectRootURL?.path
                )
            )
            guard receipt.ok else {
                if activePacket?.packetId == originalPacketId {
                    setBanner(receipt.message, isError: true)
                }
                return
            }
            if !note.isEmpty && activePacket?.packetId == originalPacketId && composerNote == originalNote {
                composerNote = ""
            }
            if activePacket?.packetId == originalPacketId {
                setBanner(receipt.message, isError: false)
                await loadPacketDetails(for: packet)
            }
            await refreshAttention()
        } catch {
            if activePacket?.packetId == originalPacketId {
                setBanner("Decision failed: \(Self.formatError(error))", isError: true)
            }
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
        pinnedSelectedPacket = nil
        activeView = nil
        anchors = []
        decisions = []
        patches = []
        scars = []
        selectedAnchor = ""
        stagedPatchParamsByAnchor.removeAll()
        showAllFindings = false
        imageState = .idle
        isRawItemsExpanded = false
        traceRequestGeneration &+= 1
        showTracePopover = false
        isLoadingTrace = false
        activeTrace = nil
        traceError = nil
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
        if let fallbackProvider {
            return await fallbackProvider.loadLocalBlades(projectRoot: projectRoot)
        }
        return []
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
        guard let fallbackProvider else {
            engineSource = .unavailable
            return .failure("gap", "No read-only fallback provider available. Start faberd first.")
        }
        let localReceipt = try await fallbackProvider.reviewV2ReadOnly(request)
        engineSource = .readOnlyProjection
        return localReceipt
    }

    // MARK: - JSON Helpers

    static func jsonString(_ value: JSONValue?) -> String? {
        switch value {
        case .string(let s): return s
        case .integer(let n): return String(n)
        case .unsigned(let n): return String(n)
        case .number(let n): return n.isFinite ? String(n) : nil
        case .bool(let b): return b ? "true" : "false"
        default: return nil
        }
    }

    static func jsonDouble(_ value: JSONValue?) -> Double? {
        switch value {
        case .number(let n): return n.isFinite ? n : nil
        case .integer(let n): return Double(n)
        case .unsigned(let n): return Double(n)
        case .string(let s):
            guard let parsed = Double(s), parsed.isFinite else { return nil }
            return parsed
        default: return nil
        }
    }

    static func jsonBool(_ value: JSONValue?) -> Bool? {
        switch value {
        case .bool(let b): return b
        case .string(let s):
            switch s.lowercased() {
            case "true", "yes", "1": return true
            case "false", "no", "0": return false
            default: return nil
            }
        default: return nil
        }
    }
}

