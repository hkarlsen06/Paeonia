import SwiftUI

/// The letter on Us while its author has not given it, and when it was given and could not be
/// sent. A letter on its way shows nothing.
struct HomeWaitingLetterCard: View {
    let letter: WaitingLetterModel
    let partnerName: String

    @ScaledMetric(relativeTo: .body) private var artWidth: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        PaeoniaCard {
            if letter.isNotSent {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    row(title: .waitingLetterHomeNotSentTitle, message: .waitingLetterHomeNotSentMessage) {
                        MailSealedEnvelope(width: min(artWidth, 100))
                    }
                    Button {
                        letter.sendAgain()
                    } label: {
                        Text(.commonTryAgain)
                    }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                    .accessibilityIdentifier("home.waitingLetter.retry")
                }
                .narrowsToHomeTiles()
            } else {
                Button {
                    letter.isGiving = true
                } label: {
                    row(title: .waitingLetterHomeTitle(partnerName), message: .waitingLetterHomeMessage) {
                        WaitingLetterEnvelope(width: min(artWidth, 100), slips: letter.sentenceCount)
                            .padding(.top, WaitingLetterEnvelope.rise(in: min(artWidth, 100)))
                    }
                    .narrowsToHomeTiles()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.paeoniaPressableRow)
                .accessibilityIdentifier("home.waitingLetter")
            }
        }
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
