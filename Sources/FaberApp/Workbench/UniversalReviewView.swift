import CryptoKit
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
    var isShowingImporter: Bool = false
    var showPatchSheet: Bool = false
    var showScarSheet: Bool = false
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
    private let sourcePathsStoreURL: URL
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
        self.sourcePathsStoreURL = resolvedStore.standardizedFileURL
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

    func verifiedLocalSourcePath(for packet: ReviewPacketV2) -> String? {
        sourcePathsByOutputId[packet.outputId].flatMap { candidate in
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate, isDirectory: &isDir) else { return nil }
            let url = URL(fileURLWithPath: candidate)
            let isBundle = packet.derivedArtifacts.contains(where: { $0.role == "bundle_manifest" })
            guard isDir.boolValue == isBundle else { return nil }
            if isDir.boolValue {
                guard let computed = ReviewBundleManifestDigest.compute(
                    directoryURL: url,
                    maxTotalBytes: UInt64(max(packet.sourceRef.bytes, 0))
                ) else { return nil }
                return computed.digest == packet.sourceRef.digest ? candidate : nil
            }
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: candidate),
                  let size = (attrs[.size] as? NSNumber)?.uint64Value,
                  size == UInt64(max(packet.sourceRef.bytes, 0)),
                  let data = try? Data(contentsOf: url) else { return nil }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return digest == packet.sourceRef.digest ? candidate : nil
        }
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

/// Native left-sidebar packet list for the Artifacts lens (`⌘5`), bound directly to the
/// shared `UniversalReviewModel` owned by `ArtifactsReviewPluginUI`.
struct UniversalReviewSidebarView: View {
    @Bindable var model: UniversalReviewModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Text("Artifacts")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 0)
                Text("\(model.packets.count)")
                    .font(.caption2.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                    .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                    .background(
                        Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)

            Picker("Artifact Filter", selection: $model.sidebarFilter) {
                Text("All (\(model.packets.count))").tag(UniversalReviewSidebarFilter.all)
                Text("Attention (\(model.attentionCount))").tag(UniversalReviewSidebarFilter.attention)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.bottom, WorkbenchMetrics.spaceSM)

            Divider()

            if model.displayedPackets.isEmpty {
                VStack(spacing: WorkbenchMetrics.spaceSM) {
                    Spacer(minLength: 0)
                    if model.sidebarFilter == .attention {
                        Image(systemName: model.attentionQueue == nil ? "exclamationmark.triangle" : "checkmark.circle")
                            .font(.title2)
                            .foregroundStyle(model.attentionQueue == nil ? Color.orange : Color.green)
                        Text(model.attentionQueue == nil ? "Queue Unavailable" : "All Clear")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(model.attentionQueue == nil ? "Refresh to load the exceptions queue." : "No artifacts need founder attention.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    } else {
                        Image(systemName: "doc.viewfinder")
                            .font(.title2)
                            .foregroundStyle(.tertiary)
                        Text("No Artifacts")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("Open a file or bundle to start reviewing.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                        Button {
                            model.isShowingImporter = true
                        } label: {
                            Label("Open…", systemImage: "doc.badge.plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer(minLength: 0)
                }
                .padding(WorkbenchMetrics.spaceLG)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                        ForEach(model.displayedPackets, id: \.packetId) { packet in
                            let isSelected = model.activePacket?.packetId == packet.packetId
                            let attention = model.attentionItem(for: packet.packetId)
                            Button {
                                Task { await model.selectPacket(packet) }
                            } label: {
                                HStack(spacing: WorkbenchMetrics.spaceSM) {
                                    Image(systemName: model.symbolName(for: packet.bladeId))
                                        .font(.callout)
                                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                        .frame(width: WorkbenchMetrics.targetIconWidth)
                                    VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                        Text(packet.sourceTitle ?? model.bladeDisplayName(for: packet.bladeId))
                                            .font(.callout.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text("\(model.bladeDisplayName(for: packet.bladeId)) · R\(packet.round)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if model.sidebarFilter == .attention, let attention {
                                            attentionReasonStrip(attention)
                                        }
                                    }
                                    Spacer(minLength: WorkbenchMetrics.spaceXXS)
                                    statusDot(model.checkStatus(for: packet))
                                }
                                .padding(.horizontal, WorkbenchMetrics.spaceSM)
                                .padding(.vertical, WorkbenchMetrics.spaceSMTight)
                                .background(
                                    isSelected ? Color.accentColor.opacity(WorkbenchMetrics.selectionFillOpacity) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                )
                                .overlay {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                                            .strokeBorder(
                                                Color.accentColor.opacity(WorkbenchMetrics.selectionBorderOpacity),
                                                lineWidth: WorkbenchMetrics.borderWidth
                                            )
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Inspect \(packet.sourceTitle ?? packet.packetId)")
                        }
                    }
                    .padding(WorkbenchMetrics.spaceSM)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            HStack(spacing: WorkbenchMetrics.spaceXS) {
                Circle()
                    .fill(model.engineSource.dotColor)
                    .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
                Text("\(model.blades.count) \(model.blades.count == 1 ? "blade" : "blades") registered")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, WorkbenchMetrics.spaceMD)
            .padding(.vertical, WorkbenchMetrics.spaceSM)
        }
    }

    private func attentionReasonStrip(_ item: ReviewAttentionItemV2) -> some View {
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

    private func statusDot(_ status: ReviewCheckStatus) -> some View {
        Circle()
            .fill(status == .pass ? Color.green : (status == .fail ? Color.red : Color.orange))
            .frame(width: WorkbenchMetrics.statusDotSize, height: WorkbenchMetrics.statusDotSize)
    }
}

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
            Divider()
            if model.packets.isEmpty {
                emptyStateView
            } else {
                if showsPacketPicker {
                    packetPickerBar
                    Divider()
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
            }
            statusBadge(model.checkStatus(for: packet))
        }
    }

    @ViewBuilder
    private func sectionView(_ section: UniversalReviewSection, packet: ReviewPacketV2) -> some View {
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
    private func collapsibleSurfaceItems(_ view: ReviewViewIR, packet: ReviewPacketV2) -> some View {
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

    private var tracePopoverView: some View {
        VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceSM) {
            HStack(spacing: WorkbenchMetrics.spaceSM) {
                Label("1-ID Trace", systemImage: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(.headline)
                if let matchedBy = model.activeTrace?.matchedBy {
                    Text(matchedBy)
                        .font(.caption2.monospaced())
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, WorkbenchMetrics.badgeHorizontalPadding)
                        .padding(.vertical, WorkbenchMetrics.badgeVerticalPadding)
                        .background(Color.accentColor.opacity(WorkbenchMetrics.badgeFillOpacity), in: Capsule())
                }
                Spacer(minLength: 0)
                Button("Close") {
                    model.showTracePopover = false
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Divider()
            if model.isLoadingTrace {
                ProgressView("Loading trace timeline…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.traceError {
                ContentUnavailableView(
                    "Trace Unavailable",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let trace = model.activeTrace {
                Text("\(trace.outputId) → \(trace.packetId) → \(trace.revisionId)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(WorkbenchMetrics.compactLineLimit)
                    .textSelection(.enabled)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                        traceStageCount("Revisions", count: trace.revisions.count)
                        traceStageCount("Checks", count: trace.checkReceipts.count)
                        traceStageCount("Findings", count: trace.findings.count)
                        traceStageCount("Patches", count: trace.patches.count)
                        traceStageCount("Decisions", count: trace.decisions.count)
                        traceStageCount("Scars", count: trace.scars.count)
                    }
                }

                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXS) {
                        ForEach(trace.timeline) { event in
                            HStack(alignment: .top, spacing: WorkbenchMetrics.spaceSM) {
                                Image(systemName: traceStageSymbol(event.stage))
                                    .font(.caption)
                                    .foregroundStyle(traceStageColor(event.stage, status: event.status))
                                    .frame(width: WorkbenchMetrics.targetIconWidth)
                                VStack(alignment: .leading, spacing: WorkbenchMetrics.spaceXXS) {
                                    HStack(spacing: WorkbenchMetrics.spaceXS) {
                                        Text(event.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if let status = event.status, !status.isEmpty {
                                            Text(status)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(traceStageColor(event.stage, status: status))
                                        }
                                    }
                                    if let detail = event.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(WorkbenchMetrics.compactLineLimit)
                                    }
                                    if let ref = event.referenceId, !ref.isEmpty {
                                        Text(ref)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(WorkbenchMetrics.spaceSM)
                            .background(
                                Color.primary.opacity(WorkbenchMetrics.cardFillOpacity),
                                in: RoundedRectangle(cornerRadius: WorkbenchMetrics.radiusSM)
                            )
                        }
                    }
                }
            } else {
                Text("Select an artifact to inspect its trace timeline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(WorkbenchMetrics.spaceMD)
    }

    private func traceStageCount(_ label: String, count: Int) -> some View {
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

    private func traceStageSymbol(_ stage: String) -> String {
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

    private func traceStageColor(_ stage: String, status: String?) -> Color {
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

    private static let metricCardMinWidth: CGFloat = 120
    private static let metricValueMinScaleFactor: CGFloat = 0.85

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
    private func surfaceRenderer(_ view: ReviewViewIR, packet: ReviewPacketV2) -> some View {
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

    private func imageSurface(_ view: ReviewViewIR, packet: ReviewPacketV2) -> some View {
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

    private func declarativeInspectorSection(_ schema: BladeInspectorSchema, packet: ReviewPacketV2) -> some View {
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
    private func inspectorFieldRow(_ field: BladeInspectorField, packet: ReviewPacketV2) -> some View {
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

    private func declarativeActionsBar(_ actions: [BladeActionDescriptor]) -> some View {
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

    private func findingsSection(_ packet: ReviewPacketV2) -> some View {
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
                Button("Cancel") { model.cancelPendingPatch() }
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

    private static func badgeColor(for text: String) -> Color {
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

    private static func parseColorSwatch(_ raw: String) -> Color? {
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

    private func attentionReasonStrip(_ item: ReviewAttentionItemV2) -> some View {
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
