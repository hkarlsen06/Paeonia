import SwiftUI

/// What the partner answered, on the question card once this person has opened it. It never shows a
/// photo and never plays a recording, because Us is a screen other people may see.
struct DailyExchangeAnswer: View {
    let exchange: DailyQuestionExchange
    let partner: LineAuthor

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            AuthorLine(partner, Text(words), spoken: exchange.spokenAnswer(partnerName: partner.name))
                .font(PaeoniaTypography.body)
                .lineLimit(wordsLineLimit)
            if let reaction = exchange.partnerReaction {
                Text(.dailyPromptCardPartnerReacted(reaction))
                    .font(.subheadline)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(isLarge ? 3 : 2)
                    .transition(.opacity)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The name of a photo or a recording, and the sentence for an answer this phone can't open,
    /// are the app's own words, so they are gray.
    private var words: AttributedString {
        let answer = exchange.answer
        var label = AttributedString(answer.medium.label ?? "")
        label.foregroundColor = .paeoniaTextSecondary
        var words = AttributedString(answer.words ?? "")
        words.foregroundColor = answer.isUnavailable ? .paeoniaTextSecondary : .paeoniaTextPrimary
        guard answer.medium.label != nil, answer.words != nil else { return label + words }
        return label + AttributedString("\n") + words
    }

    /// Long words end in the chat. The partner's reaction takes one of their lines.
    private var wordsLineLimit: Int {
        let lines = isLarge ? 8 : 3
        return exchange.partnerReaction == nil ? lines : lines - 1
    }
}

extension DailyQuestionExchange {
    /// VoiceOver says who answered what, where the card has an avatar.
    func spokenAnswer(partnerName: String) -> String {
        DailyExchangeSpeech.joining([
            String(localized: .dailyPromptCardAnswerA11Y(partnerName, shortPrompt, answer.text)),
            partnerReaction.map { String(localized: .dailyPromptCardPartnerReacted($0)) },
        ])
    }
}

enum DailyExchangeSpeech {
    /// Sentences for VoiceOver. What a person wrote may already end in a full stop.
    static func joining(_ sentences: [String?]) -> String {
        sentences.compactMap(\.self).reduce("") { spoken, sentence in
            guard let last = spoken.last else { return sentence }
            return spoken + (last.isPunctuation ? " " : ". ") + sentence
        }
    }
}

extension View {
    /// Asks for the partner's newest reaction whenever the card comes into view.
    func refreshesExchange(_ exchange: DailyQuestionExchange?, with model: DailyReplyModel?) -> some View {
        modifier(DailyExchangeRefreshing(answerID: exchange?.answerID, model: model))
    }

    /// Touch and hold hides the words until the next question, for a person who knows that today's
    /// answer is private. It adds nothing to the screen.
    func hidesExchangeOnHold(_ exchange: DailyQuestionExchange?) -> some View {
        modifier(DailyExchangeHiding(isOffered: exchange != nil))
    }
}

private struct DailyExchangeRefreshing: ViewModifier {
    let answerID: UUID?
    let model: DailyReplyModel?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content.task(id: scenePhase == .active ? answerID : nil) {
            guard scenePhase == .active, answerID != nil else { return }
            await model?.refresh()
        }
    }
}

private struct DailyExchangeHiding: ViewModifier {
    let isOffered: Bool
    @Environment(DailyReplyModel.self) private var reply: DailyReplyModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentShape(
                .contextMenuPreview, RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
            )
            .contextMenu {
                if isOffered {
                    Button {
                        withAnimation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.stateChange) {
                            reply?.hideUntilTomorrow()
                        }
                    } label: {
                        Label(.dailyPromptCardHideAction, systemImage: "eye.slash")
                    }
                }
            }
    }
}
