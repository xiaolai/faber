import IconSmithCore
import SwiftUI

/// Mobile context slot for iOS Home Screen + Settings/Notification strip (upgraded in Wave 009).
struct IOSContextView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            VStack(spacing: StudioMetrics.spaceMD) {
                if let cgImage = viewModel.fullBleedPreviewImage {
                    let size = StudioMetrics.iosIconSize
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: size * StudioMetrics.radiusIOSIconRatio, style: .continuous))
                }

                Text("iOS Home Screen, Settings (29 pt) & Notification (20 pt)")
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
