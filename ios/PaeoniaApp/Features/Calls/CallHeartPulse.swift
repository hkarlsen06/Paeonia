import SwiftUI

/// What a developer scenario holds still on the call screen, so a screenshot shows it.
nonisolated struct CallScreenPins: Equatable, Sendable {
    /// The heart over the partner at its fullest, with its spray of small hearts in the air.
    var heartHeld = false
    /// The Together sheet open.
    var togetherShown = false
    /// The sleep screen's buttons, which otherwise hide 4 seconds after a tap.
    var sleepControlsShown = false
    /// The quiet screen's ordinary buttons, which otherwise rest again a few seconds after a touch.
    var quietControlsShown = false
    /// The turn button, as if Portrait Orientation Lock held the call upright on a turned phone.
    var turnChoice: CallTurnChoice?
    /// The call's controls as a script that checks frames needs them, which ignores an accessibility client
    /// (`CallHUDPin`).
    var hud: CallHUDPin?
    /// Where the partner is, for a screenshot of the place on the call screen.
    var place: PresencePlacePill.Content?
    /// The previews start tucked away at this edge, as seen.
    var previewsTucked: HorizontalEdge?
}

/// How the call's controls start, for a script that reads the screen's frames through an accessibility client,
/// which makes the app keep the controls up. A tap still hides and shows them.
nonisolated enum CallHUDPin: String, Equatable, Sendable {
    case shown
    case hidden
}

extension EnvironmentValues {
    @Entry var callScreenPins = CallScreenPins()
}

/// A heart that bursts over the partner's face or video each time `count` goes up, for a heart
/// either person sent. It beats twice, lub-dub, in time with `CallHaptics.heart`, while a ring
/// spreads from it and a spray of the Us tab's glossy hearts flies out and floats up. Then it
/// drifts up and fades. Under Reduce Motion it fades in and out without growing, and nothing flies.
/// It takes no touches.
struct CallHeartPulse: View {
    let count: Int
    var size: CGFloat = 96

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.callScreenPins.heartHeld) private var isHeld
    @State private var bursts: [CallHeartBurst] = []

    private struct Frame {
        var scale: CGFloat = 1
        var rise: CGFloat = 0
        var opacity: Double = 0
    }

    var body: some View {
        // The spray sits behind the heart without changing its size, so the heart stays centered on
        // the partner however far the small hearts fly.
        Group {
            if isHeld {
                heart.background {
                    spray { context, center in
                        CallHeartBurst(seed: 7, start: .distantPast)
                            .draw(in: context, center: center, size: size, elapsed: 0.42, showsRing: false)
                    }
                }
            } else {
                pulsing.background {
                    if !reduceMotion { flyingHearts }
                }
            }
        }
        // Turned with the rest of the screen, so the small hearts fly up to the person.
        .callTurned()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: count) { old, new in
            guard new > old, !reduceMotion, !isHeld else { return }
            let burst = CallHeartBurst(seed: .random(in: 0..<1_000_000), start: .now)
            bursts.append(burst)
            Task {
                try? await Task.sleep(for: .seconds(CallHeartBurst.lifetime + 0.1))
                bursts.removeAll { $0.id == burst.id }
            }
        }
    }

    private var heart: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: size))
            .foregroundStyle(
                LinearGradient(
                    colors: [PaeoniaPalette.petalLight, PaeoniaPalette.pink],
                    startPoint: .top, endPoint: .bottom))
            .shadow(color: PaeoniaPalette.petalLight.paeoniaShade(.strong), radius: size * 0.22)
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 12, y: 4)
    }

    private var pulsing: some View {
        heart
            .keyframeAnimator(initialValue: Frame(), trigger: count) { [size] heart, frame in
                heart
                    .scaleEffect(frame.scale)
                    .offset(y: frame.rise * size)
                    .opacity(frame.opacity)
            } keyframes: { _ in
                // Lub, dub, settle, in time with the two taps of `CallHaptics.heart`. Under Reduce
                // Motion it stays at its size.
                KeyframeTrack(\.scale) {
                    MoveKeyframe(reduceMotion ? 1 : 0.3)
                    CubicKeyframe(reduceMotion ? 1 : 1.3, duration: 0.12)
                    CubicKeyframe(reduceMotion ? 1 : 0.95, duration: 0.09)
                    CubicKeyframe(reduceMotion ? 1 : 1.15, duration: 0.08)
                    SpringKeyframe(1, duration: 0.35, spring: .bouncy)
                }
                KeyframeTrack(\.rise) {
                    MoveKeyframe(0)
                    LinearKeyframe(0, duration: 0.75)
                    CubicKeyframe(reduceMotion ? 0 : -0.3, duration: 0.5)
                }
                KeyframeTrack(\.opacity) {
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: 0.08)
                    LinearKeyframe(1, duration: 0.75)
                    CubicKeyframe(0, duration: 0.45)
                }
            }
    }

    /// The ring and the small hearts of every burst still in the air. The clock stops once they land.
    private var flyingHearts: some View {
        TimelineView(.animation(paused: bursts.isEmpty)) { timeline in
            spray { context, center in
                for burst in bursts {
                    burst.draw(
                        in: context, center: center, size: size,
                        elapsed: timeline.date.timeIntervalSince(burst.start), showsRing: true)
                }
            }
        }
    }

    /// A canvas four times the heart's size, so the spray flies past a small face or bubble.
    private func spray(
        _ draw: @escaping (GraphicsContext, CGPoint) -> Void
    ) -> some View {
        Canvas { context, canvasSize in
            draw(context, CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        }
        .frame(width: size * 4, height: size * 4)
    }
}

/// One heart's ring and spray, all drawn from `seed`, so a held screenshot shows the same spray
/// each time.
private struct CallHeartBurst: Identifiable {
    /// Seconds from the heart to the last small heart fading out.
    static let lifetime: TimeInterval = 1.6
    private static let pieceCount = 12
    private static let flyOut: TimeInterval = 0.5
    private static let ringDuration: TimeInterval = 0.6

    /// One small heart. Lengths are in units of the big heart's size.
    private struct Piece {
        let angle: Double
        let distance: CGFloat
        let lift: CGFloat
        let width: CGFloat
        let tilt: Angle
        let spin: Angle
    }

    let id = UUID()
    let start: Date
    private let pieces: [Piece]

    init(seed: Int, start: Date) {
        self.start = start
        let next = KissMath.hashedSequence(seed: seed)
        pieces = (0..<Self.pieceCount).map { index in
            let even = Double(index) / Double(Self.pieceCount) * 2 * .pi
            return Piece(
                angle: even + (next() - 0.5) * 0.45,
                distance: 0.75 + next() * 0.55,
                lift: 0.35 + next() * 0.45,
                width: 0.24 + next() * 0.14,
                tilt: .degrees((next() - 0.5) * 50),
                spin: .degrees((next() - 0.5) * 90)
            )
        }
    }

    func draw(
        in context: GraphicsContext, center: CGPoint, size: CGFloat, elapsed: TimeInterval, showsRing: Bool
    ) {
        guard elapsed >= 0, elapsed < Self.lifetime else { return }
        if showsRing {
            drawRing(in: context, center: center, size: size, elapsed: elapsed)
        }
        let heart = context.resolve(Image(.homeHeart))
        let aspect = heart.size.height / max(heart.size.width, 1)
        let progress = elapsed / Self.lifetime
        let outward = Self.easeOut(min(elapsed / Self.flyOut, 1))
        let opacity = min(elapsed / 0.06, 1) * min((1 - progress) / 0.45, 1)
        let grow = elapsed < 0.15 ? 0.3 + 0.7 * elapsed / 0.15 : 1 - 0.3 * progress

        for piece in pieces {
            let reach = piece.distance * size * outward
            let point = CGPoint(
                x: center.x + cos(piece.angle) * reach,
                y: center.y + sin(piece.angle) * reach - piece.lift * size * progress * progress
            )
            let width = piece.width * size * grow
            var pieceContext = context
            pieceContext.opacity = opacity
            pieceContext.translateBy(x: point.x, y: point.y)
            pieceContext.rotate(by: piece.tilt + piece.spin * progress)
            pieceContext.draw(
                heart, in: CGRect(x: -width / 2, y: -width * aspect / 2, width: width, height: width * aspect))
        }
    }

    private func drawRing(in context: GraphicsContext, center: CGPoint, size: CGFloat, elapsed: TimeInterval) {
        guard elapsed < Self.ringDuration else { return }
        let progress = elapsed / Self.ringDuration
        let radius = size * (0.4 + 1.1 * Self.easeOut(progress))
        let ring = Path(
            ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        var ringContext = context
        ringContext.opacity = 0.7 * (1 - progress)
        ringContext.stroke(ring, with: .color(PaeoniaPalette.petalLight), lineWidth: size * 0.07 * (1 - progress))
    }

    private static func easeOut(_ progress: Double) -> Double {
        1 - pow(1 - progress, 3)
    }
}
