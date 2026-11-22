import SwiftUI

/// Explains what sharing the location means before iOS asks for access.
/// Choosing "Not now" is final for automatic prompts in this relationship;
/// sharing remains available from Settings. Both answers look the same and
/// are equally easy to pick, because the law asks for a free choice.
struct LocationSharingPrimerView: View {
    let partnerName: String
    let onShare: () -> Void
    let onNotNow: () -> Void

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 46

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: PaeoniaSpacing.space24) {
                    Spacer(minLength: PaeoniaSpacing.space24)
                    message
                    Spacer(minLength: PaeoniaSpacing.space32)
                    actions
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
                .padding(.vertical, PaeoniaSpacing.space24)
                .frame(minHeight: proxy.size.height)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .interactiveDismissDisabled()
    }

    private var message: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            Image(systemName: "location.fill")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .accessibilityHidden(true)

            VStack(spacing: PaeoniaSpacing.space12) {
                Text(.locationPermissionPrimerTitle)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)

                Text(.locationPermissionPrimerMessage(partnerName))
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)

                Text(.locationPermissionPrimerTogether)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)

                Text(.locationPermissionPrimerWeather(partnerName))
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)

                Text(.locationPermissionPrimerFootnote)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextTertiary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actions: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Button(action: onShare) {
                Text(.locationPermissionPrimerShare)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())

            Button(action: onNotNow) {
                Text(.locationPermissionPrimerNotNow)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
        }
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .sheet(isPresented: .constant(true)) {
            LocationSharingPrimerView(
                partnerName: "Robin",
                onShare: {},
                onNotNow: {}
            )
        }
        .preferredColorScheme(.dark)
}
#endif
