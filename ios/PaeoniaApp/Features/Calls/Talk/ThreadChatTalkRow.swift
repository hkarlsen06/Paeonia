import SwiftUI

/// An ask to talk in the middle of "Just us". The partner's open ask shows Call now, In 10 min and
/// Tonight. One whose alert waits for the morning says when it comes, and shows the answers only from
/// then, so a night ask never asks for an answer at night. Once answered it says when they talk,
/// "You talked" after a call, and that nobody answered once it expired. It has no reply, edit,
/// reaction or report actions.
struct ThreadChatTalkRow: View {
    let message: ThreadChatMessage
    let isOwn: Bool

    @Environment(CallStarter.self) private var starter: CallStarter?
    @Environment(\.threadChatContext) private var context

    private var partnerName: String { context.participants.partnerName }

    var body: some View {
        if let talk = message.talk {
            if let deliverAt = talk.deliverAt, talk.waits(at: .now) {
                // Draws again when the alert comes, to show the answers.
                TimelineView(.explicit([deliverAt])) { context in row(talk, now: context.date) }
            } else {
                row(talk, now: .now)
            }
        }
    }

    private func row(_ talk: ThreadChatTalk, now: Date) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space4) {
                Image(systemName: talk.state == .asked ? "bubble.left.and.text.bubble.right" : "phone")
                    .foregroundStyle(waitsForMe(talk, now: now) ? Color.paeoniaAccentPrimary : .paeoniaTextSecondary)
                    .accessibilityHidden(true)
                Text(verbatim: talk.title(
                    isFromCurrentUser: isOwn, partnerName: partnerName, askedAt: message.createdAt, now: now))
                    .foregroundStyle(waitsForMe(talk, now: now) ? Color.paeoniaTextPrimary : .paeoniaTextSecondary)
                Text(verbatim: "·")
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
                Text(message.createdAt, format: .dateTime.hour().minute())
                    .foregroundStyle(.paeoniaTextTertiary)
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)

            if waitsForMe(talk, now: now), !talk.waits(at: now), let starter, context.isAvailable {
                answers(starter)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space12)
        .accessibilityIdentifier("chat.talkRow")
    }

    /// The partner's open ask, once its alert has come.
    private func waitsForMe(_ talk: ThreadChatTalk, now: Date) -> Bool {
        !isOwn && talk.state == .asked && !talk.waits(at: now)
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
