import SwiftUI

struct PiccanteSniffResultCard: View {
    let sniff: PiccanteSniff
    let partnerName: String
    @ScaledMetric(relativeTo: .title2) private var iconSide: CGFloat = 56
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let diameter = min(iconSide, 72)
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space16))
        layout {
            Image(systemName: sniff.hasChili ? "flame.fill" : "checkmark")
                .font(.system(size: diameter * 0.46, weight: .bold))
                .foregroundStyle(sniff.hasChili ? Color.paeoniaTextInverse : .paeoniaTextPrimary)
                .frame(width: diameter, height: diameter)
                .background(sniff.hasChili ? Color.paeoniaWarning : .paeoniaSurfaceSecondary, in: Circle())
                .overlay { Circle().strokeBorder(Color.paeoniaTextPrimary, lineWidth: 2) }
                .shadow(color: sniff.hasChili ? Color.paeoniaWarning.paeoniaShade(.dense) : .clear, radius: 12)
                .accessibilityHidden(true)
            Text(sniff.hasChili ? .piccanteSniffHotTitle(partnerName) : .piccanteSniffSafeTitle)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(PaeoniaSpacing.space20)
        .paeoniaCardSurface(
            in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius20),
            fill: sniff.hasChili ? Color.paeoniaWarning.paeoniaShade(.subtle) : Color.paeoniaSurfacePrimary
        )
        .overlay {
            if sniff.hasChili {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius20)
                    .strokeBorder(Color.paeoniaWarning, lineWidth: 1.5)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("piccante.sniff.answer")
    }
}
