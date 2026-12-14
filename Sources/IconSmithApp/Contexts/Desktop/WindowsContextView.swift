import IconSmithCore
import SwiftUI

/// Desktop context slot for Windows 11 Taskbar + System Tray preview (upgraded in Wave 008).
struct WindowsContextView: View {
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
                        .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.radiusSM, style: .continuous))
                }

                if let tray = viewModel.trayPreviewLight {
                    HStack(spacing: StudioMetrics.spaceSM) {
                        Image(decorative: tray, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
                        Text("16 / 24 / 32 px Windows tray.ico")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Windows 11 Taskbar & System Tray Context")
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
