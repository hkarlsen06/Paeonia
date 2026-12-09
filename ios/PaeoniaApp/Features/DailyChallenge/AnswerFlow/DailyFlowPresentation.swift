import SwiftUI

/// Stable source ids for the Daily Challenge zoom transition. The Home prompt card and
/// the Questions-tab hero card each tag themselves with one of these via
/// `.matchedTransitionSource`, and `MainTabView` zooms the answer flow's full-screen
/// cover out of whichever card opened it. (Partner-answer cards use their question id.)
enum DailyFlowZoom {
    static let us = "dailyFlow.us"
    static let questions = "dailyFlow.questions"
}

extension View {
    /// Dismisses the keyboard when the user taps anywhere on the view that isn't an
    /// interactive control. This is a convenience for sighted users, not an
    /// accessibility control, so it intentionally does not advertise a button trait
    /// (VoiceOver dismisses the keyboard through its own affordances). Shared by the
    /// daily challenge flow and the Questions-tab partner-answer flow.
    func dismissesKeyboardOnTap(_ action: @escaping () -> Void) -> some View {
        contentShape(Rectangle()).onTapGesture(perform: action)
    }
}

/// How the answer flow's cover appears.
enum DailyFlowEntrance: Equatable {
    /// It zooms out of the card that opened it (`DailyFlowSource`).
    case zoom
    /// It is there at once in place of the screen, with no zoom, under `curtain` until
    /// that fades (`DailyFlowCurtainView`). Closing it still zooms into the card.
    case inPlace(curtain: DailyFlowCurtain?)
}

/// What covers the answer flow when it opens in place of the screen, before it fades
/// away. It looks like the screen that was there, so that screen seems to fade into the flow.
enum DailyFlowCurtain: Equatable {
    /// The launch screen, while the cold launch's own launch screen still shows.
    case launchScreen
    /// The glow the first day sequence fades out to, after it.
    case glow
}

/// Shows `curtain` over the flow and fades it out once. The launch screen waits for the
/// question first, with its spinner, so the flow is never seen loading. The glow has no
/// spinner, so it fades at once. Core Animation plays the fade (`LaunchScreenCanvas`), so
/// building the flow in the same update can't cut it short.
struct DailyFlowCurtainView: View {
    let curtain: DailyFlowCurtain
    let waitsForQuestion: Bool

    @State private var hasFaded = false

    var body: some View {
        if !hasFaded {
            LaunchScreenCanvas(
                look: curtain == .launchScreen ? .launchScreen : .glow,
                isFading: curtain == .glow || !waitsForQuestion
            ) {
                hasFaded = true
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Presents a cover with no animation. A SwiftUI transaction does not turn off a
/// full-screen cover's slide, so UIKit animations stay off from the change until the
/// cover's content appears, or for `limit` at most.
@MainActor
enum PresentingInPlace {
    private static let limit: Duration = .milliseconds(500)

    static func begin(_ change: () -> Void) {
        UIView.setAnimationsEnabled(false)
        change()
        Task {
            try? await Task.sleep(for: limit)
            end()
        }
    }

    static func end() {
        UIView.setAnimationsEnabled(true)
    }
}
