#if WIDGET_EXTENSION
import SwiftUI
import WidgetKit

/// Today's question on the Home Screen. It says who has answered and what to do
/// next. It never shows the question or an answer.
struct DailyQuestionHomeView: View {
    @Environment(\.widgetFamily) private var family

    let entry: LockScreenEntry

    private var state: LockScreenQuestionState? {
        entry.snapshot.flatMap { LockScreenQuestionState($0, at: entry.date) }
    }

    var body: some View {
        if let state {
            content(state)
                .accessibilityElement(children: .combine)
                .widgetURL(LockScreenURL.dailyQuestion)
        } else {
            HomeWidgetUnavailableView(
                symbol: "bubble.left.and.bubble.right.fill",
                title: .widgetLockScreenQuestionName,
                message: .widgetPlaceholderAction
            )
        }
    }

    @ViewBuilder
    private func content(_ state: LockScreenQuestionState) -> some View {
        if family == .systemSmall {
            status(state)
        } else {
            // With the largest text, as on an iPad, the rows can't always sit beside the status without
            // cutting one of them off. The status alone still says who has answered.
            ViewThatFits(in: .vertical) {
                HStack(alignment: .top, spacing: 14) {
                    status(state)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    people(state)
                }
                status(state)
            }
        }
    }

    private func status(_ state: LockScreenQuestionState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HomeWidgetHeader(
                symbol: "bubble.left.and.bubble.right.fill",
                title: Text(.widgetLockScreenQuestionName)
            )
            Text(state.text)
                .font(family == .systemSmall ? .subheadline.weight(.semibold) : .title3.weight(.semibold))
                .foregroundStyle(.paeoniaWidgetTextPrimary)
                .lineLimit(4)
                .minimumScaleFactor(0.85)
                // Takes the free height itself, so no spacing around a spacer eats the room a second line needs.
                .frame(maxHeight: .infinity, alignment: .topLeading)
            if let action = action(state) {
                HomeWidgetActionPill(title: action)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Who has answered, for the medium size. The box is as wide as its labels, up to half the widget,
    /// and a label wider than that wraps.
    private func people(_ state: LockScreenQuestionState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            person(.widgetHomeQuestionYou, answered: state.meAnswered)
            person(.widgetHomeQuestionThem, answered: state.partnerAnswered)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(minWidth: 112, maxHeight: .infinity, alignment: .leading)
        .background(Color.paeoniaWidgetTextPrimary.paeoniaShade(.faint), in: RoundedRectangle(cornerRadius: 14))
    }

    private func person(_ label: LocalizedStringResource, answered: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: answered ? "checkmark.circle.fill" : "circle.dotted")
                .font(.body)
                .foregroundStyle(answered ? Color.paeoniaWidgetAccentPrimary : Color.paeoniaWidgetTextSecondary)
                .widgetAccentable(answered)
                .accessibilityHidden(true)
            Text(label)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.paeoniaWidgetTextPrimary)
                .lineLimit(2)
        }
    }

    private func action(_ state: LockScreenQuestionState) -> LocalizedStringResource? {
        switch state {
        case .waiting, .partnerAnswered: .widgetHomeQuestionAnswer
        case .bothAnswered: .widgetHomeQuestionSeeAnswers
        case .waitingForPartner: nil
        }
    }
}
#endif
