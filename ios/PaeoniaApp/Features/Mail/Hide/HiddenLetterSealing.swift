import SwiftUI

/// The sheet leaves the page, goes down into an envelope, and the seal closes it over the words.
/// `HiddenLetterPage` moves it from stage to stage, and back when the letter couldn't be saved.
struct HiddenLetterSealing: View {
    enum Stage {
        /// The sheet lies where it was written, and the envelope waits below the screen.
        case onPage
        case overEnvelope
        case inside
        case closed
        case sealed
    }

    let letter: HiddenLetter
    let photo: UIImage?
    /// Where the sheet lay on the page, in the window.
    let page: CGRect
    let stage: Stage
    /// The letter isn't saved yet, and the envelope waits for it.
    let isWaiting: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated private static let width: CGFloat = 260
    nonisolated private static let height = width / PaeoniaEnvelopeLayer.aspect

    var body: some View {
        GeometryReader { proxy in
            let screen = proxy.frame(in: .global)
            ZStack {
                if reduceMotion {
                    if stage == .sealed {
                        MailSealedEnvelope(width: Self.width).transition(.opacity)
                    }
                } else {
                    envelope(on: screen)
                }
                underEnvelope
                    .frame(maxWidth: max(0, screen.width - 2 * PaeoniaSpacing.space24))
                    // Its top, that far under the envelope's middle.
                    .alignmentGuide(VerticalAlignment.center) { title in
                        title[.top] - Self.height / 2 - PaeoniaSpacing.space24
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }

    private func envelope(on screen: CGRect) -> some View {
        let isOpen = stage != .closed && stage != .sealed
        let below = stage == .onPage ? screen.height / 2 + 1.5 * Self.height : 0
        return PaeoniaEnvelope(width: Self.width, isOpen: isOpen, isFlapBehind: isOpen, isLetterInPocket: true) {
            sheet(on: screen, envelopeBelow: below)
        }
        .overlay(alignment: .topLeading) {
            Image(.homeWaxSealPink)
                .resizable()
                .scaledToFit()
                .frame(width: Self.width * 0.27)
                .scaleEffect(stage == .sealed ? 1 : 1.3)
                .opacity(stage == .sealed ? 1 : 0)
                .position(x: Self.width * 0.495, y: Self.height * 0.614)
                .accessibilityHidden(true)
        }
        .offset(y: below)
        .accessibilityHidden(true)
    }

    /// The sheet gets lower as it shrinks, so it fits the pocket and the first words stay in sight.
    private func sheet(on screen: CGRect, envelopeBelow: CGFloat) -> some View {
        let scale = stage == .onPage ? 1 : Self.width * 0.69 / max(page.width, 1)
        let height = switch stage {
        case .onPage: page.height
        case .overEnvelope: Self.height * 0.93 / scale
        case .inside, .closed, .sealed: Self.height * 0.88 / scale
        }
        let offset = switch stage {
        case .onPage: CGSize(width: page.midX - screen.midX, height: page.midY - screen.midY - envelopeBelow)
        case .overEnvelope: CGSize(width: 0, height: -Self.width * 0.43)
        case .inside, .closed, .sealed: CGSize.zero
        }
        return HiddenLetterCopy(letter: letter, photo: photo)
            .frame(width: page.width, height: height)
            .scaleEffect(scale)
            // The sheet casts the shadow, not the words on it.
            .compositingGroup()
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 6, y: 3)
            .rotationEffect(.degrees(stage == .overEnvelope ? -4 : 0))
            .offset(offset)
    }

    @ViewBuilder
    private var underEnvelope: some View {
        if stage == .sealed, let arrives = letter.arrives {
            Text(.goodbyeHideSealed(arrives.goodbyeDayName(in: letter.partnerZone ?? .current)))
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("mail.hide.sealed")
                .transition(.opacity)
        } else if isWaiting {
            ProgressView()
                .tint(.paeoniaTextPrimary)
                .transition(.opacity)
        }
    }
}
