import SwiftUI

/// "Speed bonus +2" for the first 15 seconds, then "Speed bonus +1" until 30
/// seconds. Gold marks only this. It fades out when the time is over, with no
/// sound, no haptic and nothing turning red.
struct DrawAndGuessSpeedBonusLabel: View {
    let viewModel: DrawAndGuessViewModel
    /// The tier the last look at the clock gave, or nil before the first one.
    @State private var lastTier: Int?

    var body: some View {
        let tier = lastTier ?? viewModel.speedBonusTier
        // The label keeps the last tier while it fades, so it never flashes "+0".
        Label {
            Text(.gamesDrawAndGuessGuessSpeedBonus(max(tier, 1)))
                .paeoniaRollingNumber(Double(max(tier, 1)))
        } icon: {
            Image(systemName: "bolt.fill")
                .accessibilityHidden(true)
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(Color.paeoniaCelebration)
        .opacity(tier > 0 ? 1 : 0)
        .animation(PaeoniaMotion.meaningfulMoment, value: tier)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spokenHint(tier: tier)))
        .accessibilityHidden(tier == 0)
        .task(id: viewModel.speedBonus) { await followTiers() }
    }

    /// Looks again each time the tier drops. A `TimelineView` with these dates never wakes
    /// when it first shows before the clock starts, because it has no dates then.
    private func followTiers() async {
        lastTier = viewModel.speedBonusTier
        for date in tierChangeDates where date > .now {
            try? await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
            guard !Task.isCancelled else { return }
            lastTier = viewModel.speedBonusTier
        }
    }

    private var tierChangeDates: [Date] {
        guard case let .counting(startedAt) = viewModel.speedBonus else { return [] }
        return [
            startedAt.addingTimeInterval(DrawAndGuessSpeedBonus.fastWindow + 0.05),
            startedAt.addingTimeInterval(DrawAndGuessSpeedBonus.window + 0.05),
        ]
    }

    private func spokenHint(tier: Int) -> LocalizedStringResource {
        tier >= DrawAndGuessSpeedBonus.fastPoints
            ? .gamesDrawAndGuessGuessSpeedBonusFastA11Y
            : .gamesDrawAndGuessGuessSpeedBonusA11Y
    }
}

/// A 3 point gold line under the replay that drains from full to empty over the
/// 30 seconds. A small notch marks the 15 second point, where the bonus drops
/// from 2 to 1. Reduce Motion drops the line and keeps the label alone.
struct DrawAndGuessSpeedBonusLine: View {
    let viewModel: DrawAndGuessViewModel
    let width: CGFloat
    @State private var isExpired = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !isCounting || isExpired)) { _ in
            let isAvailable = viewModel.speedBonusIsAvailable
            let remaining = viewModel.speedBonusRemaining() ?? DrawAndGuessSpeedBonus.window
            let fraction = remaining / DrawAndGuessSpeedBonus.window
            let notch = DrawAndGuessSpeedBonus.fastWindow / DrawAndGuessSpeedBonus.window
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.paeoniaCelebration)
                    .frame(width: width * fraction, height: 3)
                // The line reaches the notch when the bonus drops, and the notch goes with it.
                Capsule()
                    .fill(Color.paeoniaCelebration)
                    .frame(width: 2, height: 9)
                    .offset(x: width * notch - 1)
                    .opacity(fraction > notch ? 1 : 0)
            }
            .frame(width: width, alignment: .leading)
            .opacity(isAvailable ? 1 : 0)
            .animation(PaeoniaMotion.meaningfulMoment, value: isAvailable)
            .animation(PaeoniaMotion.stateChange, value: fraction > notch)
        }
        .frame(height: 3)
        .accessibilityHidden(true)
        .task(id: viewModel.speedBonus) {
            isExpired = false
            guard case let .counting(startedAt) = viewModel.speedBonus else { return }
            let remaining = DrawAndGuessSpeedBonus.window + 0.1 - Date().timeIntervalSince(startedAt)
            if remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining))
            }
            if !Task.isCancelled {
                isExpired = true
            }
        }
    }

    private var isCounting: Bool {
        if case .counting = viewModel.speedBonus { true } else { false }
    }
}
