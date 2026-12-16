import SwiftUI

/// The ways to check codes as tiles: the ways in person side by side, a call below.
/// Each slot holds its own button, so the scanner keeps its camera session.
struct PartnerCheckMethods<InPerson: View, Call: View>: View {
    @ViewBuilder let inPerson: InPerson
    @ViewBuilder let call: Call

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
                : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space12))
            layout { inPerson }
                .fixedSize(horizontal: false, vertical: true)
            call
        }
        .buttonStyle(.paeoniaPressableCard)
    }
}

/// One way to check. In person it stands tall with a large symbol, and two share a
/// row. A call, a single way in person, and large text sizes lie wide.
struct PartnerCheckMethodLabel: View {
    enum Shape {
        case tall
        case wide
    }

    let symbol: String
    let title: LocalizedStringResource
    var shape = Shape.tall

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title) private var tallGlyph: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var wideGlyph: CGFloat = 20

    private var isTall: Bool { shape == .tall && !typeSize.isAccessibilitySize }

    var body: some View {
        Group {
            if isTall {
                VStack(spacing: PaeoniaSpacing.space12) {
                    icon(size: min(tallGlyph, 44))
                    Text(title)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: PaeoniaSpacing.space12) {
                    icon(size: min(wideGlyph, 36))
                    Text(title)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaTextTertiary)
                        .accessibilityHidden(true)
                }
                .padding(PaeoniaSpacing.space12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(PaeoniaTypography.bodyEmphasis)
        .foregroundStyle(.paeoniaTextPrimary)
        .background(.paeoniaSurfacePrimary, in: .rect(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
        .contentShape(.rect(cornerRadius: PaeoniaRadius.radius20, style: .continuous))
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(width: size * 1.9, height: size * 1.9)
            .background(.paeoniaAccentWell, in: .circle)
            .accessibilityHidden(true)
    }
}
