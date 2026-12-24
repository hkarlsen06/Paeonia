import SwiftUI

/// The first time both have answered a question. Your petals come in from the lower left and your
/// partner's from the upper right, and they close into one flower that opens. Then the words come in.
struct FirstFlowerView: View {
    let onContinue: () -> Void

    @State private var play = PeonyPlay.waiting
    @State private var wordsAreIn = false
    @State private var haptics: PaeoniaHapticPlayback?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { window in
            OnboardingStepScaffold(
                title: .flowerFirstTitle,
                message: .flowerFirstMessage,
                messageColor: .paeoniaTextPrimary.paeoniaShade(.dense),
                placement: .standalone,
                primary: OnboardingStepAction(
                    title: .flowerFirstContinue, identifier: "flower.first.continue", action: onContinue),
                isReady: wordsAreIn,
                // The petals fly in over the whole window, so nothing else may move them.
                artEnters: false
            ) {
                Color.clear
                    .frame(width: unit(in: window.size) * 2.4, height: unit(in: window.size) * 2.5)
                    .anchorPreference(key: FirstFlowerPlace.self, value: .bounds) { $0 }
                    .accessibilityElement()
                    .accessibilityLabel(Text(.flowerFirstPicture))
                    .accessibilityAddTraits(.isImage)
            } content: {
                EmptyView()
            }
            // Over the whole screen, because the petals come from outside it. The step's own
            // content ends at the bar with the button.
            .overlayPreferenceValue(FirstFlowerPlace.self) { place in
                GeometryReader { screen in
                    if let place { flower(in: screen.size, at: screen[place], unit: unit(in: window.size)) }
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .background {
            // A touch brings the words in at once. The flower takes the time it takes.
            PaeoniaWindowTouches { down in
                if down { wordsAreIn = true }
            }
            .allowsHitTesting(false)
        }
        .task {
            guard !reduceMotion, !isVoiceOverOn else {
                wordsAreIn = true
                return
            }
            // A phone that can't draw the flower still gets the words.
            try? await Task.sleep(for: .seconds(2))
            if play == .waiting { wordsAreIn = true }
        }
        .task(id: play) {
            guard case .gathering = play else { return }
            try? await Task.sleep(for: .seconds(PeonyGathering.wordsEnter))
            guard !Task.isCancelled else { return }
            wordsAreIn = true
        }
        .onDisappear { haptics?.stop() }
        .holdsPaeoniaBanners()
    }

    /// An open flower is 2.4 units across. It gives up room to large text.
    private func unit(in window: CGSize) -> CGFloat {
        min(window.width * 0.33, window.height * 0.165, 190) * (dynamicTypeSize.isAccessibilitySize ? 0.7 : 1)
    }

    private func flower(in screen: CGSize, at place: CGRect, unit: CGFloat) -> some View {
        PeonyView(
            motion: play,
            stage: PeonyStage(size: screen, center: CGPoint(x: place.midX, y: place.midY), unit: unit),
            onReady: start
        )
        .opacity(play == .waiting ? 0 : 1)
        .animation(reduceMotion ? .easeOut(duration: PaeoniaMotion.motionDefault) : nil, value: play)
    }

    private func start() {
        guard play == .waiting else { return }
        guard !reduceMotion else {
            var flower = PeonyFlower.open
            flower.hasStem = false
            play = .still(flower)
            return
        }
        play = .gathering(since: .now)
        haptics = PaeoniaHaptics.flowerGathered()
    }
}

/// Where the step puts the flower.
private struct FirstFlowerPlace: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

#if DEBUG
#Preview {
    FirstFlowerView {}
        .preferredColorScheme(.dark)
}
#endif
