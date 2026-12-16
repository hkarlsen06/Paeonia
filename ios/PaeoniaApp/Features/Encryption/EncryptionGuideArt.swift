import SwiftUI

/// The sealed envelope floating over a warm glow, and what it means in two lines.
struct EncryptionGuideHero: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var envelopeWidth: CGFloat = 176

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space20) {
            envelope
            VStack(spacing: PaeoniaSpacing.space8) {
                Text(.encryptionInfoHeadline)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(.encryptionInfoProtectedLead)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private var envelope: some View {
        let width = min(envelopeWidth, 240)
        return MailSealedEnvelope(width: width)
            .background {
                RadialGradient(
                    colors: [PaeoniaPalette.gold.paeoniaShade(.soft), PaeoniaPalette.pink.paeoniaShade(.faint), .clear],
                    center: .center, startRadius: 0, endRadius: width * 0.75
                )
                .frame(width: width * 1.6, height: width * 1.2)
                .blendMode(.screen)
            }
            .modifier(EncryptionFloat(enabled: !reduceMotion))
            .padding(.top, PaeoniaSpacing.space8)
            .accessibilityHidden(true)
    }
}

/// A slow drift up and down, for art that rests on the screen. Keyframes move only
/// the offset. A phase animator also slowed the art's layout changes, so after a new
/// text size the art drifted in from its old place.
struct EncryptionFloat: ViewModifier {
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, repeating: enabled && scenePhase == .active) { view, rise in
            view.offset(y: rise)
        } keyframes: { _ in
            LinearKeyframe(-5, duration: 2.4, timingCurve: PaeoniaMotion.standardTiming)
            LinearKeyframe(0, duration: 2.4, timingCurve: PaeoniaMotion.standardTiming)
        }
    }
}

/// What encryption covers, as things a couple shares. A small lock settles on each
/// one in turn when the guide opens.
struct EncryptionSealedGrid: View {
    private struct Item: Identifiable {
        let symbol: String
        let title: LocalizedStringResource
        var id: String { symbol }
    }

    private static let items = [
        Item(symbol: "bubble.left.and.bubble.right.fill", title: .encryptionInfoProtectedMessages),
        Item(symbol: "text.bubble.fill", title: .encryptionInfoProtectedAnswers),
        Item(symbol: "envelope.fill", title: .encryptionInfoProtectedLetters),
        Item(symbol: "photo.fill", title: .encryptionInfoProtectedPhotos),
        Item(symbol: "waveform", title: .encryptionInfoProtectedRecordings),
        Item(symbol: "scribble.variable", title: .encryptionInfoProtectedDrawings),
        Item(symbol: "book.closed.fill", title: .encryptionInfoProtectedMemories),
        Item(symbol: "mappin.and.ellipse", title: .encryptionInfoProtectedPlaces),
        Item(symbol: "location.fill", title: .encryptionInfoProtectedLocation),
    ]

    @State private var locked = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var columns: [GridItem] {
        let count = typeSize.isAccessibilitySize ? 1 : (typeSize >= .xxxLarge ? 2 : 3)
        return Array(repeating: GridItem(.flexible(), spacing: PaeoniaSpacing.space8, alignment: .top), count: count)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: PaeoniaSpacing.space20) {
            ForEach(Array(Self.items.enumerated()), id: \.element.id) { index, item in
                cell(item, order: index)
            }
        }
        .padding(.vertical, PaeoniaSpacing.space20)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("encryption.guide.sealed")
        .task { locked = true }
    }

    private func cell(_ item: Item, order: Int) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Image(systemName: item.symbol)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaOrnament)
                .frame(minHeight: 32)
                .overlay(alignment: .bottomTrailing) {
                    lock(order: order)
                }
                .accessibilityHidden(true)
            Text(item.title)
                .font(.subheadline)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    private func lock(order: Int) -> some View {
        Image(systemName: "lock.fill")
            .font(.caption2.weight(.bold))
            .foregroundStyle(.paeoniaTextInverse)
            .padding(PaeoniaSpacing.space4)
            .background(PaeoniaPalette.gold, in: .circle)
            .overlay { Circle().strokeBorder(Color.paeoniaSurfacePrimary, lineWidth: 2) }
            .offset(x: 10, y: 6)
            .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal.delay(0.25 + Double(order) * 0.06)) {
                $0.scaleEffect(locked || reduceMotion ? 1 : 0.3).opacity(locked || reduceMotion ? 1 : 0)
            }
    }
}

/// The way into the example: a sealed envelope and the key that opens it.
struct EncryptionExampleLink: View {
    var body: some View {
        NavigationLink {
            EncryptionIllustrationView()
        } label: {
            EncryptionFeatureLabel(title: .encryptionIllustrationTitle) {
                MailSealedEnvelope(width: 76)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "key.horizontal.fill")
                            .accessibilityHidden(true)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(PaeoniaPalette.gold)
                            .rotationEffect(.degrees(-35))
                            .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 2)
                            .offset(x: 10, y: 8)
                    }
            }
        }
        .accessibilityIdentifier("encryption.guide.illustration")
    }
}

/// A row that opens something to read or try, led by its art on a soft pink glow.
/// At accessibility sizes the art stands above the title, which then has the row's
/// whole width.
struct EncryptionFeatureLabel<Art: View>: View {
    let title: LocalizedStringResource
    @ViewBuilder let art: Art

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space16))
        layout {
            art
                .padding(.vertical, PaeoniaSpacing.space4)
                .accessibilityHidden(true)
            HStack(spacing: PaeoniaSpacing.space16) {
                Text(title)
                    .font(PaeoniaTypography.collectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(PaeoniaSpacing.space16)
        .background(alignment: .leading) {
            RadialGradient(
                colors: [PaeoniaPalette.pink.paeoniaShade(.subtle), .clear],
                center: .leading, startRadius: 0, endRadius: 220
            )
        }
        .contentShape(Rectangle())
    }
}
