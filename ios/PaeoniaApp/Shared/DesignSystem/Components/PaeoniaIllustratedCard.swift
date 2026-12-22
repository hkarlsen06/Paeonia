import SwiftUI

nonisolated enum PaeoniaIllustratedCardLayout {
    static let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)

    /// The canvas the picture is laid out on, in pixels. It is as wide as the card and
    /// anchored at the top, so one pixel is `cardWidth / 1024` points.
    static let canvasSize = CGSize(width: 1_024, height: 1_536)
    /// How far down the scene reaches, as a share of the card's width. The card's text
    /// starts below it, so the scene keeps its shape at every card width.
    static let sceneShare = Scene.full.share
    /// The backdrop goes out of focus under the text: a Gaussian blur that fades in over
    /// `blurFadeIn` points, starting `blurLead` points above where the text starts.
    static let blurRadius: CGFloat = 20
    static let blurLead: CGFloat = 24
    static let blurFadeIn: CGFloat = 40
    static let shadowAtTitle = 0.25
    static let shadowAtBottom = 0.5

    /// The rows of the canvas a full card's picture shows above its text, and how large
    /// the scene's objects stand in them.
    struct Scene: Sendable {
        /// The canvas row at the top of the picture.
        let top: CGFloat
        /// The canvas row where the text starts. `art_asset.py text` checks the backdrop from here down.
        let textTop: CGFloat
        /// The objects' size against the backdrop. The scene shrinks toward the middle of
        /// the main object's lower edge, which keeps the gap above the text in proportion.
        let objectScale: CGFloat
        /// Where the badge floats. Beside the objects when the picture is too short to hold
        /// it above them.
        let badgeAlignment: Alignment

        /// The picture's height as a share of the card's width.
        var share: CGFloat { (textTop - top) / canvasSize.width }

        /// Where the main object's lower edge lands, in canvas rows.
        var objectBase: CGFloat { textTop - (Self.full.textTop - Self.fullObjectBase) * objectScale }

        static let fullObjectBase: CGFloat = 640
        /// The whole scene, as on the Games grid tiles.
        static let full = Scene(top: 0, textTop: 720, objectScale: 1, badgeAlignment: .top)
        /// Full cards in Us, Games and Chats. The bare wall above the scene is cut away, the
        /// objects shrink to 70 percent, and the badge moves to the top left corner, so the
        /// next card's name shows on the same screen.
        static let hubBanner = Scene(top: 110, textTop: 520, objectScale: 0.7, badgeAlignment: .topLeading)
    }
}

extension EnvironmentValues {
    /// The scene a full illustrated card shows. Tiles always show the whole scene.
    @Entry var paeoniaIllustratedScene = PaeoniaIllustratedCardLayout.Scene.full
}

/// An illustrated card with a title, status, primary action and optional content.
struct PaeoniaIllustratedCard<Artwork: View, Badge: View, Header: View, Extras: View>: View {
    let title: LocalizedStringResource
    /// A `Text`, so a card can show a string that is not in the String Catalog, such as
    /// today's question.
    let status: Text
    let actionTitle: LocalizedStringResource
    let needsAttention: Bool
    let actionIdentifier: String
    let open: () -> Void
    /// While set, the title and status hide, actions are off, and VoiceOver reads this label.
    var loadingLabel: LocalizedStringResource?
    /// False drops the button to the secondary look, for an action that only looks back.
    var isActionProminent = true
    @ViewBuilder let artwork: () -> Artwork
    /// At the top center, over the picture, such as the score.
    @ViewBuilder let badge: () -> Badge
    /// Optional content above the title, such as partner presence.
    @ViewBuilder let header: () -> Header
    /// Optional content below the primary action.
    @ViewBuilder let extras: () -> Extras

    private var isLoading: Bool { loadingLabel != nil }

    var isCompact = false
    var fillsHeight = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.paeoniaIllustratedScene) private var scene

    private var shape: RoundedRectangle { PaeoniaIllustratedCardLayout.shape }

    var body: some View {
        if isCompact {
            tile
        } else {
            card
        }
    }

    private func activate() {
        PaeoniaHaptics.cardOpened()
        open()
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The picture opens the destination too. VoiceOver uses the primary button.
            Button(action: activate) {
                Color.clear
                    .aspectRatio(1 / scene.share, contentMode: .fit)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PaeoniaArtworkPressStyle())
            .disabled(isLoading)
            .accessibilityHidden(true)

            textBlock
                // The prompt can wrap to more lines than its placeholder. Reveal the
                // words and action together in their new positions as the card grows.
                .id(isLoading)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
        // Grid cards can fill their row's height, with extra room at the bottom.
        .frame(maxHeight: fillsHeight ? .infinity : nil, alignment: .top)
        .overlay(alignment: scene.badgeAlignment) {
            if !dynamicTypeSize.isAccessibilitySize {
                if scene.badgeAlignment == .topLeading {
                    // As far in as a round button on the opposite corner, and on its centre line.
                    badge()
                        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                        .padding(.top, PaeoniaSpacing.space4)
                        .padding(.leading, PaeoniaSpacing.space8)
                } else {
                    badge()
                        .padding(.top, PaeoniaSpacing.space12)
                }
            }
        }
        .modifier(framing)
    }

    /// The grid's small card fits its picture and visible text.
    private var tile: some View {
        Button(action: activate) {
            VStack(spacing: 0) {
                Color.clear
                    .aspectRatio(1 / PaeoniaIllustratedCardLayout.sceneShare, contentMode: .fit)
                VStack(spacing: PaeoniaSpacing.space4) {
                    Text(title)
                        .font(PaeoniaTypography.sectionTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                    tileStatus
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .paeoniaLoadingReveal(isLoading, showsTextPlaceholder: true)
                .padding([.horizontal, .bottom], PaeoniaSpacing.space12)
                .padding(.top, PaeoniaSpacing.space4)
                .background(alignment: .top) { textScrim }
            }
            .modifier(framing)
            .contentShape(shape)
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(isLoading)
        .accessibilityLabel(loadingLabel.map { Text($0) } ?? Text(title))
        .accessibilityValue(isLoading ? Text(verbatim: "") : status)
        .accessibilityIdentifier(actionIdentifier)
    }

    private var tileStatus: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                status.fixedSize(horizontal: false, vertical: true)
            } else {
                // A one-line status aligns with a two-line neighbor in the game grid.
                status.lineLimit(2...3)
            }
        }
        .font(needsAttention ? PaeoniaTypography.caption.weight(.semibold) : PaeoniaTypography.caption)
        .foregroundStyle(needsAttention ? .paeoniaTextPrimary : .paeoniaTextSecondary)
        .contentTransition(.opacity)
    }

    /// The picture behind the whole card, text included, the rounded shape, and the glow
    /// while content waits for this person.
    private var framing: PaeoniaIllustratedCardFraming<Artwork> {
        PaeoniaIllustratedCardFraming(shape: shape, needsAttention: needsAttention, artwork: artwork)
    }

    /// The optional header, title and status. While loading they hide, and the loading
    /// label stands in for them in VoiceOver.
    private var titleAndStatus: some View {
        VStack(spacing: PaeoniaSpacing.space4) {
            header()
            Button(action: activate) {
                VStack(spacing: PaeoniaSpacing.space4) {
                    Text(title)
                        .font(PaeoniaTypography.collectionHeroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                        .contentTransition(.opacity)
                        .accessibilityLabel(loadingLabel.map { Text($0) } ?? Text(title))
                        .accessibilityAddTraits(.isHeader)
                    statusLine
                        .accessibilityHidden(isLoading)
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .disabled(isLoading)
        }
        .frame(maxWidth: .infinity)
        .paeoniaLoadingReveal(isLoading, showsTextPlaceholder: true)
        .overlay {
            if let loadingLabel {
                Color.clear
                    .accessibilityElement()
                    .accessibilityLabel(Text(loadingLabel))
                    .accessibilityAddTraits(.isHeader)
            }
        }
    }

    /// The header, title, status, button and extras, centered under
    /// the picture's centered scene.
    private var textBlock: some View {
        VStack(spacing: PaeoniaSpacing.space16) {
            if dynamicTypeSize.isAccessibilitySize {
                badge()
                    .fixedSize(horizontal: false, vertical: true)
            }
            titleAndStatus

            Button(action: activate) {
                // Hidden like the name and status, since the loading title is a guess.
                Text(actionTitle)
                    .paeoniaLoadingReveal(isLoading, delay: 0.08, showsTextPlaceholder: true)
            }
            .buttonStyle(PaeoniaProminenceButtonStyle(isProminent: isActionProminent))
            .disabled(isLoading)
            .accessibilityHidden(isLoading)
            .accessibilityIdentifier(actionIdentifier)

            extras()
        }
        .padding([.horizontal, .bottom], PaeoniaSpacing.space20)
        .padding(.top, PaeoniaSpacing.space4)
        .background(alignment: .top) { textScrim }
    }

    /// The plum scrim gets darker toward the actions. The artwork contrast check
    /// uses the same values in `PaeoniaIllustratedCardLayout`.
    private var textScrim: some View {
        let shadow = Color.paeoniaBackgroundSecondary
        return LinearGradient(
            colors: [
                shadow.opacity(PaeoniaIllustratedCardLayout.shadowAtTitle),
                shadow.opacity(PaeoniaIllustratedCardLayout.shadowAtBottom),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .mask {
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: PaeoniaIllustratedCardLayout.blurFadeIn)
                Color.black
            }
        }
        .padding(.top, -PaeoniaIllustratedCardLayout.blurLead)
    }

    /// Emphasized text stays light so it remains readable over pink artwork.
    private var statusLine: some View {
        status
            .font(needsAttention ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.body)
            .foregroundStyle(needsAttention ? .paeoniaTextPrimary : .paeoniaTextSecondary)
            .multilineTextAlignment(.center)
            .contentTransition(.opacity)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The scene behind the transparent button extends under the words. Shade the
/// picture on contact without scaling it separately from the rest of the scene.
private struct PaeoniaArtworkPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                LinearGradient(
                    colors: [.paeoniaShadow.paeoniaShade(.soft), .clear], startPoint: .top, endPoint: .bottom
                )
                    .opacity(configuration.isPressed ? 1 : 0)
                    .animation(PaeoniaMotion.pressDown, value: configuration.isPressed)
            }
    }
}

/// What the full card and the tile share around their content.
private struct PaeoniaIllustratedCardFraming<Artwork: View>: ViewModifier {
    let shape: RoundedRectangle
    let needsAttention: Bool
    let artwork: () -> Artwork

    func body(content: Content) -> some View {
        content
            .background(alignment: .top) { artwork() }
            .clipShape(shape)
            .paeoniaCardSurface(in: shape, fill: Color.paeoniaBackgroundSecondary, needsAttention: needsAttention)
    }
}
