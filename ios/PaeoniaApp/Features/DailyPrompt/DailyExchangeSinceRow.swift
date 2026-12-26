import SwiftUI

/// The one line under the note, once something has happened since: what this person wrote, or what the
/// partner wrote. The partner's stays only until it is read. A message can say anything, so it doesn't
/// stay where others may look. This person's own reaction sticks to the note instead.
struct DailyExchangeSinceRow: View {
    let since: DailyQuestionExchange.Since
    let people: DailyPromptPeople

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // The line's own words say it.
    // swiftlint:disable:next accessibility_label_for_image
    private static let warning = Image(systemName: "exclamationmark.circle.fill")

    var body: some View {
        // A container that stays, so new words come in where the old ones stood.
        ZStack {
            switch since {
            case .nothing, .reacted:
                EmptyView()
            case let .wrote(text):
                AuthorLine(people.me, Text(verbatim: text.onOneLine), spoken: spoken)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(2)
                    .changesWords(text, reduceMotion: reduceMotion)
            case .notSent:
                Text("\(Self.warning) \(Text(.dailyPromptCardMessageNotSent))")
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaErrorText)
                    .changesWords("notSent", reduceMotion: reduceMotion)
            case let .partnerWrote(message):
                DailyExchangeMessage(
                    author: people.partner,
                    words: Text(verbatim: (message.words ?? message.medium.label ?? "").onOneLine), spoken: spoken
                )
                .changesWords(message.text, reduceMotion: reduceMotion)
            }
        }
    }

    private var spoken: String { since.spoken(partnerName: people.partner.name) ?? "" }
}

/// The partner's unread message, in a small tile with the pink edge of what a tab badge counts.
struct DailyExchangeMessage: View {
    let author: LineAuthor
    let words: Text
    let spoken: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        AuthorLine(author, words, spoken: spoken)
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaTextPrimary)
            // It can arrive while Us is in view, so it moves the page by a single line.
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space8)
            .paeoniaTileSurface(.attention)
    }
}

extension DailyQuestionExchange.Since {
    /// A reaction sticks to the note, and everything else is a line under it.
    var hasLine: Bool {
        switch self {
        case .nothing, .reacted: false
        case .wrote, .notSent, .partnerWrote: true
        }
    }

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
