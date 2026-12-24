import SwiftUI

// MARK: - Motion

/// Timing and curves for the streak flame. Every value is a pure function of
/// elapsed time, so each play looks the same.
package enum StreakFlameMotion {
    /// How long the flame takes to fill and the number to reach its count.
    package static let fillDuration: Double = 1.3
    /// How quickly the liquid surface ripples, in wave cycles per second.
    package static let waveSpeed: Double = 0.85
    /// At-rest surfaces top the flame up from this level to full over `topUpDuration`,
    /// then pop, so opening the streak still ends on a full flame.
    static let topUpStartLevel: CGFloat = 0.25
    package static let topUpDuration: Double = 1.2
    /// A slipped streak doesn't start broken. When the restore surface opens it
    /// drains from a full, warm flame down to the cold pool over this long.
    package static let breakDuration: Double = 1.6
    /// The flame begins full when it slips, then settles at the low frozen pool.
    package static let brokenStartLevel: CGFloat = 1
    package static let brokenLevel: CGFloat = 0.22
    /// The surface sloshes at this speed as it drains, easing to a standstill.
    static let breakWaveSpeed: Double = 1.4

    package static func smoothstep(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped * clamped * (3 - 2 * clamped)
    }

    /// Where `smoothstep` reaches `value`, so a moment can be timed to a fill level.
    package static func inverseSmoothstep(_ value: Double) -> Double {
        0.5 - sin(asin(1 - 2 * min(max(value, 0), 1)) / 3)
    }

    package static func fillLevel(at elapsed: TimeInterval) -> CGFloat {
        CGFloat(smoothstep(min(elapsed / fillDuration, 1)))
    }

    package static func topUpLevel(at elapsed: TimeInterval) -> CGFloat {
        topUpStartLevel + (1 - topUpStartLevel) * CGFloat(smoothstep(min(elapsed / topUpDuration, 1)))
    }

    /// The faint living flicker, a slightly wider and shorter flame then back.
    package static func flicker(at elapsed: TimeInterval) -> CGFloat {
        CGFloat(sin(elapsed * 6.3) * 0.5 + sin(elapsed * 11.7) * 0.2)
    }

    /// The wave phase during the drain. The surface sloshes at `breakWaveSpeed` and
    /// eases to a standstill by `breakDuration`, freezing the liquid mid-ripple.
    package static func breakPhase(at elapsed: TimeInterval) -> CGFloat {
        let time = min(elapsed, breakDuration)
        // Integral of a speed that decays linearly from breakWaveSpeed to zero.
        return CGFloat(breakWaveSpeed * (time - time * time / (2 * breakDuration)))
    }
}

// MARK: - Styles

package enum StreakFlameStyle {
    package static let ice = LinearGradient(
        colors: [.paeoniaTextPrimary, PaeoniaPalette.blue, PaeoniaPalette.blue.paeoniaShade(.strong)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    /// The empty flame: a dim vessel waiting to be filled.
    package static let empty = LinearGradient(
        colors: [.paeoniaSurfaceHighlight.paeoniaShade(.dense), .paeoniaSurfaceSecondary.paeoniaShade(.strong)],
        startPoint: .top,
        endPoint: .bottom
    )

    static let liquid = LinearGradient(
        colors: [PaeoniaPalette.petalLight, PaeoniaPalette.pink, PaeoniaPalette.gold],
        startPoint: .top,
        endPoint: .bottom
    )

    static let rim = LinearGradient(
        colors: [PaeoniaPalette.petalLight.paeoniaShade(.dense), PaeoniaPalette.gold.paeoniaShade(.strong)],
        startPoint: .top,
        endPoint: .bottom
    )

    static let brokenLiquid = LinearGradient(
        colors: [.paeoniaTextSecondary.paeoniaShade(.medium), .paeoniaSurfaceHighlight.paeoniaShade(.strong)],
        startPoint: .top,
        endPoint: .bottom
    )

    static let brokenRim = LinearGradient(
        colors: [.paeoniaTextSecondary.paeoniaShade(.strong), .paeoniaSurfaceSecondary.paeoniaShade(.medium)],
        startPoint: .top,
        endPoint: .bottom
    )
}

/// A freeze protects the full streak. Keep its flame full and still, with a snowflake.
package struct FrozenStreakFlame: View {

    package init() {
    }

    package var body: some View {
        GeometryReader { geometry in
            FlameShape()
                .fill(StreakFlameStyle.ice)
                .overlay {
                    FlameShape().stroke(PaeoniaPalette.blue, lineWidth: PaeoniaRadius.strokeEmphasis)
                }
                .overlay {
                    Image(systemName: "snowflake")
                        .font(.system(size: geometry.size.height * 0.32, weight: .medium))
                        .foregroundStyle(.paeoniaBackgroundPrimary)
                        .offset(y: geometry.size.height * 0.15)
                }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Flame art

/// The flame vessel, its liquid, and the glow behind it for one frame.
/// `brokenness` (0 alive, 1 slipped) crossfades the warm flame into the cold pool.
package struct StreakFlameArt: View {
    package let level: CGFloat
    package let phase: CGFloat
    package let flicker: CGFloat
    package let brokenness: CGFloat
    /// Width of the frame this is drawn in. Sizes the glow.
    package let width: CGFloat

    package init(level: CGFloat, phase: CGFloat, flicker: CGFloat, brokenness: CGFloat, width: CGFloat) {
        self.level = level
        self.phase = phase
        self.flicker = flicker
        self.brokenness = brokenness
        self.width = width
    }

    package var body: some View {
        let alive = Double(1 - brokenness)
        let cold = Double(brokenness)
        ZStack {
            aura
                .opacity(alive)

            FlameShape().fill(StreakFlameStyle.empty)

            // The rising liquid, clipped to the flame outline. As a streak slips the
            // warm fill drains and cools, the cold pool crossfading in over it.
            StreakLiquidShape(level: level, phase: phase)
                .fill(StreakFlameStyle.liquid)
                .clipShape(FlameShape())
                .opacity(alive)

            StreakLiquidShape(level: level, phase: phase)
                .fill(StreakFlameStyle.brokenLiquid)
                .clipShape(FlameShape())
                .opacity(cold)

            // A bright rim so the flame edge reads against the plum surface,
            // dimming to a cold edge as it breaks.
            FlameShape().stroke(StreakFlameStyle.rim, lineWidth: PaeoniaRadius.strokeEmphasis)
                .opacity(alive)
            FlameShape().stroke(StreakFlameStyle.brokenRim, lineWidth: PaeoniaRadius.strokeEmphasis)
                .opacity(cold)
        }
        // A faint living flicker, wider and shorter then back, anchored at the base.
        // It fades out as the flame freezes, so a settled broken flame is still.
        .scaleEffect(x: 1 + flicker * 0.02, y: 1 - flicker * 0.015, anchor: .bottom)
    }

    /// A soft glow behind the flame that brightens as it fills.
    private var aura: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [PaeoniaPalette.petalLight.paeoniaShade(.medium).opacity(0.25 + 0.875 * level), .clear],
                    center: .center,
                    startRadius: 0,
                    endRadius: width * 0.75
                )
            )
            .scaleEffect(1.35)
            .blur(radius: 6)
    }
}

// MARK: - Shapes

/// A symmetric flame/teardrop with a pointed tip and a rounded base, drawn in the
/// view's rect so it scales with the surrounding frame.
package nonisolated struct FlameShape: Shape {
    package init() {}
    package func path(in rect: CGRect) -> Path {
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }

        var path = Path()
        path.move(to: point(0.5, 0))
        path.addCurve(to: point(0.92, 0.55), control1: point(0.6, 0.16), control2: point(0.92, 0.34))
        path.addCurve(to: point(0.5, 1), control1: point(0.92, 0.82), control2: point(0.7, 1))
        path.addCurve(to: point(0.08, 0.55), control1: point(0.3, 1), control2: point(0.08, 0.82))
        path.addCurve(to: point(0.5, 0), control1: point(0.08, 0.34), control2: point(0.4, 0.16))
        path.closeSubpath()
        return path
    }
}

/// The liquid inside the flame: everything below a sine-wave surface sitting at
/// `level` (0 empty, 1 full). The surface ripples with `phase` and flattens as it
/// fills, going still at full so the liquid reaches the very tip.
nonisolated struct StreakLiquidShape: Shape {
    var level: CGFloat
    var phase: CGFloat

    var animatableData: CGFloat {
        get { level }
        set { level = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let clampedLevel = min(max(level, 0), 1)
        let surfaceY = rect.maxY - rect.height * clampedLevel
        let amplitude = rect.height * 0.03 * (1 - clampedLevel * 0.7) * min(1, (1 - clampedLevel) * 8)
        let steps = 26

        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: surfaceY))
        for step in 0...steps {
            let fraction = CGFloat(step) / CGFloat(steps)
            let x = rect.minX + rect.width * fraction
            let y = surfaceY + sin((fraction * 2 + phase) * .pi * 2) * amplitude
            path.addLine(to: CGPoint(x: x, y: y))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

// MARK: - Embers

/// A small, deterministic field of glints that rise from the flame and fade out,
/// drawn with `Canvas` so it stays smooth and seeded by index so every play looks
/// the same. It loops until its parent removes it.
package struct StreakEmberField: View {
    package let start: Date

    package init(start: Date) {
        self.start = start
    }

    private static let emberCount = 14

    package var body: some View {
        TimelineView(.animation) { timeline in
            let elapsed = timeline.date.timeIntervalSince(start)
            Canvas(opaque: false, rendersAsynchronously: true) { context, size in
                draw(in: &context, size: size, elapsed: elapsed)
            }
        }
        .allowsHitTesting(false)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, elapsed: TimeInterval) {
        for index in 0..<Self.emberCount {
            let seed = Double(index)
            let period = 1.6 + rand(seed, 3.1) * 1.4
            // Each ember loops on its own offset so they don't pulse in unison.
            let loop = (elapsed + rand(seed, 7.7) * period).truncatingRemainder(dividingBy: period) / period
            let fade = sin(loop * .pi)

            guard fade > 0.01 else { continue }

            let drift = sin(loop * .pi * 2 + seed) * 0.06
            let x = size.width * (0.5 + (rand(seed, 11.3) - 0.5) * 0.5 + drift)
            let y = size.height * (0.92 - loop * 0.9)
            let radius = 1 + rand(seed, 5.5) * 1.7
            let rect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)

            context.fill(Path(ellipseIn: rect), with: .color(emberColor(index).opacity(0.7 * fade)))
        }
    }

    private func emberColor(_ index: Int) -> Color {
        switch index % 3 {
        case 0: PaeoniaPalette.petalLight
        case 1: PaeoniaPalette.gold
        default: PaeoniaPalette.pink
        }
    }

    /// Deterministic pseudo-random value in `0...1` from a seed and a salt.
    private func rand(_ seed: Double, _ salt: Double) -> Double {
        let value = sin(seed * salt + salt) * 43_758.5453
        return value - floor(value)
    }
}
