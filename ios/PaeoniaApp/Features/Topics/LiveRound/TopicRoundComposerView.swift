import SwiftUI

/// How this person answers a round's question: the two options as big cards, the two of them, or a
/// short line of text. Lock in under the screen sends it.
struct TopicRoundComposerView: View {
    @Bindable var model: TopicRoundModel
    let composer: TopicRoundComposer
    let question: DailyChallengeQuestion
    var isFocused: FocusState<Bool>.Binding

    var body: some View {
        switch composer {
        case let .pick(options):
            DailyOptionChoicePicker(options: options, selection: model.optionSelection, onSelect: { model.select($0) })
                .paeoniaMarginOffset()
        case .partnerChoice:
            if let options = model.participants.partnerChoiceOptions {
                DailyPartnerChoicePicker(
                    options: options, selection: model.personSelection, onSelect: { model.select(person: $0) }
                )
                .paeoniaMarginOffset()
            }
        case .text:
            DailyAnswerTextField(
                text: $model.text,
                isFocused: isFocused,
                label: .topicsRoundTextLabel,
                placeholder: .topicsRoundTextPlaceholder,
                limit: question.maxAnswerTextLength,
                lines: 1...4,
                keepsLabelAtMargin: true,
                accessibilityIdentifier: "topics.round.text"
            )
        }
    }
}
