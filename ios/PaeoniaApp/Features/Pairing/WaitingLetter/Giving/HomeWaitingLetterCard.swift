import SwiftUI

/// Where Us shows the letter somebody wrote while they waited for their partner.
enum HomeWaitingLetterPlace {
    case card
    case notSent
    /// A row in the Mail card.
    case mailCard
}

/// The letter on Us for two days while its author has not given it, and when it was given and could
/// not be sent. A letter on its way shows nothing. After two days it is a row in the Mail card.
struct HomeWaitingLetterCard: View {
    let letter: WaitingLetterModel
    let partnerName: String
    /// The partner's own name when nothing has said yet that they are here
    /// (`WaitingLetterModel.greetsPartner`). The card then says it.
    let newcomer: String?
    /// The letters Mail lists as sent.
    let sent: [Letter]

    @State private var isReading = false
    /// Us is the tab in front, and most of the card is on the screen. Home builds every card up front.
    @State private var isOnTab = false
    @State private var isInView = false
    @Environment(\.homeIsCovered) private var homeIsCovered
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .body) private var artWidth: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        PaeoniaCard {
            if letter.isNotSent { notSent } else { toGive }
        }
        .sheet(isPresented: $isReading) {
            WaitingLetterReadingView(letter: letter)
        }
        .onAppear { isOnTab = true }
        .onDisappear { isOnTab = false }
        .onScrollVisibilityChange(threshold: 0.8) { isInView = $0 }
        .onChange(of: isGreeting, initial: true) { _, isGreeting in
            if isGreeting { letter.hasGreetedOnUs = true }
        }
    }

    /// The person can read here that the partner has come.
    private var isGreeting: Bool {
        newcomer != nil && isOnTab && isInView && !homeIsCovered && scenePhase == .active
    }

    private var notSent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Button {
                isReading = true
            } label: {
                row(title: .waitingLetterHomeNotSentTitle, message: .waitingLetterHomeNotSentMessage) {
                    MailSealedEnvelope(width: min(artWidth, 100))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityIdentifier("home.waitingLetter.notSent")

            Button {
                letter.sendAgain()
            } label: {
                Text(.commonTryAgain)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .accessibilityIdentifier("home.waitingLetter.retry")
        }
        .frame(maxWidth: .infinity)
        // Its answer can get lost on the way back, and then Mail has it already.
        .onChange(of: sent.map(\.id), initial: true) { letter.forgetSent(sent) }
    }

    private var toGive: some View {
        Button {
            letter.isGiving = true
        } label: {
            row(
                title: newcomer.map { .waitingLetterGiveJoinedTitle($0) } ?? .waitingLetterHomeTitle(partnerName),
                message: newcomer == nil ? .waitingLetterHomeMessage
                    : letter.sentenceCount > 0 ? .waitingLetterGiveJoinedMessage : .waitingLetterGiveMessageUnfinished
            ) {
                WaitingLetterEnvelope(width: min(artWidth, 100), slips: letter.sentenceCount)
                    .padding(.top, WaitingLetterEnvelope.rise(in: min(artWidth, 100)))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityIdentifier("home.waitingLetter")
    }

    private func row(
        title: LocalizedStringResource, message: LocalizedStringResource, @ViewBuilder art: () -> some View
    ) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space16))
        return layout {
            art()
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(title)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                Text(message)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}
