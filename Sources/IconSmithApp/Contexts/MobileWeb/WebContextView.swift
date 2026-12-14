import IconSmithCore
import SwiftUI

/// Web context slot for Browser Tab Strip, Bookmarks Bar & Safari Web Clip preview (upgraded in Wave 009).
struct WebContextView: View {
    @Bindable var viewModel: StudioViewModel

    var body: some View {
        VStack(spacing: StudioMetrics.spaceLG) {
            Spacer()

            VStack(spacing: StudioMetrics.spaceMD) {
                if let cgImage = viewModel.fullBleedPreviewImage {
                    HStack(spacing: StudioMetrics.spaceSM) {
                        Image(decorative: cgImage, scale: 1.0)
                            .resizable()
                            .interpolation(.high)
                            .aspectRatio(contentMode: .fit)
                            .frame(width: StudioMetrics.trayPreview18Size, height: StudioMetrics.trayPreview18Size)
                            .clipShape(RoundedRectangle(cornerRadius: StudioMetrics.spaceXS, style: .continuous))
                        Text("\(viewModel.project.name) — favicon.ico & favicon.svg")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("Web Browser Tab, Bookmarks & Safari Web Clip Context")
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
