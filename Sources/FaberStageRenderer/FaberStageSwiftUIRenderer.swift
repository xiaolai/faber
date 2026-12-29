import FaberStageCore
import SwiftUI

/// Pure declarative macOS 26/27 SwiftUI renderer for `stage.mock.v1` screens.
/// Zero AppKit window/view chrome; zero inline magic numbers (uses `FaberStageTokens`).
public struct FaberStageSwiftUIRenderer: View {
    public let document: StageMockDocument
    public let variant: StageVariant
    public let theme: StageTheme
    public let locale: StageLocale
    public let liveControls: Bool
    public let embeddedInSplitView: Bool

    @State private var toggleStates: [String: Bool] = [:]
    @State private var pickerStates: [String: Int] = [:]

    public init(
        document: StageMockDocument,
        variant: StageVariant,
        theme: StageTheme? = nil,
        locale: StageLocale? = nil,
        liveControls: Bool = true,
        embeddedInSplitView: Bool = false
    ) {
        self.document = document
        self.variant = variant
        self.theme = theme ?? StageTheme(rawValue: document.theme) ?? .light
        self.locale = locale ?? StageLocale(rawValue: document.locale) ?? .en
        self.liveControls = liveControls
        self.embeddedInSplitView = embeddedInSplitView
    }

    public var body: some View {
        ZStack {
            ambientCanvasBackground
            renderNode(variant.root)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(\.colorScheme, theme == .dark ? .dark : .light)
        .environment(\.locale, Locale(identifier: locale.foundationIdentifier))
    }

    private var ambientCanvasBackground: some View {
        let washOpacity = theme == .dark
            ? FaberStageTokens.gradientWashOpacityDark
            : FaberStageTokens.gradientWashOpacityLight
        return ZStack {
            Color(nsColor: .windowBackgroundColor)
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(washOpacity),
                    Color.clear,
                    Color.cyan.opacity(washOpacity * 0.5),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        .ignoresSafeArea()
    }

    private func renderNode(_ node: StageNode) -> AnyView {
        guard let kind = node.kind else {
            return AnyView(EmptyView())
        }
        switch kind {
        case .navigationSplit:
            return AnyView(renderNavigationSplit(node))
        case .sidebar:
            return AnyView(renderSidebar(node))
        case .detail:
            return AnyView(renderDetail(node))
        case .inspector:
            return AnyView(renderInspector(node))
        case .toolbar:
            return AnyView(renderToolbar(node))
        case .list:
            return AnyView(renderList(node))
        case .form:
            return AnyView(renderForm(node))
        case .section:
            return AnyView(renderSection(node))
        case .card:
            return AnyView(renderCard(node))
        case .glassGroup:
            return AnyView(renderGlassGroup(node))
        case .metric:
            return AnyView(renderMetric(node))
        case .button:
            return AnyView(renderButton(node))
        case .toggle:
            return AnyView(renderToggle(node))
        case .picker:
            return AnyView(renderPicker(node))
        case .badge:
            return AnyView(renderBadge(node))
        case .emptyState:
            return AnyView(renderEmptyState(node))
        case .banner:
            return AnyView(renderBanner(node))
        case .vstack:
            return AnyView(renderVStack(node))
        case .hstack:
            return AnyView(renderHStack(node))
        case .scroll:
            return AnyView(renderScroll(node))
        case .spacer:
            return AnyView(Spacer(minLength: FaberStageTokens.spaceSM))
        case .text:
            return AnyView(renderText(node))
        }
    }

    // MARK: - Containers & Chrome

    private func renderNavigationSplit(_ node: StageNode) -> AnyView {
        let children = node.children ?? []
        let sidebar = children.first { $0.kind == .sidebar }
        let detail = children.first { $0.kind == .detail }
        let inspector = children.first { $0.kind == .inspector }

        if liveControls && !embeddedInSplitView {
            return AnyView(
                NavigationSplitView {
                    if let sidebar {
                        renderSidebar(sidebar)
                            .navigationSplitViewColumnWidth(
                                min: FaberStageTokens.sidebarMinWidth,
                                ideal: FaberStageTokens.sidebarIdealWidth,
                                max: FaberStageTokens.sidebarMaxWidth
                            )
                    }
                } detail: {
                    if let detail {
                        renderDetail(detail)
                    }
                }
                .navigationTitle(document.resolvedTitle(for: locale))
                .modifier(OptionalInspectorModifier(inspector: inspector.map { renderInspector($0) }))
            )
        } else {
            return AnyView(
                HStack(spacing: FaberStageTokens.zero) {
                    if let sidebar {
                        renderSidebar(sidebar)
                            .frame(width: FaberStageTokens.sidebarIdealWidth)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                            .background(.ultraThinMaterial)
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(width: FaberStageTokens.hairlineWidth)
                    }
                    if let detail {
                        renderDetail(detail)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    if let inspector {
                        Rectangle()
                            .fill(Color(nsColor: .separatorColor))
                            .frame(width: FaberStageTokens.hairlineWidth)
                        renderInspector(inspector)
                            .frame(width: FaberStageTokens.inspectorIdealWidth)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                            .background(.thinMaterial)
                    }
                }
            )
        }
    }

    private func renderSidebar(_ node: StageNode) -> AnyView {
        let children = node.children ?? []
        return AnyView(VStack(alignment: .leading, spacing: FaberStageTokens.spaceSM) {
            if let title = node.resolvedTitle(for: locale), !title.isEmpty {
                HStack(spacing: FaberStageTokens.spaceSM) {
                    if let symbol = node.symbol {
                        Image(systemName: symbol)
                            .foregroundStyle(Color.accentColor)
                            .font(.system(size: FaberStageTokens.symbolMedium, weight: .semibold))
                    }
                    Text(title)
                        .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, FaberStageTokens.spaceMD)
                .padding(.top, FaberStageTokens.spaceLG)
                .padding(.bottom, FaberStageTokens.spaceXS)
            }
            if liveControls {
                List {
                    ForEach(children) { child in
                        sidebarRow(child)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(
                                top: FaberStageTokens.spaceXXS,
                                leading: FaberStageTokens.spaceXS,
                                bottom: FaberStageTokens.spaceXXS,
                                trailing: FaberStageTokens.spaceXS
                            ))
                    }
                }
                .listStyle(.sidebar)
            } else {
                VStack(alignment: .leading, spacing: FaberStageTokens.spaceXXS) {
                    ForEach(children) { child in
                        sidebarRow(child)
                    }
                }
                .padding(.horizontal, FaberStageTokens.spaceSM)
            }
            Spacer(minLength: FaberStageTokens.zero)
            if let footer = node.resolvedSubtitle(for: locale), !footer.isEmpty {
                Text(footer)
                    .font(.system(size: FaberStageTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, FaberStageTokens.spaceMD)
                    .padding(.bottom, FaberStageTokens.spaceMD)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading))
    }

    private func sidebarRow(_ child: StageNode) -> AnyView {
        let isSelected = child.selected == true
        let tint = toneColor(child.tone)
        if child.kind == .section {
            return AnyView(
                VStack(alignment: .leading, spacing: FaberStageTokens.spaceXXS) {
                    if let header = child.resolvedTitle(for: locale) {
                        Text(header)
                            .font(.system(size: FaberStageTokens.fontCaption, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .padding(.horizontal, FaberStageTokens.spaceSM)
                            .padding(.top, FaberStageTokens.spaceSM)
                    }
                    ForEach(child.children ?? []) { nested in
                        sidebarRow(nested)
                    }
                }
            )
        }
        return AnyView(
            HStack(spacing: FaberStageTokens.spaceSM) {
                Image(systemName: child.symbol ?? "circle.fill")
                    .font(.system(size: FaberStageTokens.symbolMedium, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : tint)
                    .frame(width: FaberStageTokens.spaceXL)
                Text(child.resolvedTitle(for: locale) ?? "")
                    .font(.system(size: FaberStageTokens.fontBody, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: FaberStageTokens.spaceXXS)
                if let badge = child.resolvedValue(for: locale), !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: FaberStageTokens.fontCaption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                        .padding(.horizontal, FaberStageTokens.spaceXS)
                        .padding(.vertical, FaberStageTokens.microGap)
                        .background(
                            (isSelected ? Color.accentColor : Color.secondary)
                                .opacity(FaberStageTokens.badgeFillOpacity),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, FaberStageTokens.spaceSM)
            .padding(.vertical, FaberStageTokens.spaceXS)
            .background(
                isSelected
                    ? Color.accentColor.opacity(FaberStageTokens.sidebarRowOpacity)
                    : Color.clear,
                in: RoundedRectangle(cornerRadius: FaberStageTokens.radiusSM)
            )
        )
    }

    private func renderDetail(_ node: StageNode) -> some View {
        let children = node.children ?? []
        let content = VStack(alignment: .leading, spacing: FaberStageTokens.spaceLG) {
            if let title = node.resolvedTitle(for: locale), !title.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: FaberStageTokens.spaceMD) {
                    VStack(alignment: .leading, spacing: FaberStageTokens.spaceXXS) {
                        Text(title)
                            .font(.system(size: FaberStageTokens.fontHeroTitle, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: FaberStageTokens.fontSubheadline))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: FaberStageTokens.spaceSM)
                    if let tag = node.resolvedValue(for: locale), !tag.isEmpty {
                        pillBadge(text: tag, symbol: node.symbol ?? "sparkles", tone: node.tone ?? .accent)
                    }
                }
            }
            ForEach(children) { child in
                renderNode(child)
            }
            Spacer(minLength: FaberStageTokens.zero)
        }
        .padding(FaberStageTokens.spaceXL)
        .frame(maxWidth: .infinity, alignment: .topLeading)

        return Group {
            if liveControls {
                ScrollView(.vertical, showsIndicators: false) {
                    content
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }

    private func renderInspector(_ node: StageNode) -> some View {
        let children = node.children ?? []
        return VStack(alignment: .leading, spacing: FaberStageTokens.spaceMD) {
            if let title = node.resolvedTitle(for: locale), !title.isEmpty {
                HStack(spacing: FaberStageTokens.spaceSM) {
                    Image(systemName: node.symbol ?? "slider.horizontal.3")
                        .font(.system(size: FaberStageTokens.symbolMedium, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                    Text(title)
                        .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                Rectangle()
                    .fill(Color(nsColor: .separatorColor))
                    .frame(height: FaberStageTokens.hairlineWidth)
            }
            ForEach(children) { child in
                renderNode(child)
            }
            Spacer(minLength: FaberStageTokens.zero)
        }
        .padding(FaberStageTokens.spaceLG)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func renderToolbar(_ node: StageNode) -> some View {
        HStack(alignment: .center, spacing: FaberStageTokens.spaceSM) {
            ForEach(node.children ?? []) { child in
                renderNode(child)
            }
        }
        .padding(.horizontal, FaberStageTokens.spaceMD)
        .padding(.vertical, FaberStageTokens.spaceSM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(NativeGlassSurface(radius: FaberStageTokens.radiusLG, liveControls: liveControls))
    }

    private func renderList(_ node: StageNode) -> some View {
        VStack(alignment: .leading, spacing: FaberStageTokens.zero) {
            let children = node.children ?? []
            ForEach(Array(children.enumerated()), id: \.element.id) { index, child in
                listRow(child)
                if index < children.count - 1 {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(height: FaberStageTokens.hairlineWidth)
                        .padding(.leading, FaberStageTokens.listDividerLeading)
                }
            }
        }
        .background(
            Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: FaberStageTokens.radiusMD)
        )
        .overlay(surfaceStroke(cornerRadius: FaberStageTokens.radiusMD))
    }

    private func listRow(_ child: StageNode) -> some View {
        if child.kind == .card || child.kind == .hstack || child.kind == .toggle || child.kind == .picker {
            return AnyView(
                renderNode(child)
                    .padding(.horizontal, FaberStageTokens.spaceMD)
                    .padding(.vertical, FaberStageTokens.spaceSM)
            )
        }
        return AnyView(
            HStack(spacing: FaberStageTokens.spaceMD) {
                Image(systemName: child.symbol ?? "app.fill")
                    .font(.system(size: FaberStageTokens.symbolMedium, weight: .semibold))
                    .foregroundStyle(toneColor(child.tone))
                    .frame(width: FaberStageTokens.spaceXL, height: FaberStageTokens.spaceXL)
                    .background(
                        toneColor(child.tone).opacity(FaberStageTokens.badgeFillOpacity),
                        in: RoundedRectangle(cornerRadius: FaberStageTokens.radiusXS)
                    )
                VStack(alignment: .leading, spacing: FaberStageTokens.microGap) {
                    Text(child.resolvedTitle(for: locale) ?? "")
                        .font(.system(size: FaberStageTokens.fontBody, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = child.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: FaberStageTokens.fontCaption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: FaberStageTokens.spaceSM)
                if let val = child.resolvedValue(for: locale), !val.isEmpty {
                    pillBadge(text: val, symbol: child.kind == .badge ? (child.symbol ?? "checkmark.circle.fill") : "checkmark.circle.fill", tone: child.tone ?? .success)
                }
            }
            .padding(.horizontal, FaberStageTokens.spaceMD)
            .padding(.vertical, FaberStageTokens.spaceSM)
        )
    }

    private func renderForm(_ node: StageNode) -> some View {
        VStack(alignment: .leading, spacing: FaberStageTokens.spaceMD) {
            ForEach(node.children ?? []) { child in
                renderNode(child)
            }
        }
    }

    private func renderSection(_ node: StageNode) -> some View {
        VStack(alignment: .leading, spacing: FaberStageTokens.spaceSM) {
            if let title = node.resolvedTitle(for: locale), !title.isEmpty {
                HStack(spacing: FaberStageTokens.spaceXS) {
                    if let symbol = node.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: FaberStageTokens.symbolSmall, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(title)
                        .font(.system(size: FaberStageTokens.fontSubheadline, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: FaberStageTokens.fontCaption))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, FaberStageTokens.spaceXXS)
            }
            VStack(alignment: .leading, spacing: FaberStageTokens.spaceSM) {
                ForEach(node.children ?? []) { child in
                    renderNode(child)
                }
            }
            .padding(FaberStageTokens.spaceMD)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(ControlSurfaceModifier(radius: FaberStageTokens.radiusMD))
        }
    }

    private func renderCard(_ node: StageNode) -> some View {
        let isFloatingGlass = node.spacing == "glass"
        return VStack(alignment: .leading, spacing: FaberStageTokens.spaceMD) {
            if let title = node.resolvedTitle(for: locale), !title.isEmpty {
                HStack(spacing: FaberStageTokens.spaceSM) {
                    if let symbol = node.symbol {
                        Image(systemName: symbol)
                            .font(.system(size: FaberStageTokens.symbolMedium, weight: .semibold))
                            .foregroundStyle(toneColor(node.tone))
                    }
                    VStack(alignment: .leading, spacing: FaberStageTokens.microGap) {
                        Text(title)
                            .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: FaberStageTokens.fontCaption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if let value = node.resolvedValue(for: locale), !value.isEmpty {
                        pillBadge(text: value, symbol: "checkmark.seal.fill", tone: node.tone ?? .accent)
                    }
                }
            }
            ForEach(node.children ?? []) { child in
                renderNode(child)
            }
        }
        .padding(FaberStageTokens.spaceLG)
        .frame(
            minWidth: isFloatingGlass ? FaberStageTokens.floatingInspectorWidth : nil,
            maxWidth: isFloatingGlass ? FaberStageTokens.floatingInspectorWidth : .infinity,
            alignment: .leading
        )
        .modifier(CardSurfaceModifier(isFloatingGlass: isFloatingGlass, cornerRadius: FaberStageTokens.radiusLG, liveControls: liveControls))
    }

    private func renderGlassGroup(_ node: StageNode) -> some View {
        Group {
            if liveControls {
                if #available(macOS 26, *) {
                    GlassEffectContainer(spacing: FaberStageTokens.spaceSM) {
                        glassGroupContent(node)
                    }
                } else {
                    glassGroupContent(node)
                }
            } else {
                glassGroupContent(node)
            }
        }
    }

    private func glassGroupContent(_ node: StageNode) -> some View {
        HStack(alignment: .center, spacing: FaberStageTokens.spaceMD) {
            ForEach(node.children ?? []) { child in
                renderNode(child)
            }
        }
        .padding(FaberStageTokens.spaceMD)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(NativeGlassSurface(radius: FaberStageTokens.radiusLG, liveControls: liveControls))
    }

    private func renderVStack(_ node: StageNode) -> some View {
        let gap = resolvedSpacing(node.spacing)
        let centered = node.spacing == "focused"
        let isRootStack = node.id == variant.root.id
        return VStack(alignment: centered ? .center : .leading, spacing: gap) {
            VStack(alignment: .leading, spacing: gap) {
                ForEach(node.children ?? []) { child in
                    renderNode(child)
                }
            }
            .frame(maxWidth: centered ? FaberStageTokens.focusedMaxWidth : .infinity, alignment: .leading)
        }
        .frame(
            maxWidth: .infinity,
            maxHeight: (centered || isRootStack) ? .infinity : nil,
            alignment: centered ? .top : .topLeading
        )
        .padding((centered || isRootStack) ? FaberStageTokens.spaceXXL : FaberStageTokens.zero)
    }

    private func renderHStack(_ node: StageNode) -> some View {
        HStack(alignment: node.spacing == "top" ? .top : .center, spacing: resolvedSpacing(node.spacing)) {
            ForEach(node.children ?? []) { child in
                renderNode(child)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func renderScroll(_ node: StageNode) -> some View {
        let content = VStack(alignment: .leading, spacing: FaberStageTokens.spaceMD) {
            ForEach(node.children ?? []) { child in
                renderNode(child)
            }
        }
        return Group {
            if liveControls {
                ScrollView(.vertical) {
                    content
                }
            } else {
                content
            }
        }
    }

    // MARK: - Leaf Native Controls

    private func renderMetric(_ node: StageNode) -> some View {
        let tint = toneColor(node.tone)
        let valueText = Text(node.resolvedValue(for: locale) ?? "")
            .font(.system(size: FaberStageTokens.fontMetricValue, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(FaberStageTokens.metricValueMinScaleFactor)
            .layoutPriority(1)
        let deltaText = node.delta.flatMap { delta -> Text? in
            delta.isEmpty ? nil : Text(delta)
        }
        return VStack(alignment: .leading, spacing: FaberStageTokens.spaceXS) {
            HStack(spacing: FaberStageTokens.spaceXS) {
                Image(systemName: node.symbol ?? "chart.bar.fill")
                    .font(.system(size: FaberStageTokens.symbolSmall, weight: .semibold))
                    .foregroundStyle(tint)
                Text(node.resolvedTitle(for: locale) ?? "")
                    .font(.system(size: FaberStageTokens.fontSubheadline, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let deltaText {
                let deltaBadge = deltaText
                    .font(.system(size: FaberStageTokens.fontCaption, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .padding(.horizontal, FaberStageTokens.spaceXS)
                    .padding(.vertical, FaberStageTokens.microGap)
                    .background(tint.opacity(FaberStageTokens.badgeFillOpacity), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: FaberStageTokens.spaceSM) {
                        valueText
                            .fixedSize(horizontal: true, vertical: false)
                        deltaBadge
                    }
                    VStack(alignment: .leading, spacing: FaberStageTokens.spaceXXS) {
                        valueText
                        deltaBadge
                    }
                }
            } else {
                valueText
            }
            if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: FaberStageTokens.fontCaption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(FaberStageTokens.spaceMD)
        .frame(minWidth: FaberStageTokens.metricCardMinWidth, maxWidth: .infinity, alignment: .leading)
        .modifier(ControlSurfaceModifier(radius: FaberStageTokens.radiusMD))
    }

    private func renderButton(_ node: StageNode) -> some View {
        let title = node.resolvedTitle(for: locale) ?? ""
        let style = node.buttonStyle ?? .bordered
        return Group {
            if liveControls {
                let button = Button {} label: {
                    HStack(spacing: FaberStageTokens.spaceXS) {
                        if let symbol = node.symbol, !symbol.isEmpty {
                            Image(systemName: symbol)
                        }
                        if !title.isEmpty {
                            Text(title)
                                .lineLimit(1)
                        }
                    }
                    .frame(minHeight: FaberStageTokens.compactControlMinHeight)
                }
                applyNativeButtonStyle(button, variant: style)
            } else {
                HStack(spacing: FaberStageTokens.spaceXS) {
                    if let symbol = node.symbol, !symbol.isEmpty {
                        Image(systemName: symbol)
                            .font(.system(size: FaberStageTokens.symbolSmall, weight: .semibold))
                    }
                    if !title.isEmpty {
                        Text(title)
                            .font(.system(size: FaberStageTokens.fontSubheadline, weight: .medium))
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(isProminent(style) ? Color.white : Color.primary)
                .padding(.horizontal, FaberStageTokens.spaceMD)
                .padding(.vertical, FaberStageTokens.spaceXS)
                .background(
                    isProminent(style)
                        ? AnyShapeStyle(Color.accentColor)
                        : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        Color.primary.opacity(isProminent(style) ? 0 : strokeOpacity),
                        lineWidth: FaberStageTokens.strokeWidth
                    )
                )
            }
        }
    }

    @ViewBuilder
    private func applyNativeButtonStyle<V: View>(_ view: V, variant: StageButtonVariant) -> some View {
        switch variant {
        case .borderedProminent:
            view.buttonStyle(.borderedProminent)
        case .glassProminent:
            if #available(macOS 26, *) {
                view.buttonStyle(.glassProminent)
            } else {
                view.buttonStyle(.borderedProminent)
            }
        case .glass:
            if #available(macOS 26, *) {
                view.buttonStyle(.glass)
            } else {
                view.buttonStyle(.bordered)
            }
        case .plain:
            view.buttonStyle(.plain)
        case .bordered:
            view.buttonStyle(.bordered)
        }
    }

    private func renderToggle(_ node: StageNode) -> some View {
        let title = node.resolvedTitle(for: locale) ?? ""
        let binding = Binding<Bool>(
            get: { toggleStates[node.id] ?? (node.isOn ?? false) },
            set: { toggleStates[node.id] = $0 }
        )
        return Group {
            if liveControls {
                Toggle(isOn: binding) {
                    VStack(alignment: .leading, spacing: FaberStageTokens.microGap) {
                        Text(title)
                            .font(.system(size: FaberStageTokens.fontBody))
                            .foregroundStyle(.primary)
                        if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: FaberStageTokens.fontCaption))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .toggleStyle(.switch)
            } else {
                let on = binding.wrappedValue
                HStack(spacing: FaberStageTokens.spaceSM) {
                    VStack(alignment: .leading, spacing: FaberStageTokens.microGap) {
                        Text(title)
                            .font(.system(size: FaberStageTokens.fontBody))
                            .foregroundStyle(.primary)
                        if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: FaberStageTokens.fontCaption))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    ZStack(alignment: on ? .trailing : .leading) {
                        Capsule()
                            .fill(on ? Color.accentColor : Color.secondary.opacity(FaberStageTokens.strokeOpacityDark))
                            .frame(width: FaberStageTokens.spaceHero, height: FaberStageTokens.switchTrackHeight)
                        Circle()
                            .fill(Color.white)
                            .frame(width: FaberStageTokens.spaceMD, height: FaberStageTokens.spaceMD)
                            .padding(.horizontal, FaberStageTokens.microGap)
                    }
                }
            }
        }
    }

    private func renderPicker(_ node: StageNode) -> some View {
        let options = node.resolvedOptions(for: locale)
        let title = node.resolvedTitle(for: locale) ?? ""
        let defaultIdx = min(max(0, node.selectedOption ?? 0), max(0, options.count - 1))
        let binding = Binding<Int>(
            get: { pickerStates[node.id] ?? defaultIdx },
            set: { pickerStates[node.id] = $0 }
        )
        return Group {
            if liveControls && options.count >= 2 && node.pickerStyle == "segmented" {
                Picker(title, selection: binding) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
                        Text(option).tag(idx)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } else if liveControls {
                Picker(title, selection: binding) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
                        Text(option).tag(idx)
                    }
                }
                .pickerStyle(.menu)
            } else {
                HStack(spacing: FaberStageTokens.spaceXXS) {
                    ForEach(Array(options.enumerated()), id: \.offset) { idx, option in
                        let selected = idx == binding.wrappedValue
                        Text(option)
                            .font(.system(size: FaberStageTokens.fontSubheadline, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.primary : Color.secondary)
                            .padding(.horizontal, FaberStageTokens.spaceMD)
                            .padding(.vertical, FaberStageTokens.spaceXS)
                            .background(
                                selected ? Color(nsColor: .controlBackgroundColor) : Color.clear,
                                in: RoundedRectangle(cornerRadius: FaberStageTokens.radiusSM)
                            )
                    }
                }
                .padding(FaberStageTokens.spaceXXS)
                .background(
                    Color.secondary.opacity(FaberStageTokens.badgeFillOpacity),
                    in: RoundedRectangle(cornerRadius: FaberStageTokens.toggleRowCornerRadius)
                )
            }
        }
    }

    private func renderBadge(_ node: StageNode) -> some View {
        pillBadge(
            text: node.resolvedTitle(for: locale) ?? "",
            symbol: node.symbol ?? "checkmark.circle.fill",
            tone: node.tone ?? .accent
        )
    }

    private func renderEmptyState(_ node: StageNode) -> some View {
        ContentUnavailableView {
            Label(
                node.resolvedTitle(for: locale) ?? "",
                systemImage: node.symbol ?? "tray"
            )
        } description: {
            if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                Text(subtitle)
            }
        }
        .padding(FaberStageTokens.spaceXL)
        .frame(maxWidth: .infinity)
    }

    private func renderBanner(_ node: StageNode) -> some View {
        let tint = toneColor(node.tone)
        let children = node.children ?? []
        let headerBlock = HStack(alignment: .top, spacing: FaberStageTokens.spaceMD) {
            Image(systemName: node.symbol ?? "info.circle.fill")
                .font(.system(size: FaberStageTokens.symbolLarge, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: FaberStageTokens.microGap) {
                Text(node.resolvedTitle(for: locale) ?? "")
                    .font(.system(size: FaberStageTokens.fontCardTitle, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle = node.resolvedSubtitle(for: locale), !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: FaberStageTokens.fontSubheadline))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
        }
        return Group {
            if children.isEmpty {
                headerBlock
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: FaberStageTokens.spaceMD) {
                        headerBlock
                        Spacer(minLength: FaberStageTokens.spaceSM)
                        ForEach(children) { child in
                            renderNode(child)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    VStack(alignment: .leading, spacing: FaberStageTokens.spaceSM) {
                        headerBlock
                        HStack(spacing: FaberStageTokens.spaceSM) {
                            ForEach(children) { child in
                                renderNode(child)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
            }
        }
        .padding(FaberStageTokens.spaceMD)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(TintedBannerSurfaceModifier(tint: tint, radius: FaberStageTokens.radiusMD))
    }

    private func renderText(_ node: StageNode) -> some View {
        let text = node.resolvedTitle(for: locale) ?? ""
        return Text(text)
            .font(fontForRole(node.textRole ?? .body))
            .foregroundStyle(node.tone == .neutral ? .secondary : (node.tone == nil ? .primary : toneColor(node.tone)))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Helpers

    private func pillBadge(text: String, symbol: String, tone: StageTone) -> some View {
        let tint = toneColor(tone)
        return HStack(spacing: FaberStageTokens.spaceXXS) {
            Image(systemName: symbol)
                .font(.system(size: FaberStageTokens.symbolSmall, weight: .semibold))
            Text(text)
                .font(.system(size: FaberStageTokens.fontCaption, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, FaberStageTokens.spaceSM)
        .padding(.vertical, FaberStageTokens.spaceXXS)
        .background(tint.opacity(FaberStageTokens.badgeFillOpacity), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
    }

    private var strokeOpacity: Double {
        theme == .dark ? FaberStageTokens.strokeOpacityDark : FaberStageTokens.strokeOpacityLight
    }

    private func surfaceStroke(cornerRadius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .stroke(Color.primary.opacity(strokeOpacity), lineWidth: FaberStageTokens.strokeWidth)
    }

    private func toneColor(_ tone: StageTone?) -> Color {
        switch tone {
        case .success: return .green
        case .warning: return .orange
        case .error: return .red
        case .info: return .blue
        case .neutral: return .secondary
        case .accent, .none: return .accentColor
        }
    }

    private func isProminent(_ variant: StageButtonVariant) -> Bool {
        variant == .borderedProminent || variant == .glassProminent
    }

    private func resolvedSpacing(_ key: String?) -> CGFloat {
        switch key {
        case "xs": return FaberStageTokens.spaceXS
        case "sm": return FaberStageTokens.spaceSM
        case "lg": return FaberStageTokens.spaceLG
        case "xl": return FaberStageTokens.spaceXL
        default: return FaberStageTokens.spaceMD
        }
    }

    private func fontForRole(_ role: StageTextRole) -> Font {
        switch role {
        case .largeTitle: return .largeTitle.weight(.bold)
        case .title: return .title.weight(.bold)
        case .title2: return .title2.weight(.semibold)
        case .title3: return .title3.weight(.semibold)
        case .headline: return .headline
        case .body: return .body
        case .callout: return .callout
        case .subheadline: return .subheadline
        case .footnote: return .footnote
        case .caption: return .caption
        }
    }
}

private struct ControlSurfaceModifier: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let opacity = colorScheme == .dark
            ? FaberStageTokens.strokeOpacityDark
            : FaberStageTokens.strokeOpacityLight
        content
            .background(
                Color(nsColor: .controlBackgroundColor),
                in: RoundedRectangle(cornerRadius: radius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .stroke(Color.primary.opacity(opacity), lineWidth: FaberStageTokens.strokeWidth)
            )
    }
}

private struct TintedBannerSurfaceModifier: ViewModifier {
    let tint: Color
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                tint.opacity(FaberStageTokens.bannerFillOpacity),
                in: RoundedRectangle(cornerRadius: radius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .stroke(tint.opacity(FaberStageTokens.strokeOpacityDark), lineWidth: FaberStageTokens.strokeWidth)
            )
    }
}

private struct NativeGlassSurface: ViewModifier {
    let radius: CGFloat
    let liveControls: Bool
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if liveControls {
            if #available(macOS 26, *) {
                content
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius))
            } else {
                frostedFallback(content)
            }
        } else {
            frostedFallback(content)
        }
    }

    private func frostedFallback(_ content: Content) -> some View {
        let fillOpacity = colorScheme == .dark
            ? FaberStageTokens.glassFallbackFillDark
            : FaberStageTokens.glassFallbackFillLight
        let highlightOpacity = colorScheme == .dark
            ? FaberStageTokens.glassHighlightDark
            : FaberStageTokens.glassHighlightLight
        let borderOpacity = colorScheme == .dark
            ? FaberStageTokens.strokeOpacityDark
            : FaberStageTokens.strokeOpacityLight
        return content
            .background(
                Color(nsColor: .controlBackgroundColor).opacity(fillOpacity),
                in: RoundedRectangle(cornerRadius: radius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(highlightOpacity),
                                Color.primary.opacity(borderOpacity),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: FaberStageTokens.strokeWidth
                    )
            )
            .shadow(
                color: Color.black.opacity(FaberStageTokens.ambientShadowOpacity),
                radius: FaberStageTokens.ambientShadowRadius,
                x: FaberStageTokens.zero,
                y: FaberStageTokens.ambientShadowOffsetY
            )
    }
}

private struct CardSurfaceModifier: ViewModifier {
    let isFloatingGlass: Bool
    let cornerRadius: CGFloat
    let liveControls: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isFloatingGlass {
            content
                .modifier(NativeGlassSurface(radius: cornerRadius, liveControls: liveControls))
        } else {
            content
                .modifier(ControlSurfaceModifier(radius: cornerRadius))
        }
    }
}

private struct OptionalInspectorModifier<InspectorContent: View>: ViewModifier {
    let inspector: InspectorContent?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let inspector {
            content
                .inspector(isPresented: .constant(true)) {
                    inspector
                        .inspectorColumnWidth(
                            min: FaberStageTokens.inspectorMinWidth,
                            ideal: FaberStageTokens.inspectorIdealWidth,
                            max: FaberStageTokens.inspectorMaxWidth
                        )
                }
        } else {
            content
        }
    }
}
