import SwiftUI

/// The one line under the answer, once something has happened since: what this person wrote or how
/// they reacted, or what the partner wrote. The partner's stays only until it is read. A message
/// can say anything, so it doesn't stay where others may look.
struct DailyExchangeSinceRow: View {
    let since: DailyQuestionExchange.Since
    let people: DailyPromptPeople

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // A container that stays, so new words come in where the old ones stood.
        ZStack(alignment: .topLeading) {
            switch since {
            case .nothing:
                EmptyView()
            case let .reacted(emoji):
                line(people.me, Text(verbatim: emoji), id: emoji)
            case let .wrote(text):
                line(people.me, Text(verbatim: text.onOneLine).foregroundStyle(.paeoniaTextPrimary), id: text)
            case .notSent:
                line(people.me, Text(.dailyPromptCardMessageNotSent).foregroundStyle(.paeoniaError), id: "notSent")
            case let .partnerWrote(message):
                line(
                    people.partner,
                    Text(verbatim: (message.words ?? message.medium.label ?? "").onOneLine)
                        .fontWeight(.semibold)
                        .foregroundStyle(.paeoniaTextPrimary),
                    hasUnreadDot: true, id: message.text
                )
            }
        }
        .font(PaeoniaTypography.body)
    }

    /// One line of the chat, beside the avatar of whoever wrote it.
    private func line(
        _ author: LineAuthor, _ words: Text, hasUnreadDot: Bool = false, id: String
    ) -> some View {
        DailyPromptCardRow(hasUnreadDot: hasUnreadDot) {
            AuthorLine(author, words, spoken: since.spoken(partnerName: people.partner.name) ?? "")
                // The partner's message can arrive while the card is in view, so it moves the page
                // by a single line. This person's own comes while the chat covers the page.
                .lineLimit(hasUnreadDot && !dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        }
        .changesWords(id, reduceMotion: reduceMotion)
    }
}

extension DailyQuestionExchange.Since {
    /// VoiceOver says who wrote, where the line has an avatar.
    func spoken(partnerName: String) -> String? {
        switch self {
        case .nothing: nil
        case let .reacted(emoji): String(localized: .reactionsYou(emoji))
        case let .wrote(text): String(localized: .dailyPromptCardOwnReplyA11Y(text))
        case .notSent: String(localized: .dailyPromptCardMessageNotSent)
        case let .partnerWrote(message):
            DailyExchangeSpeech.joining([String(localized: .dailyChatCardUnreadTitle(partnerName)), message.text])
        }
    }
}

private extension String {
    var onOneLine: String {
        replacingOccurrences(of: "\n", with: " ")
    }
}
