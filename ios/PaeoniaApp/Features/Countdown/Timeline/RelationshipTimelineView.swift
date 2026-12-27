import AppIntents
import SwiftUI

/// Sheet opened from the Us tab milestone card: the couple's milestone history and
/// what's ahead, laid out like a lyrics screen. The couple's own countdowns, both
/// birthdays and their visits sit between the milestones by date. Tapping one edits it, and the plus
/// menu adds them. "Together for X days" and the next event below it are the
/// focus; past milestones sit above and later events below, each blurring and
/// fading a step further the more rows it is away from the focus. The effect is
/// anchored to the content, not the viewport, so the focus is sharp wherever it lands.
/// The blur is an opening veil: the first scroll dissolves it so every row is
/// readable while exploring, the way Apple Music clears lyric blur on scrub.
/// Before the couple sets their start date, the focal line asks for it instead and
/// opens the date editor.
///
/// Owns its whole presentation (navigation bar, detent, background) like
/// `RelationshipDateEditorView`, so callers only need
/// `.sheet { RelationshipTimelineView(...) }`.
struct RelationshipTimelineView: View {
    /// The couple's start date as an `yyyy-MM-dd` string (`couples.started_on`).
    let startedOn: String?
    let isSaving: Bool
    let onSave: (Date) async -> Bool
    /// The couple's countdowns and birthdays. Nil shows milestones only (previews).
    var coupleDates: CoupleDatesViewModel?
    var names = CoupleDateNames()

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// The couple's visits. Nil leaves them out (previews).
    @Environment(VisitsViewModel.self) private var visits: VisitsViewModel?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isEditorPresented = false
    @State private var selectedDate = Date()
    @State private var dateEditor: CoupleDateEditor?
    /// Once the user scrolls, the veil dissolves for the rest of the presentation —
    /// re-blurring rows someone is trying to read would fight them.
    @State private var isVeilLifted = false
    /// The instant every day count is measured from. Refreshed when the calendar
    /// day changes so a sheet left open overnight moves to the new day.
    @State private var now = Date()
    /// A date that moves turns the flower from where it stood.
    @State private var flowerMemory = CountdownFlowerMemory()
    @State private var scrollPosition = ScrollPosition(
        id: RelationshipTimelineView.heroID,
        anchor: RelationshipTimelineView.focalUnitPoint
    )

    private static let pastLimit = 4
    private static let upcomingLimit = 8
    /// Where the focal line sits in the viewport on open — a little above center,
    /// with any history peeking out blurred above it.
    private static let focalUnitPoint = UnitPoint(x: 0, y: 0.3)
    private static let heroID = "timeline.hero"

    var body: some View {
        NavigationStack {
            PaeoniaReadableScroll(maxWidth: .infinity) {
                timelineContent
            }
            .scrollPosition($scrollPosition)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                // The rows arrive after the sheet first lays out, above the focal line
                // as well as below it. Until the user touches the list, keep the focal
                // line where it opened instead of letting new rows push it down.
                guard !isVeilLifted else { return }
                scrollPosition.scrollTo(id: Self.heroID, anchor: Self.focalUnitPoint)
            }
            .closesOnSwipeRight { dismiss() }
            .onScrollPhaseChange { _, newPhase in
                // Only the user's own touch lifts the veil, not the sheet opening
                // at the focal line.
                guard newPhase == .tracking || newPhase == .interacting, !isVeilLifted else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment) {
                    isVeilLifted = true
                }
            }
            .background(.paeoniaSurfacePrimary)
            .navigationTitle(Text(.homeMilestoneTimelineTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.large])
        .presentationBackground(.paeoniaSurfacePrimary)
        .onCalendarDayChange { now = Date() }
        .sheet(isPresented: $isEditorPresented) {
            RelationshipDateEditorView(
                selectedDate: $selectedDate,
                isEditing: startedOn != nil,
                isSaving: isSaving,
                onSave: onSave
            )
            .analyticsScreen("start_date_editor")
        }
        .sheet(item: $dateEditor) { editor in
            if let coupleDates {
                CoupleDateEditorSheet(editor: editor, coupleDates: coupleDates, names: names)
                    .analyticsScreen("couple_date_editor")
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(action: presentEditor) {
                Image(systemName: "pencil")
                    .accessibilityLabel(Text(.homeMilestoneEditAction))
            }
        }

        if coupleDates != nil {
            ToolbarItem(placement: .topBarTrailing) {
                addMenu
            }
        }

        PresenceToolbarItem()
        ToolbarItem(placement: .confirmationAction) {
            PaeoniaToolbarConfirmation(.commonDone) { dismiss() }
        }
    }

    private var timelineContent: some View {
        let past = pastEvents
        let upcoming = upcomingEvents
        // Kept apart, so an event that crosses the hero without changing order still animates.
        let eventIDs = [past.map(\.id), upcoming.map(\.id)]
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space32) {
            if let startDate {
                RelationshipTimelineStartRow(date: startDate, onEdit: presentEditor)
                    .modifier(veil(distance: past.count + 1))
            }

            ForEach(Array(past.enumerated()), id: \.element.id) { index, event in
                eventRow(for: event, isPast: true)
                    .modifier(veil(distance: past.count - index))
            }

            hero
                .id(Self.heroID)
                .modifier(veil(distance: 0))

            if let next = upcoming.first {
                CountdownFlower(
                    daysLeft: next.daysRemaining, opensToday: next.date >= Calendar.current.startOfDay(for: now),
                    memory: flowerMemory)
            }

            ForEach(Array(upcoming.enumerated()), id: \.element.id) { index, event in
                // The next event is in focus with the hero, so what's coming is readable on open.
                eventRow(for: event, isPast: false)
                    .modifier(veil(distance: index))
            }
        }
        // Rows slide aside for an event that is added, moved by an edit or removed, by
        // this phone or live from the partner. Keyed on the ids, so the veil lifting and
        // the day count keep their own timing.
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: eventIDs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, PaeoniaSpacing.screenTopSpacing)
        .padding(.bottom, PaeoniaSpacing.space40)
    }

    private func veil(distance: Int) -> TimelineVeilEffect {
        TimelineVeilEffect(distance: distance, isLifted: isVeilLifted || reduceTransparency)
    }

    @ViewBuilder
    private var hero: some View {
        if let startedOn {
            togetherHero(startedOn: startedOn)
        } else {
            Button(action: presentEditor) {
                Text(.homeMilestoneSetupTitle)
                    .font(PaeoniaTypography.display)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityHint(Text(.homeMilestoneSetupAccessibilityHint))
        }
    }

    private func togetherHero(startedOn: String) -> some View {
        let days = daysTogether(startedOn: startedOn)
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            heroTitle(startedOn: startedOn)
                .font(PaeoniaTypography.display)
                .foregroundStyle(.paeoniaTextPrimary)
                // Rolls when the start date changes, and at midnight while the sheet stays open.
                .paeoniaRollingNumber(Double(days))
                .animation(reduceMotion ? nil : PaeoniaMotion.countRoll, value: days)

            if let startDate {
                Text(.homeMilestoneTimelineSince(
                    startDate.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
                ))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    /// "Together for 6 months and 3 days", or a first-day line while the count is still 0.
    private func heroTitle(startedOn: String) -> Text {
        daysTogether(startedOn: startedOn) == 0
            ? Text(.homeMilestoneTimelineFirstDay)
            : Text(.homeMilestoneTimelineTogetherFor(Self.togetherText(startedOn: startedOn, now: now)))
    }

    private func eventRow(for event: CoupleDateEvent, isPast: Bool) -> some View {
        // Siri can tell which date "this one" is from what is on screen.
        eventButton(for: event, isPast: isPast)
            .appEntityIdentifier(
                event.coupleDateID.map { EntityIdentifier(for: CoupleDateEntity.self, identifier: $0) }
            )
    }

    @ViewBuilder
    private func eventButton(for event: CoupleDateEvent, isPast: Bool) -> some View {
        if case .milestone = event.kind {
            RecapTimelineLink(day: event.date) { eventLabel(for: event, isPast: isPast) }
        } else if let editor = CoupleDateEditor(event), coupleDates != nil {
            // The couple's own dates open their editor. Milestones come from the start
            // date, which the pencil edits.
            Button { dateEditor = editor } label: {
                eventLabel(for: event, isPast: isPast)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityHint(Text(.homeMilestoneTimelineEditHint))
        } else {
            eventLabel(for: event, isPast: isPast)
        }
    }

    private func eventLabel(for event: CoupleDateEvent, isPast: Bool) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(verbatim: event.title(names: names))
                .font(PaeoniaTypography.heroTitle)
                .foregroundStyle(isPast ? .paeoniaTextSecondary : .paeoniaTextPrimary)

            caption(for: event)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(isPast ? .paeoniaTextTertiary : .paeoniaOrnament)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func caption(for event: CoupleDateEvent) -> Text {
        if event.daysRemaining == 0 {
            return Text(.homeMilestoneToday)
        }
        if event.daysRemaining == 1 {
            return Text(.homeMilestoneTomorrow)
        }
        let date = event.date.formatted(dateFormat(for: event.date))
        if event.daysRemaining < 0 {
            return Text(verbatim: date)
        }
        return Text(verbatim: "\(date) · \(Self.daysText(event.daysRemaining))")
    }

    /// Adds a countdown, or a birthday that isn't set yet.
    private var addMenu: some View {
        Menu {
            Button { dateEditor = .newCountdown } label: {
                Label { Text(.homeMilestoneCountdownNewAction) } icon: { Image(systemName: "calendar.badge.plus") }
            }
            if visits != nil {
                Button { dateEditor = .newVisit } label: {
                    Label { Text(.homeVisitPlanAction) } icon: { Image(systemName: "airplane") }
                }
            }
            ForEach(missingBirthdays, id: \.self) { userID in
                Button { dateEditor = .birthday(userID) } label: {
                    Label {
                        Text(userID == names.currentUserID
                            ? .homeMilestoneBirthdayAddOwn
                            : .homeMilestoneBirthdayAddPartner(names.partnerName))
                    } icon: {
                        Image(systemName: "gift")
                    }
                }
            }
        } label: {
            Image(systemName: "plus")
                .accessibilityLabel(Text(.homeMilestoneTimelineAddAction))
        }
    }

    private var startDate: Date? {
        startedOn.flatMap { try? PairingStartDate(rawValue: $0) }?.date()
    }

    /// The elapsed whole days. The count comes from the calculator so it matches the
    /// milestone schedule (100 days together lands exactly on the 100-days
    /// milestone). It is never negative: a partner who set the start date from a
    /// time zone that is already on the next day would otherwise produce -1.
    private func daysTogether(startedOn: String) -> Int {
        max(0, RelationshipMilestoneCalculator().daysTogether(startedOn: startedOn, now: now) ?? 0)
    }

    private func presentEditor() {
        selectedDate = startDate ?? Date()
        isEditorPresented = true
    }
}

extension RelationshipTimelineView {
    // MARK: - Derived values

    private var dates: CoupleDates {
        coupleDates?.dates ?? CoupleDates()
    }

    /// The couple's members whose birthday isn't set, the signed-in person first.
    private var missingBirthdays: [UUID] {
        [names.currentUserID, names.partnerUserID]
            .compactMap { $0 }
            .filter { dates.birthdays[$0] == nil }
    }

    /// Recomputed per render so the list refreshes after an edit while the sheet stays
    /// open. The math is a handful of bounded calendar additions.
    private var pastEvents: [CoupleDateEvent] {
        CoupleDateTimeline().past(
            startedOn: startedOn,
            dates: dates,
            visits: visits?.state.visits ?? [],
            now: now,
            limit: Self.pastLimit
        )
    }

    private var upcomingEvents: [CoupleDateEvent] {
        CoupleDateTimeline().upcoming(
            startedOn: startedOn,
            dates: dates,
            visits: visits?.state.visits ?? [],
            now: now,
            milestoneLimit: Self.upcomingLimit
        )
    }

    /// Weekday, day and month, plus the year when the date is not in the current
    /// year. Past rows from earlier years and upcoming rows more than a year out
    /// would otherwise read as the wrong year.
    private func dateFormat(for date: Date) -> Date.FormatStyle {
        let format = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide)
        return Calendar.current.isDate(date, equalTo: now, toGranularity: .year) ? format : format.year()
    }
}

extension RelationshipTimelineView {
    /// Formats a whole-day count as "9 days" / "9 dager". Two plain catalog keys
    /// stand in for pluralization, matching the countdown card's until/until.one
    /// pattern. (Foundation's day-unit styles say "døgn" in Norwegian, which is the
    /// wrong word for this copy.)
    static func daysText(_ days: Int) -> String {
        days == 1
            ? String(localized: .homeMilestoneTimelineDaysOne)
            : String(localized: .homeMilestoneTimelineDays(days.formatted()))
    }

    /// The time since the start date as "7 years, 1 month and 2 days" /
    /// "7 år, 1 måned og 2 dager". Units that are 0 are left out.
    static func togetherText(startedOn: String, now: Date) -> String {
        let time = RelationshipMilestoneCalculator().timeTogether(startedOn: startedOn, now: now)
        var parts: [String] = []
        if let years = time?.year, years > 0 {
            parts.append(years == 1
                ? String(localized: .homeMilestoneTimelineYearsOne)
                : String(localized: .homeMilestoneTimelineYears(years.formatted())))
        }
        if let months = time?.month, months > 0 {
            parts.append(months == 1
                ? String(localized: .homeMilestoneTimelineMonthsOne)
                : String(localized: .homeMilestoneTimelineMonths(months.formatted())))
        }
        if let days = time?.day, days > 0 {
            parts.append(daysText(days))
        }
        return parts.formatted(.list(type: .and))
    }
}

private struct RelationshipTimelineStartRow: View {
    let date: Date
    let onEdit: () -> Void

    var body: some View {
        Button(action: onEdit) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(.homeMilestoneTimelineStarted)
                    .font(PaeoniaTypography.heroTitle)
                    .foregroundStyle(.paeoniaTextSecondary)

                Text(date, format: .dateTime.weekday(.wide).day().month(.wide).year())
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextTertiary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableRow)
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(.homeMilestoneTimelineEditHint))
    }
}

/// The lyrics-screen treatment: each row softens a step further per row of
/// distance from the focus (the "Together for X days" line and the next event),
/// so "now" is always sharp no matter where it sits, even when there's no history
/// above it. Content-anchored, not viewport-anchored, and fully lifted once the
/// user starts exploring.
private struct TimelineVeilEffect: ViewModifier {
    /// How many rows this row is away from the focus. 0 is in focus.
    let distance: Int
    let isLifted: Bool

    func body(content: Content) -> some View {
        // Three steps out reaches full softness.
        let softness = isLifted ? 0 : min(Double(distance) / 3, 1)
        content
            .blur(radius: softness * 5)
            .opacity(1 - 0.6 * softness)
    }
}

#if DEBUG
#Preview {
    Color.paeoniaBackgroundPrimary
        .ignoresSafeArea()
        .sheet(isPresented: .constant(true)) {
            RelationshipTimelineView(
                startedOn: "2026-01-08",
                isSaving: false,
                onSave: { _ in true }
            )
        }
        .environment(PaeoniaBannerCenter())
        .preferredColorScheme(.dark)
}
#endif
