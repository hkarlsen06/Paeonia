import SwiftUI

/// Explains what sharing the location means before iOS asks for access.
/// Choosing "Not now" is final for automatic prompts in this relationship;
/// sharing remains available from Settings. Both answers look the same and
/// are equally easy to pick, because the law asks for a free choice.
struct LocationSharingPrimerView: View {
    let partnerName: String
    let onShare: () -> Void
    let onNotNow: () -> Void

    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 34
    @ScaledMetric(relativeTo: .largeTitle) private var badgeSize: CGFloat = 76
    @ScaledMetric(relativeTo: .body) private var rowIconSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var rowIconFrame: CGFloat = 28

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
            VStack(spacing: PaeoniaSpacing.space16) {
                Image(systemName: "location.fill")
                    .font(.system(size: iconSize, weight: .semibold))
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .frame(width: badgeSize, height: badgeSize)
                    .background(.paeoniaAccentPrimary.opacity(0.14), in: .circle)
                    .accessibilityHidden(true)

                Text(.locationPermissionPrimerTitle)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
            }

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
                row(
                    symbol: "mappin.and.ellipse",
                    title: .locationPermissionPrimerExactTitle(partnerName),
                    detail: .locationPermissionPrimerExactDetail
                )
                row(
                    symbol: "cloud.sun.fill",
                    title: .locationPermissionPrimerWeatherTitle(partnerName),
                    detail: .locationPermissionPrimerWeatherDetail
                )
                row(
                    symbol: "calendar",
                    title: .locationPermissionPrimerTogetherTitle,
                    detail: .locationPermissionPrimerTogetherDetail
                )
            }
            .padding(PaeoniaSpacing.space20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.radius20))

            Text(.locationPermissionPrimerFootnote)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextTertiary)
                .multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// One thing sharing means: a symbol, what happens, and a short line on how.
    private func row(symbol: String, title: LocalizedStringResource, detail: LocalizedStringResource) -> some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space16) {
            Image(systemName: symbol)
                .font(.system(size: rowIconSize, weight: .semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
                .frame(width: rowIconFrame)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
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
