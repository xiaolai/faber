import IconSmithCore
import SwiftUI

/// Mobile context slot for Android Adaptive & HarmonyOS Layered mask switcher (upgraded in Wave 009).
struct AndroidHarmonyContextView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            VStack(spacing: StudioMetrics.spaceMD) {
                if let cgImage = viewModel.fullBleedPreviewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: StudioMetrics.iosIconSize, height: StudioMetrics.iosIconSize)
                        .clipShape(Circle())
                }

                Text("Android Adaptive & HarmonyOS Layered Context")
                    .font(.headline)
            }
            .frame(
                maxWidth: StudioMetrics.contextViewportMaxWidth,
                minHeight: StudioMetrics.contextViewportHeight
            )
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusXL, style: .continuous))

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(StudioMetrics.spaceXL)
    }
}
