import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Native macOS toolbar display mode supporting `Icon Only` (default) and `Icon and Text`.
public enum FaberToolbarDisplayMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case iconOnly
    case iconAndText

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iconOnly: "Icon Only"
        case .iconAndText: "Icon and Text"
        }
    }

    public var nsDisplayMode: NSToolbar.DisplayMode {
        switch self {
        case .iconOnly: .iconOnly
        case .iconAndText: .iconAndLabel
        }
    }

    public init(nsDisplayMode: NSToolbar.DisplayMode) {
        switch nsDisplayMode {
        case .iconAndLabel, .labelOnly:
            self = .iconAndText
        default:
            self = .iconOnly
        }
    }
}

/// Weak-target trampoline for `CADisplayLink` so the run loop never strongly retains
/// `FaberSidebarWindowCoordinator` if a window closes mid-animation.
@MainActor
private final class WeakFaberDisplayLinkTarget: NSObject {
    private weak var owner: AnyObject?
    private let onTick: () -> Void

    public init(owner: AnyObject, onTick: @escaping () -> Void) {
        self.owner = owner
        self.onTick = onTick
    }

    @objc func handleDisplayLink(_ link: CADisplayLink) {
        guard owner != nil else {
            link.invalidate()
            return
        }
        onTick()
    }
}

/// Coordinates frame-locked, zero-jitter outward `NSWindow` expansion and inward collapse
/// for BOTH the left sidebar (`.leading`) and right inspector (`.trailing`), matching Mochie's
/// exact `CADisplayLink` lockstep mechanism:
/// - Drives `NSWindow.frame` and the revealed sidebar slot width on every display-link tick with
///   integer-quantized `easeInOutCubic` steps inside a single disabled-actions `CATransaction`
///   so the center stage width and screen position experience strictly 0pt drift/jitter.
/// - Clamps cleanly to `screen.visibleFrame` near either edge and reverses accumulated deltas on collapse.
/// - Falls back gracefully to an in-place animated reveal when fullscreen, zoomed, maximized, or non-resizable.
/// - Synchronizes native `NSToolbar.displayMode` (`Icon Only` default | `Icon and Text`) without replacing `window.toolbar`.
@MainActor
@Observable
public final class FaberSidebarWindowCoordinator {
    private struct ActiveAnimation {
        let edge: FaberSidebarEdge
        let isOpening: Bool
        let isOutward: Bool
        let startTime: CFTimeInterval
        let duration: CFTimeInterval
        let startPaneWidth: Double
        let endPaneWidth: Double
        let startFrame: FaberWindowRect
        let endFrame: FaberWindowRect
        var lastAppliedXOffset: Double = 0
        var lastAppliedWidthOffset: Double = 0
    }

    /// Sidebar visibility presented to the 3-column shell, synchronized with the lockstep animator
    /// so frame-0 transitions never flash before `lockedCenterWidth` engages.
    public private(set) var presentedLeadingVisible: Bool = FaberSidebarPreferences.defaultLeftSidebarVisible
    public private(set) var presentedTrailingVisible: Bool = FaberSidebarPreferences.defaultRightInspectorVisible

    /// True once a host `NSWindow` has been attached via `FaberWindowBridge`.
    public private(set) var hasAttachedWindow: Bool = false

    /// While non-nil, pins the center stage width during outward/inward window animation
    /// so stage canvases never reflow or jitter mid-flight.
    public private(set) var lockedCenterWidth: CGFloat?

    /// Leading sidebar lockstep reveal state.
    public private(set) var animatingLeadingContentWidth: CGFloat?
    public private(set) var revealedLeadingSlotWidth: CGFloat?
    public private(set) var isCollapsingLeading: Bool = false

    /// Trailing inspector lockstep reveal state.
    public private(set) var animatingTrailingContentWidth: CGFloat?
    public private(set) var revealedTrailingSlotWidth: CGFloat?
    public private(set) var isCollapsingTrailing: Bool = false

    /// True while a lockstep `CADisplayLink` animation is actively running.
    public private(set) var isAnimatingWindow: Bool = false

    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var committedDeltaByEdge: [FaberSidebarEdge: FaberSidebarFrameDelta] = [
        .leading: .zero,
        .trailing: .zero,
    ]
    @ObservationIgnored private var lastObservedLeadingVisible: Bool?
    @ObservationIgnored private var lastObservedTrailingVisible: Bool?
    @ObservationIgnored private var activeAnimation: ActiveAnimation?
    @ObservationIgnored nonisolated(unsafe) private var displayLink: CADisplayLink?
    @ObservationIgnored private var displayLinkTarget: WeakFaberDisplayLinkTarget?
    @ObservationIgnored nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var toolbarDisplayModeObservation: NSKeyValueObservation?
    @ObservationIgnored private var isApplyingToolbarMode = false
    @ObservationIgnored private var hasAppliedInitialDefaultGeometry = false
    @ObservationIgnored private var onToolbarDisplayModeChanged: ((FaberToolbarDisplayMode) -> Void)?
    @ObservationIgnored private var onUserDidResizeWindow: (() -> Void)?

    public init(
        leadingVisible: Bool = FaberSidebarPreferences.defaultLeftSidebarVisible,
        trailingVisible: Bool = FaberSidebarPreferences.defaultRightInspectorVisible
    ) {
        self.presentedLeadingVisible = leadingVisible
        self.presentedTrailingVisible = trailingVisible
    }

    deinit {
        displayLink?.invalidate()
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    public func attach(
        window newWindow: NSWindow?,
        leadingVisible: Bool,
        trailingVisible: Bool,
        leadingSlotWidth: Double = 0,
        trailingSlotWidth: Double = 0,
        minWindowHeight: Double = Double(WorkbenchMetrics.windowMinHeight),
        userCustomizedWindowFrame: Bool = false,
        toolbarDisplayMode: FaberToolbarDisplayMode,
        onToolbarDisplayModeChanged: @escaping (FaberToolbarDisplayMode) -> Void,
        onUserDidResizeWindow: @escaping () -> Void = {}
    ) {
        self.onToolbarDisplayModeChanged = onToolbarDisplayModeChanged
        self.onUserDidResizeWindow = onUserDidResizeWindow

        if lastObservedLeadingVisible == nil {
            lastObservedLeadingVisible = leadingVisible
            presentedLeadingVisible = leadingVisible
        }
        if lastObservedTrailingVisible == nil {
            lastObservedTrailingVisible = trailingVisible
            presentedTrailingVisible = trailingVisible
        }

        if window === newWindow {
            if let newWindow {
                applyToolbarDisplayMode(toolbarDisplayMode, to: newWindow)
            }
            return
        }

        stopDisplayLink()
        toolbarDisplayModeObservation?.invalidate()
        toolbarDisplayModeObservation = nil
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
        windowObservers.removeAll()

        window = newWindow
        hasAttachedWindow = (newWindow != nil)
        guard let newWindow else { return }

        configureToolbar(on: newWindow, displayMode: toolbarDisplayMode)

        if !hasAppliedInitialDefaultGeometry {
            hasAppliedInitialDefaultGeometry = true
            DispatchQueue.main.async { [weak self, weak newWindow] in
                guard let self,
                      let targetWindow = newWindow,
                      self.window === targetWindow,
                      !self.isAnimatingWindow,
                      !targetWindow.styleMask.contains(.fullScreen),
                      !targetWindow.isZoomed,
                      !targetWindow.inLiveResize else {
                    return
                }
                let effectiveLeadingVisible = self.lastObservedLeadingVisible ?? leadingVisible
                let effectiveTrailingVisible = self.lastObservedTrailingVisible ?? trailingVisible
                let initialLeadingSlot = effectiveLeadingVisible ? leadingSlotWidth : 0
                let initialTrailingSlot = effectiveTrailingVisible ? trailingSlotWidth : 0

                if !userCustomizedWindowFrame {
                    self.applyDefaultStageGeometry(
                        to: targetWindow,
                        leadingSlotWidth: initialLeadingSlot,
                        trailingSlotWidth: initialTrailingSlot,
                        includeFilmstrip: false,
                        minWindowWidth: Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
                        minWindowHeight: minWindowHeight,
                        animate: false
                    )
                } else {
                    let current = FaberWindowRect(nsRect: targetWindow.frame)
                    let visibleScreen = (targetWindow.screen ?? NSScreen.main).map {
                        FaberWindowRect(nsRect: $0.visibleFrame)
                    }
                    let clamped = FaberStageGeometryCalculator.clampedRestoredFrame(
                        current,
                        visibleScreen: visibleScreen,
                        leadingSlotWidth: initialLeadingSlot,
                        trailingSlotWidth: initialTrailingSlot
                    )
                    if clamped != current {
                        targetWindow.setFrame(clamped.nsRect, display: true, animate: false)
                    }
                }
            }
        }

        let willResizeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willStartLiveResizeNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stopAnimation()
            }
        }
        let didEndResizeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didEndLiveResizeNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onUserDidResizeWindow?()
            }
        }
        let closeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: newWindow,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.stopAnimation()
            }
        }
        windowObservers = [willResizeToken, didEndResizeToken, closeToken]
    }

    /// Resets the window frame so the live Focus center canvas returns to exact 16:9
    /// for the current screen and visible leading/trailing sidebar slots.
    public func resetStageToDefaultAspect(
        leadingSlotWidth: Double,
        trailingSlotWidth: Double,
        includeFilmstrip: Bool = false,
        minWindowWidth: Double = Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
        minWindowHeight: Double = Double(WorkbenchMetrics.windowMinHeight),
        animate: Bool = true
    ) {
        stopAnimation()
        committedDeltaByEdge = [.leading: .zero, .trailing: .zero]
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        applyDefaultStageGeometry(
            to: window,
            leadingSlotWidth: leadingSlotWidth,
            trailingSlotWidth: trailingSlotWidth,
            includeFilmstrip: includeFilmstrip,
            minWindowWidth: minWindowWidth,
            minWindowHeight: minWindowHeight,
            animate: animate
        )
    }

    public static func measuredTitlebarHeight(for window: NSWindow) -> Double {
        guard window.contentLayoutRect.height > 0 else {
            return FaberStageGeometryCalculator.defaultTitlebarHeight
        }
        let raw = Double(window.frame.height - window.contentLayoutRect.height)
        guard raw.isFinite,
              raw >= FaberStageGeometryCalculator.minValidTitlebarHeight,
              raw <= FaberStageGeometryCalculator.maxValidTitlebarHeight else {
            return FaberStageGeometryCalculator.defaultTitlebarHeight
        }
        return raw
    }

    private func applyDefaultStageGeometry(
        to targetWindow: NSWindow,
        leadingSlotWidth: Double,
        trailingSlotWidth: Double,
        includeFilmstrip: Bool,
        minWindowWidth: Double,
        minWindowHeight: Double,
        animate: Bool
    ) {
        let visibleScreen = (targetWindow.screen ?? NSScreen.main).map {
            FaberWindowRect(nsRect: $0.visibleFrame)
        } ?? FaberWindowRect(
            x: 0,
            y: 0,
            width: Double(WorkbenchMetrics.windowDefaultWidth),
            height: Double(WorkbenchMetrics.windowDefaultHeight)
        )
        let titlebarHeight = Self.measuredTitlebarHeight(for: targetWindow)
        let rect = FaberStageGeometryCalculator.defaultWindowFrame(
            visibleScreen: visibleScreen,
            leadingSlotWidth: leadingSlotWidth,
            trailingSlotWidth: trailingSlotWidth,
            titlebarHeight: titlebarHeight,
            includeFilmstrip: includeFilmstrip,
            minWindowWidth: minWindowWidth,
            minWindowHeight: minWindowHeight
        )
        targetWindow.setFrame(rect.nsRect, display: true, animate: animate)
    }

    public func applyToolbarDisplayMode(_ mode: FaberToolbarDisplayMode) {
        guard let window else { return }
        applyToolbarDisplayMode(mode, to: window)
    }

    private func configureToolbar(on targetWindow: NSWindow, displayMode: FaberToolbarDisplayMode) {
        // Apply asynchronously outside _NSViewLayout / viewDidMoveToWindow so SwiftUI finishes attaching NSToolbar cleanly.
        DispatchQueue.main.async { [weak self, weak targetWindow] in
            guard let self, let targetWindow else { return }
            self.applyToolbarDisplayMode(displayMode, to: targetWindow)
            self.observeToolbarDisplayMode(on: targetWindow)
        }
    }

    private func applyToolbarDisplayMode(_ mode: FaberToolbarDisplayMode, to targetWindow: NSWindow) {
        guard let toolbar = targetWindow.toolbar else { return }
        let desired = mode.nsDisplayMode
        if toolbar.displayMode != desired {
            isApplyingToolbarMode = true
            toolbar.displayMode = desired
            isApplyingToolbarMode = false
        }
    }

    private func observeToolbarDisplayMode(on targetWindow: NSWindow) {
        guard toolbarDisplayModeObservation == nil, let toolbar = targetWindow.toolbar else { return }
        toolbarDisplayModeObservation = toolbar.observe(\.displayMode, options: [.new]) { [weak self] _, change in
            guard let rawDisplayMode = change.newValue else { return }
            let observed = FaberToolbarDisplayMode(nsDisplayMode: rawDisplayMode)
            Task { @MainActor [weak self] in
                guard let self, !self.isApplyingToolbarMode else { return }
                self.onToolbarDisplayModeChanged?(observed)
            }
        }
    }

    /// Handles a leading or trailing sidebar visibility change, animating the `NSWindow` outward on open
    /// and inward on close in exact `CADisplayLink` lockstep (1.0s default).
    public func handleSidebarChange(
        edge: FaberSidebarEdge,
        isVisible: Bool,
        sidebarWidth: Double,
        otherSidebarSlotWidth: Double,
        duration: Double = FaberShellMetrics.sidebarAnimationDuration,
        reduceMotion: Bool
    ) {
        switch edge {
        case .leading:
            if lastObservedLeadingVisible == isVisible { return }
            lastObservedLeadingVisible = isVisible
        case .trailing:
            if lastObservedTrailingVisible == isVisible { return }
            lastObservedTrailingVisible = isVisible
        }

        // If the opposite edge is mid-animation, settle it cleanly before starting this edge.
        if let active = activeAnimation, active.edge != edge {
            stopAnimation()
        }

        guard let window else {
            switch edge {
            case .leading: presentedLeadingVisible = isVisible
            case .trailing: presentedTrailingVisible = isVisible
            }
            resetTransientAnimationState()
            return
        }

        if isVisible {
            expand(
                edge: edge,
                in: window,
                sidebarWidth: sidebarWidth,
                otherSidebarSlotWidth: otherSidebarSlotWidth,
                duration: duration,
                reduceMotion: reduceMotion
            )
        } else {
            collapse(
                edge: edge,
                in: window,
                sidebarWidth: sidebarWidth,
                otherSidebarSlotWidth: otherSidebarSlotWidth,
                duration: duration,
                reduceMotion: reduceMotion
            )
        }
    }

    /// Stops any active display-link animation cleanly and settles layout inside a disabled-actions transaction.
    public func stopAnimation() {
        guard let active = activeAnimation else {
            stopDisplayLink()
            return
        }
        activeAnimation = nil
        stopDisplayLink()

        if let window {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = .zero
                context.allowsImplicitAnimation = false
                finalizeAnimationInsideTransaction(edge: active.edge, isOpening: active.isOpening)
                window.layoutIfNeeded()
            }
            CATransaction.commit()
        } else {
            finalizeAnimationInsideTransaction(edge: active.edge, isOpening: active.isOpening)
        }
    }

    // MARK: - Private Expand / Collapse

    private func expand(
        edge: FaberSidebarEdge,
        in window: NSWindow,
        sidebarWidth: Double,
        otherSidebarSlotWidth: Double,
        duration: Double,
        reduceMotion: Bool
    ) {
        let wasAnimatingSameEdge = activeAnimation?.edge == edge
        let existingRevealedSlot: Double = {
            switch edge {
            case .leading: Double(revealedLeadingSlotWidth ?? 0)
            case .trailing: Double(revealedTrailingSlotWidth ?? 0)
            }
        }()
        let wasCollapsingSameEdge = (edge == .leading ? isCollapsingLeading : isCollapsingTrailing)
        activeAnimation = nil
        stopDisplayLink()

        let currentRect = FaberWindowRect(nsRect: window.frame)
        let visibleScreen = window.screen.map { FaberWindowRect(nsRect: $0.visibleFrame) }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        let isZoomed = window.isZoomed
        let isResizable = window.styleMask.contains(.resizable)
        let dividerWidth = Double(FaberShellMetrics.sidebarDividerWidth)

        let existingDelta = committedDeltaByEdge[edge] ?? .zero
        let baseFrame: FaberWindowRect
        if (wasCollapsingSameEdge || wasAnimatingSameEdge), !existingDelta.isZero {
            baseFrame = FaberWindowRect(
                x: (currentRect.x - existingDelta.originXDelta).rounded(),
                y: currentRect.y,
                width: (currentRect.width - existingDelta.widthDelta).rounded(),
                height: currentRect.height
            )
        } else {
            baseFrame = currentRect
            committedDeltaByEdge[edge] = .zero
        }

        let plan = FaberSidebarWindowCalculator.planExpand(
            edge: edge,
            from: baseFrame,
            sidebarWidth: sidebarWidth,
            dividerWidth: dividerWidth,
            visibleScreen: visibleScreen,
            isFullScreen: isFullScreen,
            isZoomed: isZoomed,
            isResizable: isResizable
        )

        let targetSlotWidth = plan.targetSlotWidth
        let startSlotWidth = (wasCollapsingSameEdge || wasAnimatingSameEdge)
            ? min(existingRevealedSlot, targetSlotWidth)
            : 0
        let contentWidth = max(0, targetSlotWidth - dividerWidth)
        let preservedCenterWidth = max(
            Double(FaberShellMetrics.sidebarMinCenterWidth),
            baseFrame.width - otherSidebarSlotWidth
        )

        switch edge {
        case .leading:
            isCollapsingLeading = false
            animatingLeadingContentWidth = CGFloat(contentWidth)
            revealedLeadingSlotWidth = CGFloat(startSlotWidth)
            presentedLeadingVisible = true
        case .trailing:
            isCollapsingTrailing = false
            animatingTrailingContentWidth = CGFloat(contentWidth)
            revealedTrailingSlotWidth = CGFloat(startSlotWidth)
            presentedTrailingVisible = true
        }
        lockedCenterWidth = plan.didExpandOutward ? CGFloat(preservedCenterWidth) : nil

        let shouldSnap = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let clampedDuration = FaberSidebarAnimationDuration.clamped(duration)
        let travelFraction = min(1, abs(targetSlotWidth - startSlotWidth) / max(1, targetSlotWidth))
        let effectiveDuration = (shouldSnap || clampedDuration <= 0) ? 0 : (clampedDuration * travelFraction)

        beginLockstepAnimation(
            window: window,
            animation: ActiveAnimation(
                edge: edge,
                isOpening: true,
                isOutward: plan.didExpandOutward,
                startTime: CACurrentMediaTime(),
                duration: effectiveDuration,
                startPaneWidth: startSlotWidth,
                endPaneWidth: targetSlotWidth,
                startFrame: currentRect,
                endFrame: plan.didExpandOutward ? plan.targetFrame : currentRect
            )
        )
    }

    private func collapse(
        edge: FaberSidebarEdge,
        in window: NSWindow,
        sidebarWidth: Double,
        otherSidebarSlotWidth: Double,
        duration: Double,
        reduceMotion: Bool
    ) {
        let wasAnimatingSameEdge = activeAnimation?.edge == edge
        let existingRevealedSlot: Double = {
            switch edge {
            case .leading: Double(revealedLeadingSlotWidth ?? 0)
            case .trailing: Double(revealedTrailingSlotWidth ?? 0)
            }
        }()
        activeAnimation = nil
        stopDisplayLink()

        let currentRect = FaberWindowRect(nsRect: window.frame)
        let visibleScreen = window.screen.map { FaberWindowRect(nsRect: $0.visibleFrame) }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        let isZoomed = window.isZoomed
        let isResizable = window.styleMask.contains(.resizable)
        let dividerWidth = Double(FaberShellMetrics.sidebarDividerWidth)
        let fullSlotWidth = (sidebarWidth + dividerWidth).rounded()
        let startSlotWidth = wasAnimatingSameEdge
            ? max(0, min(existingRevealedSlot, fullSlotWidth))
            : fullSlotWidth
        let appliedDelta = committedDeltaByEdge[edge] ?? .zero

        let plan = FaberSidebarWindowCalculator.planCollapse(
            edge: edge,
            from: currentRect,
            slotWidthToRemove: startSlotWidth,
            appliedDelta: appliedDelta,
            minWindowWidth: Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
            visibleScreen: visibleScreen,
            isFullScreen: isFullScreen,
            isZoomed: isZoomed,
            isResizable: isResizable
        )

        let contentWidth = max(0, fullSlotWidth - dividerWidth)
        let preservedCenterWidth = max(
            Double(FaberShellMetrics.sidebarMinCenterWidth),
            plan.targetFrame.width - otherSidebarSlotWidth
        )

        switch edge {
        case .leading:
            isCollapsingLeading = true
            presentedLeadingVisible = true
            animatingLeadingContentWidth = CGFloat(contentWidth)
            revealedLeadingSlotWidth = CGFloat(startSlotWidth)
        case .trailing:
            isCollapsingTrailing = true
            presentedTrailingVisible = true
            animatingTrailingContentWidth = CGFloat(contentWidth)
            revealedTrailingSlotWidth = CGFloat(startSlotWidth)
        }
        lockedCenterWidth = plan.didCollapseInward ? CGFloat(preservedCenterWidth) : nil

        let shouldSnap = reduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let clampedDuration = FaberSidebarAnimationDuration.clamped(duration)
        let travelFraction = min(1, startSlotWidth / max(1, fullSlotWidth))
        let effectiveDuration = (shouldSnap || clampedDuration <= 0) ? 0 : (clampedDuration * travelFraction)

        beginLockstepAnimation(
            window: window,
            animation: ActiveAnimation(
                edge: edge,
                isOpening: false,
                isOutward: plan.didCollapseInward,
                startTime: CACurrentMediaTime(),
                duration: effectiveDuration,
                startPaneWidth: startSlotWidth,
                endPaneWidth: 0,
                startFrame: currentRect,
                endFrame: plan.didCollapseInward ? plan.targetFrame : currentRect
            )
        )
    }

    // MARK: - Lockstep CADisplayLink Driver

    private func beginLockstepAnimation(window: NSWindow, animation: ActiveAnimation) {
        activeAnimation = animation
        isAnimatingWindow = true

        if animation.duration <= 0 {
            step(now: CACurrentMediaTime())
        } else {
            startDisplayLink(for: window)
            step(now: CACurrentMediaTime())
        }
    }

    private func startDisplayLink(for window: NSWindow) {
        if displayLink != nil { return }
        guard let hostView = window.contentView else { return }
        let target = WeakFaberDisplayLinkTarget(owner: self) { [weak self] in
            self?.step(now: CACurrentMediaTime())
        }
        let link = hostView.displayLink(
            target: target,
            selector: #selector(WeakFaberDisplayLinkTarget.handleDisplayLink(_:))
        )
        link.add(to: .main, forMode: .common)
        displayLinkTarget = target
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkTarget = nil
    }

    private func step(now: CFTimeInterval) {
        guard let window, var anim = activeAnimation else {
            stopDisplayLink()
            return
        }
        if window.inLiveResize {
            stopAnimation()
            return
        }

        let elapsed = max(0, now - anim.startTime)
        let rawT = anim.duration > 0 ? min(elapsed / anim.duration, 1) : 1
        let sample = FaberSidebarWindowCalculator.interpolatedFrame(
            edge: anim.edge,
            startFrame: anim.startFrame,
            endFrame: anim.endFrame,
            startPaneWidth: anim.startPaneWidth,
            endPaneWidth: anim.endPaneWidth,
            rawProgress: rawT
        )

        let targetXOffset = rawT >= 1
            ? (anim.endFrame.x - anim.startFrame.x)
            : (sample.windowFrame.x - anim.startFrame.x)
        let targetWidthOffset = rawT >= 1
            ? (anim.endFrame.width - anim.startFrame.width)
            : (sample.windowFrame.width - anim.startFrame.width)
        let stepDX = anim.isOutward ? (targetXOffset - anim.lastAppliedXOffset).rounded() : 0
        let stepDW = anim.isOutward ? (targetWidthOffset - anim.lastAppliedWidthOffset).rounded() : 0
        anim.lastAppliedXOffset += stepDX
        anim.lastAppliedWidthOffset += stepDW

        if anim.isOutward {
            let prev = committedDeltaByEdge[anim.edge] ?? .zero
            committedDeltaByEdge[anim.edge] = FaberSidebarFrameDelta(
                originXDelta: prev.originXDelta + stepDX,
                widthDelta: prev.widthDelta + stepDW
            )
        }

        let isFinished = rawT >= 1
        activeAnimation = isFinished ? nil : anim

        let currentRect = FaberWindowRect(nsRect: window.frame)
        let hasFrameChange = anim.isOutward && (abs(stepDX) >= 0.5 || abs(stepDW) >= 0.5)
        let nextRect = FaberWindowRect(
            x: (currentRect.x + stepDX).rounded(),
            y: currentRect.y,
            width: max(Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth), (currentRect.width + stepDW).rounded()),
            height: currentRect.height
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = .zero
            context.allowsImplicitAnimation = false

            if stepDW >= 0 {
                if hasFrameChange {
                    window.setFrame(nextRect.nsRect, display: false, animate: false)
                }
                setRevealedSlotWidth(CGFloat(sample.paneWidth), for: anim.edge)
            } else {
                setRevealedSlotWidth(CGFloat(sample.paneWidth), for: anim.edge)
                if hasFrameChange {
                    window.setFrame(nextRect.nsRect, display: false, animate: false)
                }
            }

            if isFinished {
                finalizeAnimationInsideTransaction(edge: anim.edge, isOpening: anim.isOpening)
            }
            window.layoutIfNeeded()
        }
        CATransaction.commit()

        if isFinished {
            stopDisplayLink()
        }
    }

    private func setRevealedSlotWidth(_ width: CGFloat, for edge: FaberSidebarEdge) {
        switch edge {
        case .leading:
            revealedLeadingSlotWidth = width
        case .trailing:
            revealedTrailingSlotWidth = width
        }
    }

    private func finalizeAnimationInsideTransaction(edge: FaberSidebarEdge, isOpening: Bool) {
        lockedCenterWidth = nil
        isAnimatingWindow = false
        switch edge {
        case .leading:
            isCollapsingLeading = false
            animatingLeadingContentWidth = nil
            revealedLeadingSlotWidth = nil
            presentedLeadingVisible = isOpening
        case .trailing:
            isCollapsingTrailing = false
            animatingTrailingContentWidth = nil
            revealedTrailingSlotWidth = nil
            presentedTrailingVisible = isOpening
        }
        if !isOpening {
            committedDeltaByEdge[edge] = .zero
        }
    }

    private func resetTransientAnimationState() {
        activeAnimation = nil
        stopDisplayLink()
        lockedCenterWidth = nil
        animatingLeadingContentWidth = nil
        revealedLeadingSlotWidth = nil
        isCollapsingLeading = false
        animatingTrailingContentWidth = nil
        revealedTrailingSlotWidth = nil
        isCollapsingTrailing = false
        isAnimatingWindow = false
    }
}

/// Bridges the hosting `NSWindow` into `FaberSidebarWindowCoordinator` without replacing `window.toolbar`.
struct FaberWindowBridge: NSViewRepresentable {
    public let coordinator: FaberSidebarWindowCoordinator
    public let leadingVisible: Bool
    public let trailingVisible: Bool
    public let leadingSlotWidth: Double
    public let trailingSlotWidth: Double
    public let minWindowHeight: Double
    public let userCustomizedWindowFrame: Bool
    public let toolbarDisplayMode: FaberToolbarDisplayMode
    public let onToolbarDisplayModeChanged: (FaberToolbarDisplayMode) -> Void
    public let onUserDidResizeWindow: () -> Void

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView(frame: .zero)
        view.onWindowChange = { [
            coordinator,
            leadingVisible,
            trailingVisible,
            leadingSlotWidth,
            trailingSlotWidth,
            minWindowHeight,
            userCustomizedWindowFrame,
            toolbarDisplayMode,
            onToolbarDisplayModeChanged,
            onUserDidResizeWindow
        ] window in
            coordinator.attach(
                window: window,
                leadingVisible: leadingVisible,
                trailingVisible: trailingVisible,
                leadingSlotWidth: leadingSlotWidth,
                trailingSlotWidth: trailingSlotWidth,
                minWindowHeight: minWindowHeight,
                userCustomizedWindowFrame: userCustomizedWindowFrame,
                toolbarDisplayMode: toolbarDisplayMode,
                onToolbarDisplayModeChanged: onToolbarDisplayModeChanged,
                onUserDidResizeWindow: onUserDidResizeWindow
            )
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.onWindowChange = { [
            coordinator,
            leadingVisible,
            trailingVisible,
            leadingSlotWidth,
            trailingSlotWidth,
            minWindowHeight,
            userCustomizedWindowFrame,
            toolbarDisplayMode,
            onToolbarDisplayModeChanged,
            onUserDidResizeWindow
        ] window in
            coordinator.attach(
                window: window,
                leadingVisible: leadingVisible,
                trailingVisible: trailingVisible,
                leadingSlotWidth: leadingSlotWidth,
                trailingSlotWidth: trailingSlotWidth,
                minWindowHeight: minWindowHeight,
                userCustomizedWindowFrame: userCustomizedWindowFrame,
                toolbarDisplayMode: toolbarDisplayMode,
                onToolbarDisplayModeChanged: onToolbarDisplayModeChanged,
                onUserDidResizeWindow: onUserDidResizeWindow
            )
        }
        if let window = nsView.window {
            coordinator.attach(
                window: window,
                leadingVisible: leadingVisible,
                trailingVisible: trailingVisible,
                leadingSlotWidth: leadingSlotWidth,
                trailingSlotWidth: trailingSlotWidth,
                minWindowHeight: minWindowHeight,
                userCustomizedWindowFrame: userCustomizedWindowFrame,
                toolbarDisplayMode: toolbarDisplayMode,
                onToolbarDisplayModeChanged: onToolbarDisplayModeChanged,
                onUserDidResizeWindow: onUserDidResizeWindow
            )
        }
    }

    final class BridgeView: NSView {
        var onWindowChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?(window)
        }
    }
}

private extension FaberWindowRect {
    public init(nsRect: NSRect) {
        self.init(
            x: Double(nsRect.origin.x),
            y: Double(nsRect.origin.y),
            width: Double(nsRect.size.width),
            height: Double(nsRect.size.height)
        )
    }

    public var nsRect: NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }
}
