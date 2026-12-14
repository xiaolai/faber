import IconSmithCore
import SwiftUI

/// Desktop context slot for macOS Dock + Top Menu Bar preview.
/// Wave 008 upgrades this view with live `NSWorkspace.shared.icon(forFile:)` system icons and Menu Bar tray.
struct MacOSContextView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            VStack(spacing: StudioMetrics.spaceMD) {
                if let cgImage = viewModel.previewImage {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: StudioMetrics.dockTileFrameSize, height: StudioMetrics.dockTileFrameSize)
                }

                if let tray = viewModel.trayPreviewLight {
                    HStack(spacing: StudioMetrics.spaceSM) {
                        Image(decorative: tray, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
                        Text("18 pt Menu Bar Template")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("macOS Dock & Menu Bar Context")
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
