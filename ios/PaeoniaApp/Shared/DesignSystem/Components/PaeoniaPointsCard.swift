import SwiftUI

/// One short point on an explanation screen: a symbol, a bold one-line claim and
/// one line of detail.
package struct PaeoniaPoint: Identifiable {
    package let symbol: String
    package let title: LocalizedStringResource
    package let detail: LocalizedStringResource

    package init(symbol: String, title: LocalizedStringResource, detail: LocalizedStringResource) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
    }

    package var id: String {
        symbol
    }
}

/// A card of short points, used where a screen explains something before
/// asking, such as a permission or a consent. It replaces centred paragraphs,
/// which read as a wall of text.
package struct PaeoniaPointsCard: View {
    package let points: [PaeoniaPoint]
    package var compact = false

    package init(points: [PaeoniaPoint], compact: Bool = false) {
        self.points = points
        self.compact = compact
    }

    package var body: some View {
        let spacing = compact ? PaeoniaSpacing.space12 : PaeoniaSpacing.space20
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(points) { point in
                PaeoniaPointRow(point: point, compact: compact)
            }
        }
        .padding(spacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.radius20))
    }
}

/// One point on its own, such as a tip at the bottom of a card.
struct PaeoniaPointRow: View {
    let point: PaeoniaPoint
    var compact = false

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 20
    @ScaledMetric(relativeTo: .body) private var iconColumn: CGFloat = 28

    var body: some View {
        HStack(alignment: .top, spacing: compact ? PaeoniaSpacing.space8 : PaeoniaSpacing.space16) {
            Image(systemName: point.symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.paeoniaOrnament)
                .frame(width: iconColumn)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(point.title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(point.detail)
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The round accent badge at the top of an explanation screen.
package struct PaeoniaSymbolBadge: View {
    package let systemName: String

    @ScaledMetric private var iconSize: CGFloat
    @ScaledMetric private var badgeSize: CGFloat

    /// The compact badge sits beside the title instead of above it.
    package init(systemName: String, compact: Bool = false) {
        self.systemName = systemName
        _iconSize = ScaledMetric(wrappedValue: compact ? 21 : 34, relativeTo: .largeTitle)
        _badgeSize = ScaledMetric(wrappedValue: compact ? 48 : 76, relativeTo: .largeTitle)
    }

    package var body: some View {
        Image(systemName: systemName)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(.paeoniaOrnament)
            .frame(width: badgeSize, height: badgeSize)
            .background(.paeoniaOrnament.paeoniaShade(.subtle), in: .circle)
            .accessibilityHidden(true)
    }
}
