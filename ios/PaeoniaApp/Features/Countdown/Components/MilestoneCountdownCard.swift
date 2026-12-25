import SwiftUI

/// The countdown to the couple's next event on the Us tab. Countdown is not a tab of
/// its own. It lives here as a derived value computed from when the couple started
/// (`couples.started_on`).
///
/// The tile is one object, one number and one line: a desk calendar with the day count
/// drawn on its page (`CountdownCalendarView`), and under it what the number counts to,
/// such as "days until 500 days together". The event and its day count come from
/// `CoupleDateTimeline`, so a new couple counts down to their first month, a couple of
/// years counts down to their next anniversary or round day count, and a countdown the
/// couple added or a birthday takes the tile when it comes first. How long the couple has
/// been together and the event's date live in `RelationshipTimelineView`.
///
/// Tapping the tile opens `RelationshipTimelineView` (days together, the milestones
/// ahead, and the date editor). On the event's day the page says "Today" and the heart
/// burst plays on its own, once, with a sound and the petal shower with hearts, when the
/// tile scrolls into view. Without a start date the tile still counts down to a birthday or countdown the
/// couple added. With no date at all the page shows a question mark and the tile opens
/// the date editor.
struct MilestoneCountdownCard: View {
    /// The couple's start date as an `yyyy-MM-dd` string (`couples.started_on`).
    let startedOn: String?
    let isSaving: Bool
    let isLoading: Bool
    let onSave: (Date) async -> Bool
    /// The couple's countdowns and birthdays. Nil shows milestones only.
    let coupleDates: CoupleDatesViewModel?
    let names: CoupleDateNames

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.petalShower) private var petalShower
    @State private var isEditorPresented = false
    @State private var isTimelinePresented = false
    @State private var selectedDate = Date()
    @State private var celebrationID = 0
    @State private var isCelebrating = false
    /// The milestone date last celebrated automatically, so re-renders on the
    /// milestone day don't replay the burst.
    @State private var celebratedMilestoneDate: Date?
    @State private var isOnScreen = false
    /// The instant the countdown is measured from. Refreshed when the calendar day
    /// changes so the card moves to "Today" without needing a reopen.
    @State private var now = Date()
    @State private var isNewCountdownPresented = false
    /// The lower number the count-up starts from, set only for the moment before it rolls.
    /// Nil shows the real number, so a tile that never plays the count-up still says what is true.
    @State private var countsUpFrom: Int?

    init(
        startedOn: String?,
        isSaving: Bool = false,
        isLoading: Bool = false,
        onSave: @escaping (Date) async -> Bool = { _ in false },
        coupleDates: CoupleDatesViewModel? = nil,
        names: CoupleDateNames = CoupleDateNames()
    ) {
        self.startedOn = startedOn
        self.isSaving = isSaving
        self.isLoading = isLoading
        self.onSave = onSave
        self.coupleDates = coupleDates
        self.names = names
    }

    /// The soonest event. Nil only when the couple has no date to count down to.
    private var milestone: CoupleDateEvent? {
        // Built per read so it reflects the current calendar/time zone.
        return CoupleDateTimeline().next(startedOn: startedOn, dates: coupleDates?.dates ?? CoupleDates(), now: now)
    }

    var body: some View {
        calendarButton
        .onCalendarDayChange { now = Date() }
        // A tapped date reminder opens the timeline. `initial` covers a cold launch, where the
        // request is set before this card exists.
        .onChange(of: coupleDates?.isTimelineRequested ?? false, initial: true) { _, isRequested in
            guard isRequested else { return }
            if coupleDates?.consumeTimelineRequest() == .newCountdown {
                isNewCountdownPresented = true
            } else {
                isTimelinePresented = true
            }
        }
        .sheet(isPresented: $isEditorPresented) {
            RelationshipDateEditorView(
                selectedDate: $selectedDate,
                isEditing: startedOn != nil,
                isSaving: isSaving,
                onSave: onSave
            )
            .analyticsScreen("start_date_editor")
        }
        .sheet(isPresented: $isTimelinePresented) {
            RelationshipTimelineView(
                startedOn: startedOn,
                isSaving: isSaving,
                onSave: onSave,
                coupleDates: coupleDates,
                names: names
            )
            .analyticsScreen("relationship_timeline")
        }
        .sheet(isPresented: $isNewCountdownPresented) {
            if let coupleDates {
                CoupleDateEditorSheet(editor: .newCountdown, coupleDates: coupleDates, names: names)
                    .analyticsScreen("couple_date_editor")
            }
        }
        .preference(
            key: HomeIsCoveredKey.self,
            value: isEditorPresented || isTimelinePresented || isNewCountdownPresented
        )
    }

    private var calendarButton: some View {
        let milestone = milestone
        return Button {
            if milestone == nil {
                presentEditor()
            } else {
                isTimelinePresented = true
            }
        } label: {
            calendarLabel(for: milestone)
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(isLoading)
        .accessibilityHidden(isLoading)
        .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: isLoading)
        .accessibilityLabel(milestone.map { accessibilityLabel(for: $0, title: $0.title(names: names)) }
            ?? Text(.homeMilestoneSetupTitle))
        .accessibilityHint(Text(milestone == nil
            ? .homeMilestoneSetupAccessibilityHint : .homeMilestoneTimelineAccessibilityHint))
        // Home builds every card up front, so `onAppear` fires while the tile is still
        // below the fold. Wait until it is actually on screen.
        .onScrollVisibilityChange(threshold: 0.8) { isVisible in
            isOnScreen = isVisible
            guard isVisible, !isLoading, let milestone else { return }
            celebrateIfMilestoneDay(milestone)
        }
        // The number starts about a third of the way down the tile. Counting up from the moment
        // its top edge shows means nobody sees the real number drop first.
        .onScrollVisibilityChange(threshold: 0.35) { isVisible in
            guard isVisible, !isLoading, let milestone else { return }
            countUpOnce(to: milestone.daysRemaining)
        }
        .onChange(of: milestone) { _, milestone in
            if isOnScreen, !isLoading, let milestone {
                countUpOnce(to: milestone.daysRemaining)
                celebrateIfMilestoneDay(milestone)
            }
        }
        .onChange(of: isLoading) { _, isLoading in
            if !isLoading, isOnScreen, let milestone {
                countUpOnce(to: milestone.daysRemaining)
                celebrateIfMilestoneDay(milestone)
            }
        }
    }

    private func calendarLabel(for milestone: CoupleDateEvent?) -> some View {
        let face: CountdownCalendarView.Face
        let line: Text
        if let milestone, !isLoading {
            let title = milestone.title(names: names)
            face = switch milestone.daysRemaining {
            case 0: .today
            case 1: .tomorrow
            case let days: .days(countsUpFrom ?? days)
            }
            line = milestone.daysRemaining <= 1
                ? Text(verbatim: title) : Text(.homeMilestoneUntil(milestone.tileTitle(names: names)))
        } else {
            face = isLoading ? .loading : .empty
            line = Text(.homeMilestoneSetupTitle)
        }
        return tile(face: face, burstID: isCelebrating ? celebrationID : nil, line: line)
    }

    /// Ordinary sizes keep the compact square. At accessibility sizes the calendar and
    /// complete event title determine the height, so neither competes for a fixed square.
    private func tile(face: CountdownCalendarView.Face, burstID: Int?, line: Text) -> some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            CountdownCalendarView(face: face, burstID: burstID)
                .aspectRatio(450.0 / 448.0, contentMode: .fit)
                .homeTilePicture()
                .frame(maxWidth: .infinity, maxHeight: dynamicTypeSize.isAccessibilitySize ? nil : .infinity)

            line
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .contentTransition(.opacity)
                .paeoniaLoadingReveal(isLoading, delay: 0.1)
                .multilineTextAlignment(.center)
                // One line that shrinks a little instead of ending in "…", like the drawing's
                // label beside it. Text drawn on a phone can come out a hair wider than it was
                // measured, which cut "until 2 months" to "until 2 mon…".
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .minimumScaleFactor(dynamicTypeSize.isAccessibilitySize ? 1 : 0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
        .milestoneTileChrome(keepsSquare: !dynamicTypeSize.isAccessibilitySize)
    }

    /// One sentence for VoiceOver, such as "104 days until 500 days together". On screen the
    /// page says "days" under the number, and the line under the calendar says only "until 500 days".
    private func accessibilityLabel(for milestone: CoupleDateEvent, title: String) -> Text {
        switch milestone.daysRemaining {
        case 0:
            Text(verbatim: "\(String(localized: .homeMilestoneToday)), \(title)")
        case 1:
            Text(verbatim: "\(String(localized: .homeMilestoneTomorrow)), \(title)")
        case let days:
            Text(verbatim: "\(days.formatted()) \(String(localized: .homeMilestoneUntilEvent(title)))")
        }
    }

    /// On the first showing after launch the number drops to half and rolls up to `days`.
    /// Reduce Motion shows the real number at once.
    private func countUpOnce(to days: Int) {
        guard !CountUpGate.hasPlayed else { return }
        CountUpGate.hasPlayed = true
        guard !reduceMotion, days > 1 else { return }
        var drop = Transaction()
        drop.disablesAnimations = true
        withTransaction(drop) { countsUpFrom = days / 2 }
        Task {
            // The lower number has to be drawn once, or there is nothing to roll from.
            try? await Task.sleep(for: .milliseconds(50))
            countsUpFrom = nil
        }
    }

    /// Plays the heart burst and the shower once when the card is showing "Today". The moment is
    /// earned by reaching the milestone, not by tapping. Tapping opens the timeline.
    private func celebrateIfMilestoneDay(_ milestone: CoupleDateEvent) {
        guard milestone.daysRemaining == 0, celebratedMilestoneDate != milestone.date else { return }
        celebratedMilestoneDate = milestone.date
        celebrate(milestone)
    }

    private func celebrate(_ milestone: CoupleDateEvent) {
        celebrationID += 1
        petalShower(seed: milestone.id, hearts: true)
        GameSound.win.play(in: .app)
        withAnimation(reduceMotion ? PaeoniaMotion.easeOut(duration: 0.2) : PaeoniaMotion.celebrationReveal) {
            isCelebrating = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 500 : 1_400))
            withAnimation(PaeoniaMotion.easeOut(duration: 0.2)) {
                isCelebrating = false
            }
        }
    }

    private func presentEditor() {
        selectedDate = Date()
        isEditorPresented = true
    }
}

/// Remembers that the tile has counted up once since the app launched, so switching tabs
/// and coming back does not replay it.
private enum CountUpGate {
    static var hasPlayed = false
}

private extension View {
    /// The compact footprint matches the neighboring drawing. Accessibility sizes
    /// keep the full content height. Both layouts preserve the whole tile as a target.
    @ViewBuilder
    func milestoneTileChrome(keepsSquare: Bool) -> some View {
        if keepsSquare {
            frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .padding(.vertical, PaeoniaSpacing.space8)
                .aspectRatio(1, contentMode: .fit)
                .contentShape(Rectangle())
        } else {
            frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, PaeoniaSpacing.space8)
                .contentShape(Rectangle())
        }
    }
}

#if DEBUG
#Preview {
    HStack(alignment: .top, spacing: PaeoniaSpacing.space16) {
        MilestoneCountdownCard(startedOn: "2026-01-08")
        Color.clear
    }
    .padding(.vertical, PaeoniaSpacing.space20)
    .contentMargins(for: .container, edges: .horizontal)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(.paeoniaBackgroundPrimary)
    .preferredColorScheme(.dark)
}
#endif
