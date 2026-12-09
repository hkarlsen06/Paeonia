import SwiftUI

/// A celebratory streak indicator: a flame that fills liquid-style from the
/// bottom up while the day count ticks toward its value, embers drift off the
/// top, and the haptics and a rising climb build to a payoff pop and chime as it
/// lands. It's the dopamine moment for keeping a streak alive.
///
/// The component is purely presentational. Pass the streak `count` and it plays
/// the count-up on appear. The streak moment and the streak sheet use it as a
/// hero, and `playsCelebration: false` draws it still.
///
/// Everything is time-driven and deterministic (no external animation state), so
/// it renders the same every play and stays smooth. Once the celebration has
/// played out, the embers fade and the timeline pauses, so an idle screen stops
/// redrawing. With Reduce Motion on, or `playsCelebration: false`, it shows the
/// final, full-flame state immediately with a single light haptic instead of the
/// build-up. A full flame always lands with the chime, Reduce Motion included.
struct PaeoniaStreakFlame: View {
    let count: Int
    var playsCelebration: Bool = true
    /// A broken streak that can be bought back: the flame renders cold and dim
    /// (no fill, glow, embers, or celebration) so it reads as "slipped". The
    /// `count` is then the lost streak length the restore would bring back. The
    /// "get it back" action lives in the surrounding surface, not here.
    var isBroken: Bool = false
    /// A free freeze protects this live streak. Show a full ice flame without motion.
    var isFrozen: Bool = false
    /// Tops the flame up to full with a pop, then keeps the living flicker, without
    /// the count-up or its haptic ticks. The first top-up each day climbs and lands
    /// with a firm haptic and the chime. Later ones stay quiet. For surfaces that
    /// show the streak on its own (e.g. the streak detail sheet), not the earn-it
    /// moment. Ignored while celebrating or broken. With Reduce Motion the flame
    /// shows full and only the haptic and chime play.
    var ambientMotion: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isAnimating = false
    /// True while running the calm top-up (vs. the count-up celebration), so the
    /// timeline fills from part way up and leaves the number alone.
    @State private var isAmbient = false
    /// True once the top-up has reached full, so the flicker can drop to a calmer frame rate.
    @State private var isToppedUp = false
    /// True while running the one-shot drain that turns a full flame into the cold,
    /// frozen broken pool when a slipped streak first appears.
    @State private var isBreaking = false
    /// True once the celebration has played out. The timeline pauses and the embers
    /// are removed so nothing redraws while the screen sits idle.
    @State private var isSettled = false
    @State private var hasStarted = false
    @State private var animationStart = Date()
    @State private var driver: Task<Void, Never>?
    /// The wave phase the drain settles on, so the static frozen pool matches the
    /// last animated frame instead of snapping to a different ripple.
    @State private var frozenPhase: CGFloat = 0

    // Payoff accents, nudged by the driver the instant the flame fills.
    @State private var flameScale: CGFloat = 1
    @State private var glowFlare: CGFloat = 0
    @State private var emberOpacity: Double = 1

    @ScaledMetric(relativeTo: .largeTitle) private var scaledFlameHeight: CGFloat = Self.baseFlameHeight
    @ScaledMetric(relativeTo: .largeTitle) private var scaledNumberSize: CGFloat = Self.baseNumberSize

    private static let baseFlameHeight: CGFloat = 132
    private static let baseNumberSize: CGFloat = 54
    /// Largest Dynamic Type growth the flame follows. Past this (about the
    /// accessibility2 size) the flame and number stay put so they don't crowd out
    /// the rest of the screen. The caption under the number keeps scaling.
    private static let maxTextScale: CGFloat = 1.4
    /// Frame spacing for the flicker once the top-up is full. It moves slowly, so 30 fps reads as smooth.
    private static let ambientFrameInterval: TimeInterval = 1.0 / 30
    /// The top-up climbs only the last notes, because it starts with the flame part way up.
    private static let topUpClimbNotes = 4
    /// How far through the fill the climb's last note lands, so the flame tops off
    /// on the leading tone before the chime resolves it.
    private static let climbEnd = 0.9
    /// How long the payoff pop and glow get to finish before the embers fade.
    private static let afterglowDuration: Double = 1.0
    private static let emberFadeDuration: Double = 0.6

    private var flameHeight: CGFloat { min(scaledFlameHeight, Self.baseFlameHeight * Self.maxTextScale) }
    private var numberSize: CGFloat { min(scaledNumberSize, Self.baseNumberSize * Self.maxTextScale) }
    private var flameWidth: CGFloat { flameHeight * 0.84 }

    /// One frame of the flame. `brokenness` (0 alive, 1 slipped) crossfades the warm
    /// flame into the cold frozen pool, so the same layout serves the living flame,
    /// the static broken state, and every frame of the drain between.
    private struct Frame {
        var level: CGFloat
        var phase: CGFloat
        var flicker: CGFloat
        var value: Int
        var emits = false
        var brokenness: CGFloat = 0
    }

    var body: some View {
        content
            .onAppear(perform: start)
            .onDisappear(perform: stop)
            .onChange(of: reduceMotion) { _, enabled in
                if enabled { stop() }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
    }

    @ViewBuilder
    private var content: some View {
        if isAnimating && !reduceMotion && !isFrozen {
            TimelineView(
                .animation(minimumInterval: isToppedUp ? Self.ambientFrameInterval : nil, paused: isSettled)
            ) { timeline in
                let elapsed = timeline.date.timeIntervalSince(animationStart)
                layout(isBreaking ? breakingFrame(elapsed: elapsed) : playingFrame(elapsed: elapsed))
            }
        } else {
            // Reduce Motion, a calm/static use, or the settled end of a drain: the
            // full settled flame, or the cold frozen pool once a streak has slipped.
            layout(restingFrame)
        }
    }

    private var restingFrame: Frame {
        Frame(
            level: isBroken || isUnlit ? StreakFlameMotion.brokenLevel : 1,
            phase: isBroken ? frozenPhase : 0,
            flicker: 0,
            value: count,
            brokenness: isBroken ? 1 : 0
        )
    }

    /// One frame of the celebration or the ambient top-up. The top-up fills from part
    /// way up with the number settled. The celebration fills from empty while the
    /// number climbs.
    private func playingFrame(elapsed: TimeInterval) -> Frame {
        let level = isAmbient
            ? StreakFlameMotion.topUpLevel(at: elapsed)
            : StreakFlameMotion.fillLevel(at: elapsed)
        return Frame(
            level: level,
            phase: CGFloat(elapsed * StreakFlameMotion.waveSpeed),
            flicker: StreakFlameMotion.flicker(at: elapsed),
            value: isAmbient ? count : Int((Double(count) * Double(level)).rounded()),
            emits: !isAmbient && !isSettled
        )
    }

    /// One frame of the drain: the flame falls from full to the cold pool while the
    /// wave eases to a freeze and the warm color bleeds out to grey.
    private func breakingFrame(elapsed: TimeInterval) -> Frame {
        let progress = CGFloat(StreakFlameMotion.smoothstep(min(elapsed / StreakFlameMotion.breakDuration, 1)))
        let startLevel = StreakFlameMotion.brokenStartLevel
        return Frame(
            level: startLevel + (StreakFlameMotion.brokenLevel - startLevel) * progress,
            phase: StreakFlameMotion.breakPhase(at: elapsed),
            // The living flicker fades out as the flame goes still.
            flicker: StreakFlameMotion.flicker(at: elapsed) * (1 - progress),
            value: count,
            brokenness: progress
        )
    }

    private func layout(_ frame: Frame) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            flameView(frame)
            counter(frame)
        }
    }

    private func flameView(_ frame: Frame) -> some View {
        // An unlit flame has no warm glow.
        let alive = isUnlit || isFrozen ? 0 : Double(1 - frame.brokenness)
        return Group {
            if isFrozen && !isBroken && !isUnlit {
                FrozenStreakFlame()
            } else {
                StreakFlameArt(
                    level: frame.level,
                    phase: frame.phase,
                    flicker: frame.flicker,
                    brokenness: frame.brokenness,
                    width: flameWidth
                )
            }
        }
        .frame(width: flameWidth, height: flameHeight)
        .overlay {
            if frame.emits {
                StreakEmberField(start: animationStart)
                    .opacity(emberOpacity)
            }
        }
        .scaleEffect(flameScale)
        // The warm glow shrinks and fades out as the flame cools, with a
        // faint dark shadow fading in to anchor the spent pool.
        .shadow(
            color: PaeoniaPalette.petalLight.paeoniaShade(.dense).opacity((0.5 + 0.5 * Double(glowFlare)) * alive),
            radius: (22 + 26 * glowFlare) * (1 - frame.brokenness) + 8 * frame.brokenness
        )
        .shadow(color: .paeoniaShadow.paeoniaShade(.subtle).opacity(Double(frame.brokenness)), radius: 8)
        .shadow(color: PaeoniaPalette.pink.paeoniaShade(.medium).opacity(Double(glowFlare) * alive), radius: 10)
        .opacity(isUnlit ? 0.5 : 1)
    }

    /// A paused streak is dimmed, not crossed out: the count is still the
    /// person's to win back, so it should read as resting rather than cancelled.
    private func counter(_ frame: Frame) -> some View {
        let brokenness = Double(frame.brokenness)
        return VStack(spacing: PaeoniaSpacing.space4) {
            Text(verbatim: frame.value.formatted())
                .font(.system(size: numberSize, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color.paeoniaTextPrimary.mix(with: .paeoniaTextSecondary, by: brokenness))
                .opacity(1 - 0.3 * brokenness)

            Text(.homeStreakLabel(count: frame.value))
                .paeoniaEyebrowStyle(
                    foreground: Color.paeoniaOrnament.mix(with: .paeoniaTextTertiary, by: brokenness)
                )
        }
        .opacity(isUnlit ? 0.6 : 1)
    }

    /// No streak yet: the flame waits nearly empty and dim instead of fully lit.
    private var isUnlit: Bool {
        !isBroken && count < 1
    }

    private var accessibilityLabel: String {
        if isBroken {
            return String(localized: .streakFlameLostAccessibility(count))
        }

        let text = String(localized: .streakCountAccessibility(count))
        return isFrozen ? String(localized: .streakFrozenAccessibility(text)) : text
    }
}

// MARK: - Sequence

extension PaeoniaStreakFlame {

    private func start() {
        guard !hasStarted else { return }
        hasStarted = true
        guard !isFrozen else { return }

        let celebrates = playsCelebration && !reduceMotion && !isBroken && count >= 1
        if celebrates {
            animationStart = Date()
            isAmbient = false
            isAnimating = true
            driver = Task { @MainActor in
                await runCountUp()
            }
            return
        }

        // A slipped streak drains from a full, warm flame down to the cold frozen
        // pool when the restore surface opens, instead of appearing already broken.
        let breaks = isBroken && !reduceMotion && count >= 1
        if breaks {
            animationStart = Date()
            isBreaking = true
            isAnimating = true
            driver = Task { @MainActor in
                await runBreak()
            }
            return
        }

        // A calm flame for at-rest surfaces: no count-up, just a top-up to full with
        // a firm haptic the first time each day, then the living flicker.
        let ambient = ambientMotion && !isBroken && count >= 1
        if ambient, !reduceMotion {
            animationStart = Date()
            isAmbient = true
            isAnimating = true
            driver = Task { @MainActor in
                await runTopUp()
            }
            return
        }

        isAnimating = false
        // A broken streak is not a celebration, so it stays silent.
        if ambient {
            if !Self.hasFilledToday { landFirstFillToday() }
        } else if playsCelebration, !isBroken {
            PaeoniaHaptics.streakContinued()
            GameSound.chime.play(in: .app)
        }
    }

    /// Leaves a consistent state when the view goes away. A run that already
    /// finished stays settled. A run cut short resets to the start, so the next
    /// appearance plays it again instead of showing a half-played flame with a
    /// timeline that never stops.
    private func stop() {
        guard let driver else { return }
        driver.cancel()
        self.driver = nil
        hasStarted = false
        isAnimating = false
        isBreaking = false
        isSettled = false
        isToppedUp = false
        flameScale = 1
        glowFlare = 0
        emberOpacity = 1
    }

    /// Fires the rising soft ticks and climb in step with the climbing number, then
    /// the payoff hit, the chime and a quick flare the instant the flame tops out.
    @MainActor
    private func runCountUp() async {
        let notes = min(max(count, 1), GameSound.climbNotes)
        let filled = await climb(notes: notes, over: StreakFlameMotion.fillDuration) { fraction in
            PaeoniaHaptics.streakTick(intensity: 0.32 + 0.5 * fraction)
        }
        guard filled else { return }

        PaeoniaHaptics.streakCelebrated()
        GameSound.chime.play(in: .app)
        pop()

        await windDown()
    }

    /// Waits for the top-up to reach full, then pops the flame and leaves the
    /// flicker running at a calmer frame rate. Only the first top-up of the day
    /// climbs and lands with the haptic and chime, so opening the sheet again later
    /// that day stays quiet.
    @MainActor
    private func runTopUp() async {
        let isFirstToday = !Self.hasFilledToday
        if isFirstToday {
            guard await climb(notes: Self.topUpClimbNotes, over: StreakFlameMotion.topUpDuration, tick: { _ in })
            else { return }
            landFirstFillToday()
        } else {
            guard await sleep(StreakFlameMotion.topUpDuration) else { return }
        }
        pop()
        isToppedUp = true
        driver = nil
    }

    /// Plays `notes` rising climb notes, each at the moment the fill passes its rung,
    /// calling `tick` with how far up the climb each note is. The last note is the
    /// leading tone the chime resolves, as Draw & Guess's letters lead into its
    /// chime. Returns `false` if the run was cancelled before the fill ended.
    @MainActor
    private func climb(notes: Int, over duration: Double, tick: (Double) -> Void) async -> Bool {
        var lastTime = 0.0
        for index in 0..<notes {
            let fraction = notes == 1 ? 1 : Double(index) / Double(notes - 1)
            let noteTime = duration * StreakFlameMotion.inverseSmoothstep(fraction * Self.climbEnd)
            guard await sleep(noteTime - lastTime) else { return false }
            lastTime = noteTime

            GameSound.climb.play(in: .app, variation: GameSound.climbStep(index, of: notes))
            tick(fraction)
        }
        return await sleep(duration - lastTime)
    }

    private static let filledDateKey = "paeonia.streak.filledHapticDate"

    private static var hasFilledToday: Bool {
        guard let last = UserDefaults.standard.object(forKey: filledDateKey) as? Date else { return false }
        return Calendar.current.isDateInToday(last)
    }

    private func landFirstFillToday() {
        UserDefaults.standard.set(Date(), forKey: Self.filledDateKey)
        PaeoniaHaptics.streakFilled()
        GameSound.chime.play(in: .app)
    }

    /// The quick swell and glow flare the instant the flame fills.
    private func pop() {
        withAnimation(.spring(response: 0.34, dampingFraction: 0.45)) {
            flameScale = 1.14
            glowFlare = 1
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.7).delay(0.16)) {
            flameScale = 1
        }
        withAnimation(PaeoniaMotion.easeOut(duration: 0.9).delay(0.12)) {
            glowFlare = 0
        }
    }

    /// Once the pop and glow have finished, fades the embers and pauses the
    /// timeline so an idle screen stops redrawing.
    @MainActor
    private func windDown() async {
        guard await sleep(Self.afterglowDuration) else { return }
        withAnimation(PaeoniaMotion.standardCurve(duration: Self.emberFadeDuration)) {
            emberOpacity = 0
        }
        guard await sleep(Self.emberFadeDuration) else { return }
        isSettled = true
        driver = nil
    }

    /// Holds the drain on screen for its full duration, then settles the flame into
    /// the static frozen pool so the timeline can stop redrawing.
    @MainActor
    private func runBreak() async {
        frozenPhase = StreakFlameMotion.breakPhase(at: StreakFlameMotion.breakDuration)
        try? await Task.sleep(for: .seconds(StreakFlameMotion.breakDuration))
        guard !Task.isCancelled else { return }
        isBreaking = false
        isAnimating = false
        driver = nil
    }

    /// Sleeps for `seconds`, returning `false` if the run was cancelled.
    private func sleep(_ seconds: Double) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return !Task.isCancelled
    }
}

#if DEBUG
#Preview("Count up") {
    PaeoniaStreakFlame(count: 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
}

#Preview("Big streak") {
    PaeoniaStreakFlame(count: 128)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
}

#Preview("Static (settled)") {
    PaeoniaStreakFlame(count: 7, playsCelebration: false)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.paeoniaBackgroundPrimary)
        .preferredColorScheme(.dark)
}
#endif
