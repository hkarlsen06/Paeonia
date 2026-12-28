import SwiftUI

extension View {
    /// Plays the partner's answer arriving in the chat right after the user answered.
    /// Apply it to the bubble itself, not its full-width row, so the effects hug the bubble.
    func dailyChatAnswerReveal(isActive: Bool, moments: DailyChatRevealMoments?, seed: String) -> some View {
        modifier(DailyChatAnswerReveal(isActive: isActive, moments: moments, seed: seed))
    }
}

/// When a chat page's reveal reached its moments. The page keeps it, because the chat
/// rebuilds every row when its data changes, so a rebuilt row reads it and carries on
/// where the reveal is instead of playing it again.
@MainActor
final class DailyChatRevealMoments {
    /// When the partner's answer began its reveal.
    var answerStartedAt: Date?
    /// When the pick card began its entrance.
    var matchShownAt: Date?
}

/// The bubble starts hidden behind a blur. Once the chat has faded or slid in, two soft
/// taps build up. Then it springs in with a firm tap and a success haptic, a gold glow,
/// sparkles around its edge, and a petal burst, with the reveal chime. Reduce Motion
/// shows the bubble at once and keeps the landing haptic and chime.
private struct DailyChatAnswerReveal: ViewModifier {
    /// The chat's own entrance, so the build-up starts on a page the person can see.
    private static let entrance = PaeoniaMotion.motionSlow
    private static let buildUpStep: TimeInterval = 0.12
    private static let buildUps: [(after: TimeInterval, intensity: Double)] = [
        (entrance, 0.35), (entrance + buildUpStep, 0.65)
    ]
    private static let landing = entrance + 2 * buildUpStep

    let isActive: Bool
    let moments: DailyChatRevealMoments?
    let seed: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dailyRevealHold) private var hold
    @State private var isHidden: Bool
    @State private var burstStart: Date?
    @State private var landCount = 0

    init(isActive: Bool, moments: DailyChatRevealMoments?, seed: String) {
        self.isActive = isActive
        self.moments = moments
        self.seed = seed
        // Hidden from the first frame, so the bubble never flashes before the reveal. A row
        // rebuilt after the landing starts shown.
        let hasLanded = moments?.answerStartedAt.map { Date.now.timeIntervalSince($0) >= Self.landing } == true
        _isHidden = State(initialValue: isActive && !hasLanded)
    }

    func body(content: Content) -> some View {
        content
            .blur(radius: isHidden ? 14 : 0)
            // The partner's bubble sits on the leading side and grows out of that corner.
            .scaleEffect(isHidden ? 0.72 : 1, anchor: .bottomLeading)
            .opacity(isHidden ? 0 : 1)
            .background { glow }
            .background {
                if let burstStart {
                    GamePetalBloom(start: burstStart, seed: seed)
                        .frame(width: 320, height: 240)
                }
            }
            .overlay { DailyChatRevealSparkles(trigger: landCount) }
            .background { DailyChatCellRaiser(isRaised: isActive) }
            .task(id: isActive) { await play() }
    }

    private var glow: some View {
        RoundedRectangle(cornerRadius: PaeoniaRadius.card)
            .fill(Color.paeoniaCelebration)
            .blur(radius: 18)
            .keyframeAnimator(initialValue: 0.0, trigger: landCount) { view, opacity in
                view.opacity(opacity)
            } keyframes: { _ in
                CubicKeyframe(0.55, duration: 0.18)
                CubicKeyframe(0, duration: 1.1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func play() async {
        guard isActive else {
            isHidden = false
            return
        }
        // Polled rather than observed, so the row isn't redrawn as the morph lands.
        while hold?.hasLanded == false {
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
        }
        let resumes = moments?.answerStartedAt != nil
        let start = moments?.answerStartedAt ?? .now
        moments?.answerStartedAt = start
        guard !reduceMotion else {
            isHidden = false
            if !resumes { land() }
            return
        }
        do {
            for buildUp in Self.buildUps where try await reach(buildUp.after, from: start) {
                PaeoniaHaptics.revealBuildUp(intensity: buildUp.intensity)
            }
            guard try await reach(Self.landing, from: start) else {
                isHidden = false
                burstStart = start.addingTimeInterval(Self.landing)
                return
            }
        } catch {
            return
        }
        withAnimation(.spring(duration: 0.55, bounce: 0.38)) {
            isHidden = false
        }
        burstStart = .now
        landCount += 1
        land()
    }

    /// Waits until `offset` seconds after `start`. False when that moment had passed before
    /// this row showed, as it has for a row the chat rebuilt mid-reveal.
    private func reach(_ offset: TimeInterval, from start: Date) async throws -> Bool {
        let remaining = offset - Date.now.timeIntervalSince(start)
        guard remaining > 0 else { return false }
        try await Task.sleep(for: .seconds(remaining))
        return true
    }

    /// The firm tap and the games' reveal chime, as the bubble lands.
    private func land() {
        PaeoniaHaptics.partnerAnswerLanded()
        GameSound.chime.play(in: .app)
    }
}

/// Lifts the chat row's table cell above its neighbours while `isRaised` is true. Each
/// row is its own table cell, so without this the next cell covers the glow and sparkles
/// that spill past the bubble.
private struct DailyChatCellRaiser: UIViewRepresentable {
    let isRaised: Bool

    func makeUIView(context: Context) -> RaiserView {
        let view = RaiserView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: RaiserView, context: Context) {
        view.isRaised = isRaised
    }

    final class RaiserView: UIView {
        var isRaised = false {
            didSet { apply() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            apply()
        }

        private func apply() {
            var ancestor = superview
            while let current = ancestor, !(current is UITableViewCell) {
                ancestor = current.superview
            }
            ancestor?.layer.zPosition = isRaised ? 1 : 0
        }
    }
}

/// Gold sparkles that pop around a bubble's edge, one after another, each time `trigger`
/// changes. Positions are fractions of the bubble, so most sit just outside it.
private struct DailyChatRevealSparkles: View {
    private struct Spot {
        let x: CGFloat
        let y: CGFloat
        let size: CGFloat
        let delay: TimeInterval
    }

    private static let spots: [Spot] = [
        Spot(x: -0.05, y: 0.15, size: 18, delay: 0),
        Spot(x: 0.22, y: -0.22, size: 12, delay: 0.06),
        Spot(x: 0.62, y: -0.26, size: 20, delay: 0.1),
        Spot(x: 1.06, y: 0.05, size: 14, delay: 0.04),
        Spot(x: 1.08, y: 0.78, size: 22, delay: 0.14),
        Spot(x: 0.7, y: 1.22, size: 12, delay: 0.08),
        Spot(x: 0.28, y: 1.2, size: 16, delay: 0.18),
        Spot(x: -0.07, y: 0.9, size: 11, delay: 0.12)
    ]

    let trigger: Int

    var body: some View {
        GeometryReader { proxy in
            ForEach(Self.spots.indices, id: \.self) { index in
                let spot = Self.spots[index]
                Image(systemName: "sparkle")
                    .font(.system(size: spot.size, weight: .bold))
                    .foregroundStyle(index.isMultiple(of: 3) ? Color.paeoniaTextPrimary : .paeoniaCelebration)
                    .shadow(color: .paeoniaCelebration.paeoniaShade(.strong), radius: 4)
                    .keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, value in
                        view
                            .scaleEffect(value)
                            .rotationEffect(.degrees(value * 45))
                            .opacity(min(value * 2, 1))
                    } keyframes: { _ in
                        LinearKeyframe(0, duration: spot.delay)
                        SpringKeyframe(1.15, duration: 0.28, spring: .bouncy)
                        CubicKeyframe(0, duration: 0.5)
                    }
                    .position(x: spot.x * proxy.size.width, y: spot.y * proxy.size.height)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
