import SwiftUI

/// An ask to talk in the middle of "Just us". The partner's open ask shows Call now, In 10 min and
/// Tonight. Once answered it says when they talk, "You talked" after a call, and that nobody
/// answered once it expired. It has no reply, edit, reaction or report actions.
struct ThreadChatTalkRow: View {
    let message: ThreadChatMessage
    let isOwn: Bool

    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.threadChatContext) private var context

    private var partnerName: String { context.participants.partnerName }

    var body: some View {
        if let talk = message.talk {
            VStack(spacing: PaeoniaSpacing.space8) {
                HStack(spacing: PaeoniaSpacing.space4) {
                    Image(systemName: talk.state == .asked ? "bubble.left.and.text.bubble.right" : "phone")
                        .foregroundStyle(waitsForMe(talk) ? Color.paeoniaAccentPrimary : .paeoniaTextSecondary)
                        .accessibilityHidden(true)
                    Text(verbatim: talk.title(isFromCurrentUser: isOwn, partnerName: partnerName))
                        .foregroundStyle(waitsForMe(talk) ? Color.paeoniaTextPrimary : .paeoniaTextSecondary)
                    Text(verbatim: "·")
                        .foregroundStyle(.paeoniaTextTertiary)
                        .accessibilityHidden(true)
                    Text(message.createdAt, format: .dateTime.hour().minute())
                        .foregroundStyle(.paeoniaTextTertiary)
                }
                .font(PaeoniaTypography.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .accessibilityElement(children: .combine)

                if waitsForMe(talk), let starter, context.isAvailable {
                    answers(starter)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space12)
            .accessibilityIdentifier("chat.talkRow")
        }
    }

    private func waitsForMe(_ talk: ThreadChatTalk) -> Bool {
        !isOwn && talk.state == .asked
    }

    /// One row of pills, or a column when large text makes the row too wide.
    private func answers(_ starter: CallStarter) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) { answerButtons(starter) }
            VStack(spacing: PaeoniaSpacing.space8) { answerButtons(starter) }
        }
    }

    @ViewBuilder
    private func answerButtons(_ starter: CallStarter) -> some View {
        answer(.callsTalkNow, systemImage: "phone.fill", identifier: "calls.talk.now") {
            starter.start(partnerName: partnerName, isAgreed: true)
        }
        answer(.callsTalkInTenMinutes, systemImage: "clock", identifier: "calls.talk.soon") {
            starter.answerTalk(message.id, with: .inTenMinutes)
        }
        answer(.callsTalkTonight, systemImage: "moon", identifier: "calls.talk.tonight") {
            starter.tonightAsk = message.id
        }
    }

    private func answer(
        _ title: LocalizedStringResource, systemImage: String, identifier: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .buttonStyle(PaeoniaGlassPillButtonStyle())
        .accessibilityIdentifier(identifier)
    }
}
