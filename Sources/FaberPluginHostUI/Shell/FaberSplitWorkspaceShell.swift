import AppKit
import SwiftUI

/// Shared 3-column workspace shell with zero-jitter outward-expanding left & right sidebars
/// driven in `CADisplayLink` lockstep with `NSWindow.frame` (1.0s smooth cubic animation).
public struct FaberSplitWorkspaceShell<Sidebar: View, Detail: View, Inspector: View>: View {
    @Binding var leftSidebarVisible: Bool
    @Binding var isInspectorPresented: Bool
    @Binding var toolbarDisplayMode: FaberToolbarDisplayMode
    @Binding var userCustomizedWindowFrame: Bool
    var resetStageRequestCount: Int = 0
    var windowMinHeight: CGFloat = WorkbenchMetrics.windowMinHeight
    var sidebarMinWidth: CGFloat = FaberShellMetrics.sidebarMinWidth
    var sidebarIdealWidth: CGFloat = FaberShellMetrics.sidebarWidth
    var sidebarMaxWidth: CGFloat = FaberShellMetrics.sidebarMaxWidth
    var inspectorMinWidth: CGFloat = FaberShellMetrics.inspectorMinWidth
    var inspectorIdealWidth: CGFloat = FaberShellMetrics.inspectorWidth
    var inspectorMaxWidth: CGFloat = FaberShellMetrics.inspectorMaxWidth
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let detail: () -> Detail
    @ViewBuilder let inspector: () -> Inspector

    @State private var coordinator: FaberSidebarWindowCoordinator
    @State private var leadingWidth: CGFloat
    @State private var trailingWidth: CGFloat
    @State private var isDraggingLeadingGutter = false
    @State private var isHoveringLeadingGutter = false
    @State private var leadingDragStartWidth: CGFloat?
    @State private var isDraggingTrailingGutter = false
    @State private var isHoveringTrailingGutter = false
    @State private var trailingDragStartWidth: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        leftSidebarVisible: Binding<Bool>,
        isInspectorPresented: Binding<Bool>,
        toolbarDisplayMode: Binding<FaberToolbarDisplayMode> = .constant(.iconOnly),
        userCustomizedWindowFrame: Binding<Bool> = .constant(false),
        resetStageRequestCount: Int = 0,
        windowMinHeight: CGFloat = WorkbenchMetrics.windowMinHeight,
        sidebarMinWidth: CGFloat = FaberShellMetrics.sidebarMinWidth,
        sidebarIdealWidth: CGFloat = FaberShellMetrics.sidebarWidth,
        sidebarMaxWidth: CGFloat = FaberShellMetrics.sidebarMaxWidth,
        inspectorMinWidth: CGFloat = FaberShellMetrics.inspectorMinWidth,
        inspectorIdealWidth: CGFloat = FaberShellMetrics.inspectorWidth,
        inspectorMaxWidth: CGFloat = FaberShellMetrics.inspectorMaxWidth,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder detail: @escaping () -> Detail,
        @ViewBuilder inspector: @escaping () -> Inspector
    ) {
        self._leftSidebarVisible = leftSidebarVisible
        self._isInspectorPresented = isInspectorPresented
        self._toolbarDisplayMode = toolbarDisplayMode
        self._userCustomizedWindowFrame = userCustomizedWindowFrame
        self.resetStageRequestCount = resetStageRequestCount
        self.windowMinHeight = windowMinHeight
        self.sidebarMinWidth = sidebarMinWidth
        self.sidebarIdealWidth = sidebarIdealWidth
        self.sidebarMaxWidth = sidebarMaxWidth
        self.inspectorMinWidth = inspectorMinWidth
        self.inspectorIdealWidth = inspectorIdealWidth
        self.inspectorMaxWidth = inspectorMaxWidth
        self.sidebar = sidebar
        self.detail = detail
        self.inspector = inspector
        self._coordinator = State(
            initialValue: FaberSidebarWindowCoordinator(
                leadingVisible: leftSidebarVisible.wrappedValue,
                trailingVisible: isInspectorPresented.wrappedValue
            )
        )
        self._leadingWidth = State(initialValue: sidebarIdealWidth)
        self._trailingWidth = State(initialValue: inspectorIdealWidth)
    }

    public var body: some View {
        GeometryReader { proxy in
            let divider = FaberShellMetrics.sidebarDividerWidth
            let showLeading = coordinator.presentedLeadingVisible || coordinator.isCollapsingLeading
            let showTrailing = coordinator.presentedTrailingVisible || coordinator.isCollapsingTrailing

            let effectiveLeadingSlot: CGFloat = {
                if let revealed = coordinator.revealedLeadingSlotWidth {
                    return max(0, min(revealed, proxy.size.width))
                }
                return showLeading ? min(leadingWidth + divider, proxy.size.width) : 0
            }()

            let effectiveTrailingSlot: CGFloat = {
                let remaining = max(0, proxy.size.width - effectiveLeadingSlot)
                if let revealed = coordinator.revealedTrailingSlotWidth {
                    return max(0, min(revealed, remaining))
                }
                return showTrailing ? min(trailingWidth + divider, remaining) : 0
            }()

            let effectiveCenterWidth: CGFloat = {
                let available = max(0, proxy.size.width - effectiveLeadingSlot - effectiveTrailingSlot)
                if let locked = coordinator.lockedCenterWidth {
                    return min(locked, available)
                }
                return available
            }()

            let leadingClipWidth = max(0, effectiveLeadingSlot - divider)
            let leadingInnerWidth = coordinator.animatingLeadingContentWidth ?? leadingWidth
            let leadingOpacity: Double = {
                guard coordinator.animatingLeadingContentWidth != nil else { return 1 }
                let span = max(1, min(FaberShellMetrics.sidebarRevealFadeSpan, leadingInnerWidth))
                return min(1, max(0, Double(leadingClipWidth / span)))
            }()

            let trailingClipWidth = max(0, effectiveTrailingSlot - divider)
            let trailingInnerWidth = coordinator.animatingTrailingContentWidth ?? trailingWidth
            let trailingOpacity: Double = {
                guard coordinator.animatingTrailingContentWidth != nil else { return 1 }
                let span = max(1, min(FaberShellMetrics.sidebarRevealFadeSpan, trailingInnerWidth))
                return min(1, max(0, Double(trailingClipWidth / span)))
            }()

            ZStack(alignment: .leading) {
                detail()
                    .frame(width: effectiveCenterWidth)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .offset(x: effectiveLeadingSlot)

                if showLeading {
                    ZStack(alignment: .trailing) {
                        sidebar()
                            .frame(width: leadingInnerWidth, alignment: .trailing)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(width: leadingClipWidth, alignment: .trailing)
                    .frame(maxHeight: .infinity)
                    .background(.bar)
                    .clipped()
                    .opacity(leadingOpacity)
                    .allowsHitTesting(coordinator.presentedLeadingVisible && !coordinator.isAnimatingWindow)

                    Rectangle()
                        .fill(
                            (isDraggingLeadingGutter || isHoveringLeadingGutter)
                                ? Color.accentColor.opacity(FaberShellMetrics.sidebarGutterHoverOpacity)
                                : Color(nsColor: .separatorColor)
                        )
                        .frame(width: divider)
                        .frame(maxHeight: .infinity)
                        .opacity(leadingOpacity)
                        .allowsHitTesting(false)
                        .offset(x: leadingClipWidth)

                    if coordinator.presentedLeadingVisible && !coordinator.isAnimatingWindow {
                        FaberSidebarResizeHandle(
                            onHoverChanged: { isHoveringLeadingGutter = $0 },
                            onDragChanged: { deltaX in
                                if !isDraggingLeadingGutter {
                                    isDraggingLeadingGutter = true
                                    leadingDragStartWidth = leadingWidth
                                }
                                let base = leadingDragStartWidth ?? leadingWidth
                                leadingWidth = min(max(base + deltaX, sidebarMinWidth), sidebarMaxWidth).rounded()
                            },
                            onDragEnded: {
                                isDraggingLeadingGutter = false
                                leadingDragStartWidth = nil
                            },
                            onDoubleClick: {
                                leadingWidth = sidebarIdealWidth
                            }
                        )
                        .frame(width: FaberShellMetrics.sidebarGutterHitWidth)
                        .frame(maxHeight: .infinity)
                        .offset(x: leadingClipWidth + (divider - FaberShellMetrics.sidebarGutterHitWidth) * 0.5)
                    }
                }

                if showTrailing {
                    let trailingDividerX = effectiveLeadingSlot + effectiveCenterWidth

                    Rectangle()
                        .fill(
                            (isDraggingTrailingGutter || isHoveringTrailingGutter)
                                ? Color.accentColor.opacity(FaberShellMetrics.sidebarGutterHoverOpacity)
                                : Color(nsColor: .separatorColor)
                        )
                        .frame(width: divider)
                        .frame(maxHeight: .infinity)
                        .opacity(trailingOpacity)
                        .allowsHitTesting(false)
                        .offset(x: trailingDividerX)

                    ZStack(alignment: .leading) {
                        inspector()
                            .frame(width: trailingInnerWidth, alignment: .leading)
                            .frame(maxHeight: .infinity)
                    }
                    .frame(width: trailingClipWidth, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .background(.bar)
                    .clipped()
                    .opacity(trailingOpacity)
                    .allowsHitTesting(coordinator.presentedTrailingVisible && !coordinator.isAnimatingWindow)
                    .offset(x: trailingDividerX + divider)

                    if coordinator.presentedTrailingVisible && !coordinator.isAnimatingWindow {
                        FaberSidebarResizeHandle(
                            onHoverChanged: { isHoveringTrailingGutter = $0 },
                            onDragChanged: { deltaX in
                                if !isDraggingTrailingGutter {
                                    isDraggingTrailingGutter = true
                                    trailingDragStartWidth = trailingWidth
                                }
                                let base = trailingDragStartWidth ?? trailingWidth
                                trailingWidth = min(max(base - deltaX, inspectorMinWidth), inspectorMaxWidth).rounded()
                            },
                            onDragEnded: {
                                isDraggingTrailingGutter = false
                                trailingDragStartWidth = nil
                            },
                            onDoubleClick: {
                                trailingWidth = inspectorIdealWidth
                            }
                        )
                        .frame(width: FaberShellMetrics.sidebarGutterHitWidth)
                        .frame(maxHeight: .infinity)
                        .offset(x: trailingDividerX + (divider - FaberShellMetrics.sidebarGutterHitWidth) * 0.5)
                    }
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
        }
        .background(
            FaberWindowBridge(
                coordinator: coordinator,
                leadingVisible: leftSidebarVisible,
                trailingVisible: isInspectorPresented,
                leadingSlotWidth: Double(leadingWidth + FaberShellMetrics.sidebarDividerWidth),
                trailingSlotWidth: Double(trailingWidth + FaberShellMetrics.sidebarDividerWidth),
                minWindowHeight: Double(windowMinHeight),
                userCustomizedWindowFrame: userCustomizedWindowFrame,
                toolbarDisplayMode: toolbarDisplayMode,
                onToolbarDisplayModeChanged: { observed in
                    if toolbarDisplayMode != observed {
                        toolbarDisplayMode = observed
                    }
                },
                onUserDidResizeWindow: {
                    if !userCustomizedWindowFrame {
                        userCustomizedWindowFrame = true
                    }
                }
            )
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        )
        .onChange(of: resetStageRequestCount) { _, _ in
            let leadingSlot = leftSidebarVisible ? Double(leadingWidth + FaberShellMetrics.sidebarDividerWidth) : 0
            let trailingSlot = isInspectorPresented ? Double(trailingWidth + FaberShellMetrics.sidebarDividerWidth) : 0
            coordinator.resetStageToDefaultAspect(
                leadingSlotWidth: leadingSlot,
                trailingSlotWidth: trailingSlot,
                minWindowWidth: Double(FaberShellMetrics.sidebarCollapsedMinWindowWidth),
                minWindowHeight: Double(windowMinHeight),
                animate: !reduceMotion
            )
        }
        .onChange(of: leftSidebarVisible) { _, newValue in
            let otherSlot = coordinator.presentedTrailingVisible
                ? Double(trailingWidth + FaberShellMetrics.sidebarDividerWidth)
                : 0
            coordinator.handleSidebarChange(
                edge: .leading,
                isVisible: newValue,
                sidebarWidth: Double(leadingWidth),
                otherSidebarSlotWidth: otherSlot,
                reduceMotion: reduceMotion
            )
        }
        .onChange(of: isInspectorPresented) { _, newValue in
            let otherSlot = coordinator.presentedLeadingVisible
                ? Double(leadingWidth + FaberShellMetrics.sidebarDividerWidth)
                : 0
            coordinator.handleSidebarChange(
                edge: .trailing,
                isVisible: newValue,
                sidebarWidth: Double(trailingWidth),
                otherSidebarSlotWidth: otherSlot,
                reduceMotion: reduceMotion
            )
        }
        .onChange(of: toolbarDisplayMode) { _, newValue in
            coordinator.applyToolbarDisplayMode(newValue)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .help("Toggle Inspector (⌥⌘I)")
                .accessibilityLabel(isInspectorPresented ? "Hide Inspector" : "Show Inspector")
            }
        }
    }
}

/// Interactive resize gutter handle between sidebar/inspector and center stage.
private struct FaberSidebarResizeHandle: View {
    let onHoverChanged: (Bool) -> Void
    let onDragChanged: (CGFloat) -> Void
    let onDragEnded: () -> Void
    let onDoubleClick: () -> Void

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onHover { hovering in
                onHoverChanged(hovering)
                if hovering {
                    NSCursor.resizeLeftRight.push()
                } else {
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        onDragChanged(value.translation.width)
                    }
                    .onEnded { _ in
                        onDragEnded()
                    }
            )
            .onTapGesture(count: FaberShellMetrics.sidebarResetTapCount) {
                onDoubleClick()
            }
    }
}
