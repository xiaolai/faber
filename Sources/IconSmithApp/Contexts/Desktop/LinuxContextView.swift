import IconSmithCore
import SwiftUI

/// Desktop context slot for Linux GNOME Top Bar + Dash preview (upgraded in Wave 008).
struct LinuxContextView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            VStack(spacing: StudioMetrics.spaceMD) {
                if let cgImage = viewModel.fullBleedPreviewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: StudioMetrics.dockIconSize, height: StudioMetrics.dockIconSize)
                        .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusMD, style: .continuous))
                }

                if let tray = viewModel.trayPreviewDark {
                    HStack(spacing: StudioMetrics.spaceSM) {
                        Image(decorative: tray, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: StudioMetrics.trayPreview22Size, height: StudioMetrics.trayPreview22Size)
                            .padding(StudioMetrics.spaceXS)
                            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous))
                        Text("22 px GNOME Symbolic Status Icon")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Linux GNOME Top Bar & Dash Context")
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
