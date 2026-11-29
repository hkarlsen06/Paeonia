import SwiftUI

/// The streak moment: the flame fills and counts up to the streak, then a title.
/// Shown as a sheet once per counted day, the first time the screen is free after
/// both partners have shown up. A milestone or a free save of a broken streak is the
/// same moment with its own words, and the streak pill replays a milestone for the
/// rest of that streak day.
struct StreakMilestoneView: View {
    let days: Int
    var kind = StreakMilestoneMoment.Kind.milestone
    var onClose: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var flameStarted = false
    @State private var showDetails = false

    /// Lets the sheet finish sliding up before the flame starts, so its fill and
    /// haptics play while the person is looking.
    private static let flameStartDelay: Duration = .milliseconds(450)

    var body: some View {
        PaeoniaScreenScroll {
            VStack(spacing: PaeoniaSpacing.space24) {
                Spacer(minLength: PaeoniaSpacing.space16)

                flame

                VStack(spacing: PaeoniaSpacing.space8) {
                    if kind == .milestone {
                        Text(.streakMilestoneEyebrow)
                            .paeoniaEyebrowStyle(foreground: Color.paeoniaInkGold)
                    }

                    Text(title)
                        .font(PaeoniaTypography.heroTitle)
                        .foregroundStyle(.paeoniaTextPrimary)
                }
                .multilineTextAlignment(.center)
                .opacity(showDetails ? 1 : 0)
                .offset(y: showDetails ? 0 : PaeoniaSpacing.space12)

                Spacer(minLength: PaeoniaSpacing.space16)

                Button(action: close) {
                    Text(.streakMilestoneKeepGoingButton)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .opacity(showDetails ? 1 : 0)
            }
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
            .padding(.vertical, PaeoniaSpacing.space32)
            .paeoniaReadableWidth()
        }
        .background(.paeoniaSurfacePrimary)
        .closesOnSwipeRight(perform: close)
        // Waits for the app to be in front. Haptics do not play while it is opening.
        .task(id: scenePhase) {
            guard scenePhase == .active, !flameStarted else { return }
            try? await Task.sleep(for: Self.flameStartDelay)
            guard !Task.isCancelled else { return }
            flameStarted = true
            revealDetails()
        }
    }

    @ViewBuilder
    private var flame: some View {
        if flameStarted {
            PaeoniaStreakFlame(count: days, playsCelebration: true)
        } else {
            // Holds the flame's space without starting its count-up or haptics.
            PaeoniaStreakFlame(count: days, playsCelebration: false)
                .hidden()
        }
    }

    private var title: LocalizedStringResource {
        switch kind {
        case .day: .streakDayTitle
        case .milestone: StreakMilestoneCopy.title(days: days)
        case .save: .streakSavedEyebrow
        }
    }

    private func close() {
        PaeoniaHaptics.celebrationContinued()
        onClose()
    }

    private func revealDetails() {
        if reduceMotion {
            showDetails = true
        } else {
            withAnimation(PaeoniaMotion.meaningfulMoment.delay(0.28)) {
                showDetails = true
            }
        }
    }
}

/// A streak moment to present.
struct StreakMilestoneMoment: Identifiable, Equatable {
    enum Kind: String {
        /// Both partners showed up today, so the streak counted.
        case day
        case milestone
        /// A free save brought a broken streak back.
        case save
    }

    let days: Int
    var kind = Kind.milestone
    var id: String { "\(kind.rawValue)-\(days)" }
}

/// What decides whether the milestone moment can show right now.
struct StreakMilestoneCheck: Equatable {
    let count: Int
    let savedOn: String?
    let countedToday: String?
    let userID: UUID?
    let isScreenBusy: Bool
}

/// The title for each celebrated streak length. The flame already shows
/// the number of days, so the title names the milestone in words.
enum StreakMilestoneCopy {
    private static let titles: [Int: LocalizedStringResource] = [
        3: .streakMilestoneTitleThreeDays,
        7: .streakMilestoneTitleOneWeek,
        14: .streakMilestoneTitleTwoWeeks,
        30: .streakMilestoneTitleOneMonth,
        50: .streakMilestoneTitleFiftyDays,
        100: .streakMilestoneTitleHundredDays,
        200: .streakMilestoneTitleTwoHundredDays,
        365: .streakMilestoneTitleOneYear,
        500: .streakMilestoneTitleFiveHundredDays,
    ]

    /// Every full year after the first shares one title.
    static func title(days: Int) -> LocalizedStringResource {
        titles[days] ?? .streakMilestoneTitleAnotherYear
    }
}

#if DEBUG
#Preview("One week") {
    StreakMilestoneView(days: 7)
        .preferredColorScheme(.dark)
}

#Preview("Day") {
    StreakMilestoneView(days: 12, kind: .day)
        .preferredColorScheme(.dark)
}
#endif
