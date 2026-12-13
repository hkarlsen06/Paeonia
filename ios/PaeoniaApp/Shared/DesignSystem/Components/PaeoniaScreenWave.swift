import CoreHaptics
import DistortionWavesKit
import SwiftUI

/// Plays a distortion wave over the whole window, from `source` (a frame in global
/// coordinates). Read it with `@Environment(\.screenWave)`. It does nothing outside
/// `PaeoniaScreenWaveHost`, and nothing under Reduce Motion or VoiceOver. The host sets
/// the style's `cornerRadius` to the window's own, and plays the wave's own haptic and sound
/// with it, so a caller that gets `true` plays no haptic of its own for the same moment. `onEnd`
/// runs once a wave that played is over, however it ended, so a flow can move on then.
/// `isAvailable` says whether a wave can play now, so a screen can show its end state in the
/// picture the wave bends.
struct ScreenWaveAction {
    fileprivate(set) var isAvailable = false
    fileprivate var play: (
        _ source: CGRect, _ style: DistortionWaveStyle, _ onEnd: @escaping () -> Void
    ) -> Bool = { _, _, _ in false }

    @discardableResult
    func callAsFunction(
        from source: CGRect,
        style: DistortionWaveStyle,
        onEnd: @escaping () -> Void = {}
    ) -> Bool {
        play(source, style, onEnd)
    }
}

extension EnvironmentValues {
    @Entry var screenWave = ScreenWaveAction()
}

/// Draws a screen wave over the whole window, bars included. Sits once at the app's root.
/// The wave bends a picture of the window taken when it starts: SwiftUI cannot pass UIKit
/// views such as the PencilKit canvas or the bars through the kit's shaders, and the kit
/// mounts each side several times, so a live screen cannot be one. The wave is decoration,
/// so a touch ends it at once. The rules for waves are in the `paeonia-libraries-dev` skill.
struct PaeoniaScreenWaveHost: ViewModifier {
    private struct Run: Identifiable {
        let id = UUID()
        let picture: UIImage
        /// In the host's coordinates.
        let source: CGRect
        let style: DistortionWaveStyle
        let onEnd: () -> Void
        var isRevealed = false
    }

    /// Seconds into `GameSound.wave` of its release (`ios/Scripts/wave-sound.py`). A wave with a
    /// shorter pull starts the sound later in, so the release lands on the launch.
    static let soundRelease: TimeInterval = 0.5

    @State private var run: Run?
    @State private var haptic: (any CHHapticPatternPlayer)?
    /// The whole window, in global coordinates.
    @State private var frame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @Environment(\.scenePhase) private var scenePhase

    private var wavesAllowed: Bool { !reduceMotion && !voiceOverEnabled && scenePhase == .active }

    func body(content: Content) -> some View {
        content
            .environment(\.screenWave, ScreenWaveAction(isAvailable: wavesAllowed, play: play))
            .allowsHitTesting(run == nil)
            .onChange(of: wavesAllowed) { _, allowed in
                if !allowed, let run { finish(run.id, animated: false) }
            }
            .overlay {
                Color.clear
                    // Measured inside the safe area it ignores, so it is the window's frame.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { newFrame in
                        // A picture of the old size would stretch, so a resize or a fold ends the wave.
                        if newFrame.size != frame.size, let run { finish(run.id, animated: false) }
                        frame = newFrame
                    }
                    .overlay {
                        if let run { wave(run) }
                    }
                    .ignoresSafeArea()
            }
    }

    private func wave(_ run: Run) -> some View {
        DistortionWave(
            isRevealed: run.isRevealed,
            source: run.source,
            style: run.style,
            onFinish: { finish(run.id) }
        ) {
            picture(run.picture)
        } revealed: {
            picture(run.picture)
        }
        .id(run.id)
        // The picture under the wave is old, so the touch that ends it does nothing else.
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in finish(run.id) })
        // The wave starts when this flips, so it mounts at rest first. The haptic and the
        // sound start with it, so their pull and release land on the wave's.
        .onAppear {
            self.run?.isRevealed = true
            haptic = ScreenWaveHaptics.play(for: run.style)
            GameSound.wave.play(in: .app, from: max(0, Self.soundRelease - run.style.anticipation))
        }
        .transition(.opacity)
    }

    private func picture(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }

    private func play(from source: CGRect, style: DistortionWaveStyle, onEnd: @escaping () -> Void) -> Bool {
        guard wavesAllowed, run == nil,
              // As the screen is now. What it last showed can still hold a cover that has just
              // closed, such as the story composer partway off the edge.
              let picture = PaeoniaAppWindow.snapshot(of: frame, afterChanges: true) else { return false }
        var style = style
        style.cornerRadius = PaeoniaAppWindow.cornerRadius
        let run = Run(
            picture: picture,
            source: source.offsetBy(dx: -frame.minX, dy: -frame.minY),
            style: style,
            onEnd: onEnd
        )
        self.run = run
        // The app takes no other touches until the wave ends, so its end must not hang on
        // the kit's callback alone.
        Task {
            try? await Task.sleep(for: .seconds(style.duration + 1))
            finish(run.id)
        }
        return true
    }

    private func finish(_ id: UUID, animated: Bool = true) {
        guard let run, run.id == id else { return }
        try? haptic?.stop(atTime: CHHapticTimeImmediate)
        haptic = nil
        GameSound.wave.stop()
        guard animated else {
            self.run = nil
            run.onEnd()
            return
        }
        // The picture still shows the screen as it was at the start. A short fade hands
        // over to the live screen instead of a cut. A flow that moves on at the end waits
        // for the fade, or its next screen would start under the picture.
        withAnimation(PaeoniaMotion.easeOut(duration: 0.2), completionCriteria: .removed) {
            self.run = nil
        } completion: {
            run.onEnd()
        }
    }
}

/// The haptic of a screen wave, timed from its style: a soft buzz that tightens while the
/// screen falls toward the source, a beat of silence, a full-strength thump and crack as the
/// front leaves it, and a buzz that fades as the swell travels out. The release is the
/// strongest moment, so the pull stays near half its strength and stops just before it:
/// a buzz right up to a tap masks the tap.
private enum ScreenWaveHaptics {
    static func play(for style: DistortionWaveStyle) -> (any CHHapticPatternPlayer)? {
        let launch = style.anticipation
        let pullEnd = launch - 0.06
        let swell = style.travel * 0.4
        return PaeoniaHapticPattern.play(
            [
                .buzz(at: 0, duration: pullEnd, sharpness: 0.1),
                .tap(at: launch, sharpness: 0.45),
                .tap(at: launch + 0.025, sharpness: 1),
                .buzz(at: launch + 0.04, duration: swell, sharpness: 0.35),
            ],
            curves: [
                CHHapticParameterCurve(
                    parameterID: .hapticIntensityControl,
                    controlPoints: [
                        .init(relativeTime: 0, value: 0.1),
                        .init(relativeTime: pullEnd, value: 0.5),
                        .init(relativeTime: pullEnd + 0.01, value: 1),
                        .init(relativeTime: launch + 0.04, value: 0.7),
                        .init(relativeTime: launch + swell, value: 0),
                    ],
                    relativeTime: 0
                ),
            ]
        )
    }
}
