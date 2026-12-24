import SwiftUI

/// The first question both have answered: their flower opens in both their colors
/// (`FirstFlowerView`). While iOS has not asked about notifications yet, question time follows on
/// the same screen, so the daily reminder is not asked in a second one.
/// `RootPairingPermissionPrimerCoordinator` decides when it shows, once for each of the two.
///
/// It fades in over the app and out again, because the flower is not a place the person went to.
struct FirstDayEndingView: View {
    let asksQuestionTime: Bool
    let questionTimeModel: QuestionTimeModel
    /// True when a reminder time was saved.
    let onFinish: (_ savedQuestionTime: Bool) -> Void

    @State private var isShown = false
    @State private var isAskingQuestionTime = false

    var body: some View {
        ZStack {
            if isAskingQuestionTime {
                QuestionTimeStep(context: .paired, placement: .standalone, model: questionTimeModel) { minutes in
                    leave(savedQuestionTime: minutes != nil)
                }
                .transition(.opacity)
            } else {
                FirstFlowerView {
                    guard asksQuestionTime else { return leave(savedQuestionTime: false) }
                    withAnimation(fade) { isAskingQuestionTime = true }
                }
                .transition(.opacity)
            }
        }
        .opacity(isShown ? 1 : 0)
        .onAppear {
            withAnimation(fade) { isShown = true }
        }
    }

    private var fade: Animation { .easeOut(duration: PaeoniaMotion.motionDefault) }

    private func leave(savedQuestionTime: Bool) {
        withAnimation(fade) {
            isShown = false
        } completion: {
            onFinish(savedQuestionTime)
        }
    }
}
