import SwiftUI

/// The mark sits flat in the center of the bar, with no button behind it.
struct PaeoniaToolbarMark: ToolbarContent {
    var body: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Image(.paeoniaMark)
                .resizable()
                .scaledToFit()
                .frame(height: 22)
                .accessibilityHidden(true)
        }
        .sharedBackgroundVisibility(.hidden)
    }
}

struct PaeoniaWordmark: View {
    private static let baselineSize: CGFloat = 36

    private let title: LocalizedStringResource
    private let minimumScaleFactor: CGFloat
    private let sizeRatio: CGFloat

    @ScaledMetric(relativeTo: .largeTitle) private var scaledBaselineSize: CGFloat = 36

    private var scaledSize: CGFloat {
        scaledBaselineSize * sizeRatio
    }

    init(
        _ title: LocalizedStringResource = .appTitle,
        size: CGFloat = 36,
        minimumScaleFactor: CGFloat = 0.6
    ) {
        self.title = title
        self.minimumScaleFactor = minimumScaleFactor
        sizeRatio = size / Self.baselineSize
    }

    var body: some View {
        HStack(alignment: .center, spacing: scaledSize * 0.32) {
            Image(.paeoniaMark)
                .resizable()
                .scaledToFit()
                .frame(height: scaledSize * 0.9)
                .accessibilityHidden(true)

            Text(title)
                .font(PaeoniaTypography.wordmark(size: scaledSize))
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(minimumScaleFactor)
                .layoutPriority(1)
                // The whole logo has the same accessible title; avoid exposing a duplicate text child.
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
    }
}

struct PaeoniaBrandLockup: View {
    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            PaeoniaWordmark()

            VStack(spacing: PaeoniaSpacing.space4) {
                Text(.appTagline)
                    .font(PaeoniaTypography.wordmarkTagline)
                    .foregroundStyle(.paeoniaTextPrimary)

                Text(.appTaglineSubtitle)
                    .font(PaeoniaTypography.wordmarkSubtitle)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview {
    VStack(spacing: PaeoniaSpacing.space32) {
        PaeoniaBrandLockup()
            .environment(\.locale, Locale(identifier: "en"))
        PaeoniaBrandLockup()
            .environment(\.locale, Locale(identifier: "nb"))
    }
    .padding()
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}
#endif
