import SwiftUI
import ThinkingOrbsKit

/// This person's word is locked in and the partner's is not. It says the word is
/// safe, shows two cards (mine face up with a lock, theirs face down), and makes
/// the wait feel shared. When the partner locks in, the screen gives way to the reveal.
struct MindMeldWaitingView: View {
    let viewModel: MindMeldViewModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// A little smaller than on the reveal, where the cards grow.
    private static let cardWidth: CGFloat = 128

    private var partnerIsHere: Bool {
        viewModel.isPartnerHere
    }

    private var isTyping: Bool {
        viewModel.partnerStatus == .typing
    }

    private var myWord: String {
        viewModel.round?.myWord ?? ""
    }

    var body: some View {
        GameFocusedLayout(fillsHeight: true) {
            VStack(spacing: PaeoniaSpacing.space24) {
                Spacer(minLength: PaeoniaSpacing.space16)
                cards
                text
                heldLine
                Spacer(minLength: PaeoniaSpacing.space16)
            }
            .frame(maxWidth: .infinity)
        }
        .gameMenuInvite(
            invite: viewModel.invite,
            partnerName: viewModel.partnerName,
            send: viewModel.sendInvite,
            identifier: "mindMeld.invite"
        )
        // The partner's phone changes the title, the hint and presence while this
        // screen is open. Everything moves to its new place together.
        .animation(stateChange, value: viewModel.partnerStatus)
        .animation(stateChange, value: viewModel.isPartnerHere)
        .animation(stateChange, value: viewModel.sendState.isFailing)
        .gamePartnerSounds(isHere: viewModel.isPartnerHere)
        .accessibilityIdentifier("mindMeld.waiting")
    }

    private var stateChange: Animation {
        reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange
    }

    // MARK: Cards

    private var cards: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space24))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space24))
        let width = dynamicTypeSize.isAccessibilitySize ? CGFloat.infinity : Self.cardWidth
        return layout {
            MindMeldWordCard(
                word: myWord,
                isFaceUp: true,
                faceDownLabel: .mindMeldWaitYourWordA11Y(myWord),
                isLocked: true,
                maxWidth: width
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.mindMeldWaitYourWordA11Y(myWord)))
            partnerCard(maxWidth: width)
        }
        .frame(maxWidth: .infinity)
    }

    private func partnerCard(maxWidth: CGFloat) -> some View {
        MindMeldWordCard(
            word: nil,
            isFaceUp: false,
            faceDownLabel: .mindMeldWaitPartnerCardA11Y(viewModel.partnerName),
            // The partner's portrait and the orb take the middle.
            showsBackMark: false,
            maxWidth: maxWidth
        )
        .overlay {
            ZStack {
                if partnerIsHere {
                    thinkingOrb
                        .transition(.opacity)
                }
                PaeoniaProfilePhotoAvatar(
                    mediaAssetID: viewModel.partner.photoAssetID,
                    name: viewModel.partner.name,
                    tint: .paeoniaPartner,
                    size: 40
                )
            }
            .accessibilityHidden(true)
        }
    }

    /// A ring of dots around the partner's portrait while they are in the game
    /// thinking of their word. The kit draws grey dots, so the partner's color tints them.
    private var thinkingOrb: some View {
        ThinkingOrb(state: .breathing, theme: .dark, displaySize: 96)
            .colorMultiply(.paeoniaPartner)
    }

    // MARK: Text

    private var text: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(title)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .contentTransition(.opacity)
                if isTyping {
                    PaeoniaTypingDots()
                        .transition(.opacity)
                }
            }
            Text(hint)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .contentTransition(.opacity)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(partnerIsHere ? .gamesPresenceHere : .gamesPresenceAway))
    }

    /// A failed send and its retry action. Routine queued sends show no status.
    @ViewBuilder
    private var heldLine: some View {
        if viewModel.sendState.isFailing {
            VStack(spacing: PaeoniaSpacing.space8) {
                Text(.gamesWaitingToSyncFailedTitle)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                Button {
                    Task { await viewModel.retrySend() }
                } label: {
                    Text(.commonTryAgain)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("mindMeld.retrySend")
            }
            .multilineTextAlignment(.center)
            .transition(.opacity)
        }
    }

    private var title: LocalizedStringResource {
        if isTyping { return .mindMeldPartnerTyping(viewModel.partnerName) }
        return partnerIsHere ? .mindMeldPartnerHere(viewModel.partnerName) : .mindMeldWaitTitle(viewModel.partnerName)
    }

    private var hint: LocalizedStringResource {
        partnerIsHere ? .mindMeldWaitHintLive : .mindMeldWaitHintLater(viewModel.partnerName)
    }
}
