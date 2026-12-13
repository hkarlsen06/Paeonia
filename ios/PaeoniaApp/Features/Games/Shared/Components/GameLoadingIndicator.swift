import SwiftUI

/// Keep the indicator's space during a quick read so the layout stays still.
struct GameLoadingIndicator: View {
    var body: some View {
        PaeoniaLoadingState {
            ProgressView()
                .tint(.paeoniaAccentPrimary)
        }
    }
}

/// A history read shows neutral rows until the real titles and dates arrive.
struct GameHistoryPlaceholder: View {
    var body: some View {
        PaeoniaLoadingState {
            VStack(spacing: PaeoniaSpacing.space12) {
                ForEach(0 ..< 3) { _ in
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                        PaeoniaSkeletonLine(width: 164, height: PaeoniaSpacing.space16)
                        PaeoniaSkeletonLine(width: 96)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(PaeoniaSpacing.cardContentPadding)
                    .background(.paeoniaSurfaceSecondary, in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16))
                }
            }
        }
    }
}
