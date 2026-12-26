import FaberPluginHostUI
import AppKit
import FaberProtocol
import SwiftUI

/// Scale presentation for workbench surfaces: normalized height `Fit` vs crisp `1:1` pixel-to-point mapping.
enum StageScaleMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case fit
    case oneToOne

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fit: "Fit"
        case .oneToOne: "1:1"
        }
    }
}

/// Exclusive inspection overlays (`0–3`, default `.off`).
enum InspectionOverlayMode: Int, CaseIterable, Identifiable, Hashable, Sendable {
    case off = 0
    case insets = 1
    case hitTargets = 2
    case typography = 3

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .off: "Off"
        case .insets: "Insets"
        case .hitTargets: "Hit Targets"
        case .typography: "Type"
        }
    }

    var shortcutDigit: String { "\(rawValue)" }
}

/// Quiet status word allowed in Workbench tile headers (`Platform · Scenario · StatusWord`).
enum TargetTileStatusWord: String, Hashable, Sendable {
    case live = "Live"
    case sampled = "Sampled"
    case settled = "Settled"
    case applying = "Applying"
    case starting = "Starting"
    case stopping = "Stopping"
    case provisioning = "Provisioning"
    case asleep = "Asleep"
    case offline = "Offline"
    case issues = "Issues"

    var badgeColor: Color {
        switch self {
        case .live: .green
        case .sampled: .orange
        case .settled: .secondary
        case .applying, .starting, .stopping, .provisioning: .accentColor
        case .asleep: .secondary
        case .offline: .secondary
        case .issues: .red
        }
    }
}

/// Pure SwiftUI media frame viewer backed by `faberd`'s binary `FBM1` (`media.sock`) stream or settled capture PNGs.
/// Single-path rendering ensures human designer and AI agent inspect identical pixels.
struct MediaSocketFrameView: View {
    let platform: FaberPlatform
    var targetTitle: String? = nil
    let frame: DecodedMediaFrame?
    var fallbackImage: NSImage? = nil
    var statusWord: TargetTileStatusWord = .settled
    var scaleMode: StageScaleMode = .fit
    var overlayMode: InspectionOverlayMode = .off
    var isApplying: Bool = false
    var isAsleep: Bool = false
    var isBusy: Bool = false
    var busyLabel: String? = nil
    var needsProvisioning: Bool = false
    var isRemote: Bool = false
    var remediationMessage: String? = nil
    var errorMessage: String? = nil
    var isHeld: Bool = false
    var isPinModeEnabled: Bool = false
    var observation: InspectObservation? = nil
    var hoveredNode: InspectNode? = nil
    var pins: [PinRecord] = []
    var emptyMessage: String = "No live frame yet"
    var onWake: (() -> Void)? = nil
    var onStart: (() -> Void)? = nil
    var onProvision: (() -> Void)? = nil
    var onHoverNormalized: ((Double, Double)?) -> Void = { _ in }
    var onPinTap: ((Double, Double) -> Void)? = nil
    var inputSource: PreviewInputSource? = nil
    var onGuestKeyFocus: (PreviewInputSource, Bool) -> Void = { _, _ in }
    var onPreviewInput: ((ActRequest.Action, PreviewInputSource) -> Void)? = nil
    var onSelectPreview: (() -> Void)? = nil
    var onViewportReadoutChange: ((String?) -> Void)? = nil

    @Environment(\.displayScale) private var displayScale

    private var activeImage: NSImage? {
        frame?.image ?? fallbackImage
    }

    var body: some View {
        ZStack {
            if let image = activeImage {
                scaledFrameCanvas(image: image)
            } else {
                emptyFramePlaceholder
            }

            if isBusy && activeImage != nil {
                busyScrimOverlay
            } else if isApplying {
                applyingOverlay
            }

            if isAsleep && !isBusy {
                asleepWakeOverlay
            }
        }
        .overlay(alignment: .topTrailing) {
            statusBadgesOverlay
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    @ViewBuilder
    private func scaledFrameCanvas(image: NSImage) -> some View {
        if scaleMode == .oneToOne {
            let pixelSize = frame?.pixelSize ?? LiveSurfaceCoordinateMapper.nativePixelSize(of: image) ?? image.size
            let oneToOnePoints = FaberStageGeometryCalculator.oneToOnePointSize(
                pixelSize: pixelSize,
                displayScale: displayScale
            )
            ScrollView([.horizontal, .vertical], showsIndicators: true) {
                frameImageContent(image: image, fitToContainer: false)
                    .frame(
                        width: oneToOnePoints.width,
                        height: oneToOnePoints.height
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            frameImageContent(image: image, fitToContainer: true)
        }
    }

    private func frameImageContent(image: NSImage, fitToContainer: Bool) -> some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                GeometryReader { proxy in
                    let imagePixelSize = frame?.pixelSize ?? LiveSurfaceCoordinateMapper.nativePixelSize(of: image) ?? image.size
                    let displaySize = frame?.declaredHeaderSize ?? image.size
                    let fittedRect = fitToContainer
                        ? LiveSurfaceCoordinateMapper.aspectFitRect(containerSize: proxy.size, imageSize: displaySize)
                        : CGRect(origin: .zero, size: proxy.size)
                    let liveReadout = FaberStageGeometryCalculator.liveResolutionReadout(
                        pixelSize: imagePixelSize,
                        fittedRectWidth: fittedRect.width,
                        displayScale: displayScale,
                        isOneToOne: !fitToContainer
                    )

                    ZStack(alignment: .topLeading) {
                        if fitToContainer {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: max(fittedRect.width, 1), height: max(fittedRect.height, 1))
                                .offset(x: fittedRect.minX, y: fittedRect.minY)
                        } else {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.none)
                                .frame(width: max(proxy.size.width, 1), height: max(proxy.size.height, 1))
                        }

                        if overlayMode != .off {
                            inspectionOverlayLayer(in: fittedRect)
                                .allowsHitTesting(false)
                        }

                        if let hoveredNode, let obs = observation {
                            nodeHighlightRect(node: hoveredNode, observation: obs, fittedRect: fittedRect, color: .accentColor, dashed: false)
                                .allowsHitTesting(false)
                        }

                        ForEach(Array(pins.enumerated()), id: \.element.pinId) { index, pin in
                            pinMarker(index: index, pin: pin, fittedRect: fittedRect)
                        }

                        if isPinModeEnabled {
                            Color.accentColor.opacity(LiveSurfaceMetrics.pinOverlayTintOpacity)
                        } else if let inputSource, let onPreviewInput {
                            PreviewInputLayer(source: inputSource, forwardsWheel: fitToContainer, send: onPreviewInput, onFocus: onGuestKeyFocus)
                                .frame(width: fittedRect.width, height: fittedRect.height)
                                .offset(x: fittedRect.minX, y: fittedRect.minY)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onAppear {
                        onViewportReadoutChange?(liveReadout)
                    }
                    .onChange(of: liveReadout) { _, newReadout in
                        onViewportReadoutChange?(newReadout)
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt):
                            guard let norm = normalizedPoint(at: pt, fittedRect: fittedRect, imagePixelSize: imagePixelSize) else {
                                onHoverNormalized(nil)
                                return
                            }
                            onHoverNormalized((norm.x, norm.y))
                        case .ended:
                            onHoverNormalized(nil)
                        }
                    }
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { value in
                                guard let norm = normalizedPoint(at: value.location, fittedRect: fittedRect, imagePixelSize: imagePixelSize) else {
                                    return
                                }
                                if isPinModeEnabled {
                                    onPinTap?(norm.x, norm.y)
                                } else if !isAsleep, inputSource == nil {
                                    onSelectPreview?()
                                }
                            },
                        including: inputSource == nil ? .all : .subviews
                    )
                }
            }
    }

    private func normalizedPoint(
        at location: CGPoint,
        fittedRect: CGRect,
        imagePixelSize: CGSize
    ) -> (x: Double, y: Double)? {
        guard fittedRect.width > 0, fittedRect.height > 0, fittedRect.contains(location), imagePixelSize.width > 0, imagePixelSize.height > 0 else {
            return nil
        }
        let nx = min(max(Double((location.x - fittedRect.minX) / fittedRect.width), 0), 1)
        let ny = min(max(Double((location.y - fittedRect.minY) / fittedRect.height), 0), 1)
        return (nx, ny)
    }

    @ViewBuilder
    private func inspectionOverlayLayer(in fittedRect: CGRect) -> some View {
        switch overlayMode {
        case .off:
            EmptyView()
        case .insets:
            // Guest-reported viewport/safe-area inset guides (zero painted device bezels).
            let insetX = fittedRect.width * WorkbenchMetrics.insetGuidePaddingRatio
            let insetY = fittedRect.height * WorkbenchMetrics.insetGuidePaddingRatio
            Path { path in
                let guideRect = fittedRect.insetBy(dx: insetX, dy: insetY)
                path.addRect(guideRect)
            }
            .stroke(
                Color.cyan,
                style: StrokeStyle(
                    lineWidth: 1,
                    dash: [WorkbenchMetrics.insetDashLength, WorkbenchMetrics.insetDashGap]
                )
            )
        case .hitTargets:
            if let obs = observation {
                ForEach(Array(failingHitTargetNodes(in: obs).enumerated()), id: \.offset) { _, node in
                    nodeHighlightRect(node: node, observation: obs, fittedRect: fittedRect, color: .red, dashed: false, fillOpacity: WorkbenchMetrics.overlayHitOpacity)
                }
            }
        case .typography:
            if let obs = observation {
                ForEach(Array(failingTypographyNodes(in: obs).enumerated()), id: \.offset) { _, node in
                    nodeHighlightRect(node: node, observation: obs, fittedRect: fittedRect, color: .orange, dashed: true, fillOpacity: WorkbenchMetrics.overlayTypeOpacity)
                }
            }
        }
    }

    private func failingHitTargetNodes(in obs: InspectObservation) -> [InspectNode] {
        obs.nodes.filter { LiveWallPolicy.failingHit($0, platform: platform) }
    }

    private func failingTypographyNodes(in obs: InspectObservation) -> [InspectNode] {
        obs.nodes.filter { LiveWallPolicy.failingText($0) }
    }

    private func nodeHighlightRect(
        node: InspectNode,
        observation obs: InspectObservation,
        fittedRect: CGRect,
        color: Color,
        dashed: Bool,
        fillOpacity: Double = 0
    ) -> some View {
        let targetRect = (overlayMode == .hitTargets ? (node.hit ?? node.bounds) : node.bounds)
        let mapped = Self.mapNodeRect(targetRect, observation: obs, into: fittedRect)
        return Rectangle()
            .fill(color.opacity(fillOpacity))
            .overlay {
                Rectangle()
                    .strokeBorder(
                        color,
                        style: StrokeStyle(
                            lineWidth: 1,
                            dash: dashed ? [WorkbenchMetrics.insetDashLength, WorkbenchMetrics.insetDashGap] : []
                        )
                    )
            }
            .frame(width: max(mapped.width, 1), height: max(mapped.height, 1))
            .offset(x: mapped.minX, y: mapped.minY)
    }

    private func pinMarker(index: Int, pin: PinRecord, fittedRect: CGRect) -> some View {
        let px = fittedRect.minX + CGFloat(pin.nx) * fittedRect.width
        let py = fittedRect.minY + CGFloat(pin.ny) * fittedRect.height
        return VStack(spacing: LiveSurfaceMetrics.spaceXXS) {
            ZStack {
                Circle()
                    .fill(pin.status == .resolved ? Color.green : Color.red)
                    .frame(width: LiveSurfaceMetrics.pinMarkerSize, height: LiveSurfaceMetrics.pinMarkerSize)
                    .overlay {
                        Circle()
                            .strokeBorder(Color(nsColor: .textBackgroundColor), lineWidth: LiveSurfaceMetrics.pinBorderWidth)
                    }
                Text("\(index + 1)")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            if let verify = pin.verifyState {
                Text(PinVerifyBadge.title(verify))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(verify == .cleared ? Color.green : Color.orange)
                    .padding(.horizontal, LiveSurfaceMetrics.badgePaddingH)
                    .padding(.vertical, LiveSurfaceMetrics.badgePaddingV)
                    .background(.regularMaterial, in: Capsule())
                    .accessibilityLabel("Before After \(PinVerifyBadge.title(verify))")
            }
        }
        .position(x: px, y: py)
        .help(pinHelp(pin, index: index))
    }

    private func pinHelp(_ pin: PinRecord, index: Int) -> String {
        let parts = [pin.note, pin.verifyState.map { "Before / After · \(PinVerifyBadge.title($0))" }].compactMap { $0 }
        return parts.isEmpty ? "Smart Pin \(index + 1)" : parts.joined(separator: " · ")
    }

    private var emptyFramePlaceholder: some View {
        VStack(spacing: LiveSurfaceMetrics.spaceSM) {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                Text(busyLabel ?? "Starting \(targetTitle ?? platform.displayTitle)…")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else if needsProvisioning && !isRemote {
                Image(systemName: platform.symbolName)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text("\(targetTitle ?? platform.displayTitle) is Offline")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                Text(remediationMessage ?? "Check the runtime setup if the target fails to start.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(LiveSurfaceMetrics.remediationLineLimit)
                if let errorMessage, !errorMessage.isEmpty, errorMessage != remediationMessage {
                    let presentation = FaberErrorCatalog.describe(errorMessage, platform: platform)
                    VStack(spacing: LiveSurfaceMetrics.spaceXS) {
                        Text(presentation.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                        Text(presentation.summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(LiveSurfaceMetrics.remediationLineLimit)
                        if let details = presentation.technicalDetails, !details.isEmpty {
                            TechnicalDetailsDisclosure(details: details)
                        }
                    }
                }
                if onProvision != nil || onStart != nil {
                    HStack(spacing: LiveSurfaceMetrics.spaceSM) {
                        if let onProvision {
                            Button {
                                onProvision()
                            } label: {
                                Label("Provision \(targetTitle ?? platform.displayTitle)", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.regular)
                        }
                        if let onStart {
                            Button("Try Start") {
                                onStart()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.regular)
                        }
                    }
                    .padding(.top, LiveSurfaceMetrics.spaceXS)
                }
            } else {
                Image(systemName: platform.symbolName)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                if let errorMessage, !errorMessage.isEmpty {
                    let presentation = FaberErrorCatalog.describe(errorMessage, platform: platform)
                    Text(presentation.title)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Text(presentation.summary)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .lineLimit(LiveSurfaceMetrics.remediationLineLimit)
                    if let remediation = presentation.remediation, !remediation.isEmpty {
                        Text(remediation)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    if let details = presentation.technicalDetails, !details.isEmpty {
                        TechnicalDetailsDisclosure(details: details)
                    }
                } else {
                    Text("\(targetTitle ?? platform.displayTitle) is Offline")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                    Text(emptyMessage)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(LiveSurfaceMetrics.remediationLineLimit)
                }
                if let onStart {
                    Button {
                        onStart()
                    } label: {
                        Label("Start \(targetTitle ?? platform.displayTitle)", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                    .padding(.top, LiveSurfaceMetrics.spaceXS)
                }
            }
        }
        .frame(maxWidth: LiveSurfaceMetrics.offlineCardMaxWidth)
        .padding(.horizontal, LiveSurfaceMetrics.spaceMD)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            onViewportReadoutChange?(nil)
        }
    }

    private var busyScrimOverlay: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor).opacity(LiveSurfaceMetrics.applyingScrimOpacity)
            HStack(spacing: LiveSurfaceMetrics.spaceSM) {
                ProgressView()
                    .controlSize(.small)
                Text(busyLabel ?? "Working…")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, LiveSurfaceMetrics.spaceMD)
            .padding(.vertical, LiveSurfaceMetrics.spaceXS)
            .background(.regularMaterial, in: Capsule())
        }
        .allowsHitTesting(false)
    }

    private var applyingOverlay: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor).opacity(LiveSurfaceMetrics.applyingScrimOpacity)
            Label("Applying", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, LiveSurfaceMetrics.spaceMD)
                .padding(.vertical, LiveSurfaceMetrics.spaceXS)
                .background(.regularMaterial, in: Capsule())
        }
        .allowsHitTesting(false)
    }

    private var asleepWakeOverlay: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor).opacity(LiveSurfaceMetrics.asleepScrimOpacity)
            VStack(spacing: LiveSurfaceMetrics.spaceSM) {
                Text("Guest Asleep")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                if let onWake {
                    Button {
                        onWake()
                    } label: {
                        Label("Wake", systemImage: "power")
                            .font(.callout.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)
                }
            }
            .padding(LiveSurfaceMetrics.spaceMD)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: LiveSurfaceMetrics.radiusMD))
        }
    }

    private var statusBadgesOverlay: some View {
        HStack(spacing: LiveSurfaceMetrics.spaceXS) {
            if frame?.header.captureKind == .sampledPreview || statusWord == .sampled {
                Text("Sampled")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, LiveSurfaceMetrics.badgePaddingH)
                    .padding(.vertical, LiveSurfaceMetrics.badgePaddingV)
                    .background(.regularMaterial, in: Capsule())
            }
            if isHeld {
                Text("Held")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, LiveSurfaceMetrics.badgePaddingH)
                    .padding(.vertical, LiveSurfaceMetrics.badgePaddingV)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .padding(LiveSurfaceMetrics.spaceSM)
        .allowsHitTesting(false)
    }

    // MARK: - Coordinate & Rule Helpers

    nonisolated static func mapNodeRect(
        _ rect: AgentRect,
        observation obs: InspectObservation,
        into fittedRect: CGRect
    ) -> CGRect {
        let pxWidth = Double(obs.frame.clean.px[0])
        let pxHeight = Double(obs.frame.clean.px[1])
        guard pxWidth > 0, pxHeight > 0 else { return .zero }

        let t = obs.frame.toPx
        let a = t[0], b = t[1], c = t[2], d = t[3], tx = t[4], ty = t[5]
        let pxX = a * rect.x + c * rect.y + tx
        let pxY = b * rect.x + d * rect.y + ty
        let pxW = abs(a * rect.width + c * rect.height)
        let pxH = abs(b * rect.width + d * rect.height)

        let scaleX = fittedRect.width / pxWidth
        let scaleY = fittedRect.height / pxHeight
        return CGRect(
            x: fittedRect.minX + CGFloat(pxX) * scaleX,
            y: fittedRect.minY + CGFloat(pxY) * scaleY,
            width: CGFloat(pxW) * scaleX,
            height: CGFloat(pxH) * scaleY
        )
    }
}

extension FaberPlatform {
    var displayTitle: String {
        switch self {
        case .web: "Web"
        case .ios: "iOS"
        case .android: "Android"
        case .windows: "Windows"
        case .linux: "Linux"
        case .macos: "macOS"
        case .harmony: "HarmonyOS"
        }
    }

    var symbolName: String {
        switch self {
        case .web: "globe"
        case .ios: "iphone"
        case .android: "iphone.gen3"
        case .linux: "terminal"
        case .macos: "desktopcomputer"
        case .harmony: "apps.iphone"
        case .windows: "rectangle.grid.2x2"
        }
    }
}
