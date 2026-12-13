import SwiftUI

/// The end of the first day, after the first question's reveal: it says the two answered
/// their first question together, and closing it shows the things to try on Us
/// (`HomeFirstStepsCard`). While iOS has not asked about notifications yet, it is the
/// question time step, so the daily reminder is asked here and not in a second sheet.
/// `RootPairingPermissionPrimerCoordinator` decides when it shows.
struct FirstDayEndingView: View {
    let partnerName: String
    let asksQuestionTime: Bool
    let questionTimeModel: QuestionTimeModel
    /// True when a reminder time was saved.
    let onFinish: (_ savedQuestionTime: Bool) -> Void

    @ScaledMetric(relativeTo: .largeTitle) private var heartSize: CGFloat = 46

    var body: some View {
        if asksQuestionTime {
            QuestionTimeStep(context: .firstDayDone, placement: .standalone, model: questionTimeModel) { minutes in
                onFinish(minutes != nil)
            }
        } else {
            OnboardingStepScaffold(
                title: .onboardingFirstDayDoneTitle,
                message: .onboardingFirstDayDoneMessage(partnerName),
                placement: .standalone,
                primary: OnboardingStepAction(title: .onboardingFirstDayDoneButton) { onFinish(false) }
            ) {
                Image(systemName: "heart.fill")
                    .font(.system(size: min(heartSize, 64), weight: .semibold))
                    .foregroundStyle(.paeoniaOrnament)
                    .accessibilityHidden(true)
            } content: {
                EmptyView()
            }
        }
    }
}
