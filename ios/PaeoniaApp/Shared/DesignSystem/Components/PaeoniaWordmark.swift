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

    private let sizeRatio: CGFloat

    @ScaledMetric(relativeTo: .largeTitle) private var scaledBaselineSize: CGFloat = 36

    private var scaledSize: CGFloat {
        scaledBaselineSize * sizeRatio
    }

    init(size: CGFloat = 36) {
        sizeRatio = size / Self.baselineSize
    }

    var body: some View {
        HStack(alignment: .center, spacing: scaledSize * 0.32) {
            Image(.paeoniaMark)
                .resizable()
                .scaledToFit()
                .frame(height: scaledSize * 0.9)
                .accessibilityHidden(true)

            Text(.appTitle)
                .font(PaeoniaTypography.wordmark(size: scaledSize))
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .layoutPriority(1)
                // The whole logo has the same accessible title; avoid exposing a duplicate text child.
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.appTitle))
    }
}
