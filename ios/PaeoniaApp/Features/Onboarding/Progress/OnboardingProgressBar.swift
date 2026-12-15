import SwiftUI

/// The thin bar at the top of the onboarding screens. VoiceOver reads it as
/// "Getting set up" with the percent done.
struct OnboardingProgressBar: View {
    let fraction: Double

    var body: some View {
        ProgressView(value: clampedFraction)
            .progressViewStyle(OnboardingProgressBarStyle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.onboardingProgressLabel))
            .accessibilityValue(Text(clampedFraction, format: .percent.precision(.fractionLength(0))))
    }

    private var clampedFraction: Double {
        min(max(fraction, 0), 1)
    }
}

private struct OnboardingProgressBarStyle: ProgressViewStyle {
    func makeBody(configuration: Configuration) -> some View {
        OnboardingProgressTrack(fraction: configuration.fractionCompleted ?? 0)
    }
}

/// Screens with their own step count use just the track, without a
/// second progress indicator announcing onboarding percentages.
struct OnboardingProgressTrack: View {
    let fraction: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Rectangle()
            .fill(.paeoniaAccentPrimary)
            .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment) { fill in
                fill.scaleEffect(x: fraction, anchor: .leading)
            }
            .background(Color.paeoniaTextPrimary.paeoniaShade(.subtle))
            .clipShape(.capsule)
            .frame(height: PaeoniaSpacing.space4)
    }
}

#if DEBUG
#Preview {
    @Previewable @State var fraction = 3.0 / 8
    VStack(spacing: PaeoniaSpacing.space24) {
        OnboardingProgressBar(fraction: fraction)
        Button {
            fraction = min(fraction + 1.0 / 8, 1)
        } label: {
            Text(verbatim: "Next")
        }
    }
    .padding()
    .background(PaeoniaGlowBackground())
    .preferredColorScheme(.dark)
}
#endif
