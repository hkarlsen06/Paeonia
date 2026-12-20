import SwiftUI

/// Counts up from 0 to the number of days a couple has been together, with soft ticks
/// that rise as the number climbs and a heart burst when it lands. The day count is
/// the one the milestone card uses (`RelationshipMilestoneCalculator.daysTogether`),
/// so the two always agree.
///
/// A couple that got together today sees "Today is day one" instead of a 0. A long
/// relationship counts no slower than `DaysTogetherCountUp.maxDuration`. Under Reduce
/// Motion the final number fades in with no ticks. Once the payoff has played,
/// `onHeld` runs while the number holds still, a moment before it lifts and fades away.
/// `onFinished` runs as it starts to, so what comes next can rise in under it and the
/// screen is never empty.
struct RelationshipDaysReveal: View {
    let onHeld: () -> Void
    let onFinished: () -> Void
    private let days: Int

    @State private var isShown = false
    @State private var countStart: Date?
    @State private var hasLanded = false
    /// Once interrupted, the count never restarts, even if motion comes back.
    @State private var skipsCount = false
    @State private var prepared = false
    @State private var burstID: Int?
    @State private var popCount = 0
    @State private var isLeaving = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var scaledNumberSize: CGFloat = 88
    private var numberSize: CGFloat { min(scaledNumberSize, 144) }

    /// `startedOn` is the couple's start date as `yyyy-MM-dd`, the stored format.
    init(
        startedOn: String,
        now: Date = Date(),
        onHeld: @escaping () -> Void = {},
        onFinished: @escaping () -> Void = {}
    ) {
        self.onHeld = onHeld
        self.onFinished = onFinished
        days = max(0, RelationshipMilestoneCalculator().daysTogether(startedOn: startedOn, now: now) ?? 0)
    }

    private var countUp: DaysTogetherCountUp {
        DaysTogetherCountUp(days: days)
    }

    var body: some View {
        // Read here, since the keyframe closure can't read view state.
        let pops = !reduceMotion && !skipsCount

        VStack(spacing: PaeoniaSpacing.space4) {
            if days == 0 {
                Text(.onboardingDaysTogetherDayOne)
                    .font(.system(size: numberSize * 0.5, weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                TimelineView(.animation(paused: countStart == nil || hasLanded || !pops)) { context in
                    Text(shownDays(at: context.date), format: .number)
                }
                .font(.system(size: numberSize, weight: .semibold, design: .serif))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.4)

                Text(.onboardingDaysTogetherUnit(count: days))
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .foregroundStyle(.paeoniaTextPrimary)
        // Behind the number, so the hearts come out from under it.
        .background {
            if let burstID, pops {
                MilestoneHeartBurst(unit: numberSize)
                    .id(burstID)
            }
        }
        .keyframeAnimator(initialValue: CGFloat(1), trigger: popCount) { content, scale in
            content.scaleEffect(pops ? scale : 1)
        } keyframes: { _ in
            SpringKeyframe(1.12, duration: 0.18, spring: .snappy)
            SpringKeyframe(1, duration: 0.5, spring: .bouncy)
        }
        .scaleEffect(isShown || !pops ? 1 : 0.85)
        .offset(y: isLeaving && pops ? -PaeoniaSpacing.space16 : 0)
        .opacity(isShown && !isLeaving ? 1 : 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            days == 0
                ? Text(.onboardingDaysTogetherDayOne)
                : Text(.onboardingDaysTogetherAccessibility(days))
        )
        .onChange(of: reduceMotion) { _, enabled in
            guard enabled else { return }
            burstID = nil
            if !hasLanded { skipsCount = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { finish() }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { finish() }
        .task(id: skipsCount) {
            await run()
        }
    }

    private func shownDays(at date: Date) -> Int {
        if hasLanded || skipsCount || reduceMotion {
            return days
        }
        guard let countStart else {
            return 0
        }
        return countUp.value(at: date.timeIntervalSince(countStart))
    }

    // MARK: Script

    private func run() async {
        guard !Task.isCancelled, !hasLanded else {
            return
        }

        if reduceMotion || skipsCount {
            hasLanded = true
            withAnimation(PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionSlow)) {
                isShown = true
            }
            guard await sleep(PaeoniaMotion.motionSlow) else { return }
            payoff(celebrates: false)
            guard await sleep(0.6) else { return }
            await leave()
            return
        }

        withAnimation(PaeoniaMotion.cardReveal) {
            isShown = true
        }
        // A beat on 0 before it starts climbing.
        guard await sleep(0.45) else { return }

        if days > 0 {
            await count()
            guard !Task.isCancelled else { return }
        }

        hasLanded = true
        payoff(celebrates: true)
        // Lets the hearts finish before what comes next.
        guard await sleep(1.3) else { return }
        await leave()
    }

    /// Lets the caller build what comes next while the number holds still, then lifts
    /// the number away and hands over as it goes. A build that holds the main thread
    /// delays the sleep instead of freezing the number on its way out.
    private func leave() async {
        if !prepared {
            prepared = true
            onHeld()
        }
        guard await sleep(0.15) else { return }
        finish()
    }

    private func finish() {
        guard !isLeaving else { return }
        if !prepared {
            prepared = true
            onHeld()
        }
        withAnimation(PaeoniaMotion.easeOut(duration: 0.5)) {
            isLeaving = true
        }
        onFinished()
    }

    /// Plays the ticks in step with the number, and returns as it lands.
    private func count() async {
        let countUp = countUp
        countStart = Date()
        var elapsed: TimeInterval = 0

        for tick in countUp.ticks {
            guard await sleep(tick.time - elapsed) else { return }
            elapsed = tick.time
            PaeoniaHaptics.streakTick(intensity: tick.intensity)
            GameSound.tick.play(in: .app, intensity: tick.intensity)
        }

        _ = await sleep(countUp.duration - elapsed)
    }

    private func payoff(celebrates: Bool) {
        if celebrates {
            popCount += 1
            burstID = popCount
        }
        PaeoniaHaptics.milestoneReached()
        // Tick's own level, which the ticks rise to. At the event level Win jumped out of
        // the quiet count (2026-11-26).
        GameSound.win.play(in: .app, level: .subtle)
    }

    /// Sleeps for `seconds`, returning false if the reveal went away meanwhile.
    private func sleep(_ seconds: TimeInterval) async -> Bool {
        if seconds > 0 {
            try? await Task.sleep(for: .seconds(seconds))
        }
        return !Task.isCancelled
    }
}

#if DEBUG
#Preview("Two years") {
    RelationshipDaysReveal(startedOn: "2024-08-17", now: Date())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaeoniaGlowBackground())
        .preferredColorScheme(.dark)
}

#Preview("A few days") {
    RelationshipDaysReveal(startedOn: "2026-10-12", now: Date())
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(PaeoniaGlowBackground())
        .preferredColorScheme(.dark)
}

#Preview("Today") {
    RelationshipDaysReveal(
        startedOn: Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()),
        now: Date()
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(PaeoniaGlowBackground())
    .preferredColorScheme(.dark)
}
#endif
