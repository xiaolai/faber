import FaberIconCore
import SwiftUI

/// Centered 8-mode horizontal Context Navigator bar inside `CenterStageView`.
/// Supports `Studio`, `macOS`, `Windows`, `Linux`, `iOS`, `Android`, `Web`, and `Optical` (`⌘1`–`⌘8`).
struct ContextNavigatorBar: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: StudioMetrics.spaceXS) {
                ForEach(ContextMode.allCases) { mode in
                    let isSelected = viewModel.contextMode == mode
                    Button {
                        viewModel.contextMode = mode
                    } label: {
                        Text(mode.displayName)
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                            .padding(.horizontal, StudioMetrics.contextNavPillHorizontalPadding)
                            .padding(.vertical, StudioMetrics.contextNavPillVerticalPadding)
                            .background(
                                isSelected ? Color.accentColor.opacity(StudioMetrics.stageSelectionFillOpacity) : Color.clear,
                                in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollEdgeEffectStyle(.none, for: .all)
    }
}
