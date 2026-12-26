import SwiftUI

extension EnvironmentValues {
    /// The card only needs the deadline. The two positions stay with the map.
    @Entry var nearbyVisitExpiry: Date?
}

/// The Us tab card counts down to a visit or says how long it lasts. Without one it asks when
/// the partners meet next or offers to plan today's visit. The person can swipe the countdown under the
/// other cards until the visit starts, and the question for 30 days. Each is a short row that
/// opens the visit screen with the shared list.
///
/// Home works out `card` (`visitClock`), so the page's change animation covers the card appearing.
struct HomeVisitCard: View {
    let visits: VisitsViewModel
    let card: HomeVisitCardState
    /// The time `card` was worked out for.
    let now: Date
    /// The card under the other cards, which shows only the question the person moved there.
    let isBelow: Bool
    /// The row about a hidden letter. Nil when there is nothing to say.
    var goodbye: HomeGoodbyeRow?

    @State private var isDetailPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            .sheet(isPresented: $isDetailPresented) {
                VisitDetailView(visits: visits, isTogetherToday: card == .togetherToday)
                    .analyticsScreen("visit_detail")
            }
            .preference(key: HomeIsCoveredKey.self, value: isDetailPresented)
    }

    @ViewBuilder
    private var content: some View {
        if card.isMovedDown == isBelow {
            switch card {
            case .hidden:
                EmptyView()
            case .prompt:
                promptRow
                    .homeCardSwipesAway(.homeVisitPromptMoveDown, .moveDown) { await visits.movePromptDown() }
            case .movedPrompt:
                promptRow
            case let .visit(visit):
                countdown(visit)
                    .homeCardSwipesAway(.homeVisitPromptMoveDown, .moveDown) {
                        await visits.moveVisitDown(id: visit.id)
                    }
            case let .movedVisit(visit):
                countdown(visit)
            case let .together(until, place):
                visitCard(headline: Visit.togetherUntilTitle(until), details: [place?.nameAndCity])
            case .togetherToday:
                visitCard(headline: String(localized: .homeVisitTogetherToday), details: [])
            }
        }
    }

    private func countdown(_ visit: Visit) -> some View {
        let phase = visit.phase(on: LockScreenCalendarDate(containing: now, in: .current))
        let daysToGo: Int? = if case let .upcoming(days) = phase { days } else { nil }
        let place = visit.unreadable == true ? String(localized: .visitsPlaceUnavailableHere) : visit.place?.nameAndCity
        return visitCard(
            headline: phase.headline ?? "",
            count: daysToGo,
            details: [place, visit.shortDateRangeText(now: now)]
        )
    }

    /// The whole card opens the visit. With a row about a hidden letter under the visit, each opens
    /// its own screen.
    @ViewBuilder
    private func visitCard(headline: String, count: Int? = nil, details: [String?]) -> some View {
        if goodbye != nil {
            card { visitRow(headline: headline, count: count, details: details) }
        } else {
            Button { isDetailPresented = true } label: {
                PaeoniaCard(padding: PaeoniaSpacing.space12) {
                    visitRow(headline: headline, count: count, details: details)
                        .narrowsToHomeTiles(.trailing)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
            }
            .buttonStyle(.paeoniaPressableCard)
            .accessibilityIdentifier("home.visit.card")
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private func card(identifier: String = "home.visit.card", @ViewBuilder visit: () -> some View) -> some View {
        let visitButton = Button { isDetailPresented = true } label: { visit() }
            .accessibilityIdentifier(identifier)
        if let goodbye {
            PaeoniaCard(padding: PaeoniaSpacing.space12) {
                VStack(spacing: PaeoniaSpacing.space12) {
                    visitButton
                        .accessibilityActions { moveDownAction }
                    Divider().overlay(Color.paeoniaBorder)
                    goodbye
                }
                .buttonStyle(.paeoniaPressableRow)
                .narrowsToHomeTiles(.trailing)
            }
            // Otherwise the swipe gives one of the buttons the whole card as its place on the screen.
            // The swipe's own action then belongs to the card, where VoiceOver doesn't reach it.
            .accessibilityElement(children: .contain)
            .transition(.opacity)
        } else {
            PaeoniaCard(padding: PaeoniaSpacing.space12) {
                visitButton
                    .buttonStyle(.paeoniaPressableRow)
                    .narrowsToHomeTiles(.trailing)
            }
            .transition(.opacity)
        }
    }

    /// What the swipe on the card does.
    @ViewBuilder
    private var moveDownAction: some View {
        switch card {
        case .prompt:
            Button { Task { await visits.movePromptDown() } } label: { Text(.homeVisitPromptMoveDown) }
        case let .visit(visit):
            Button { Task { await visits.moveVisitDown(id: visit.id) } } label: { Text(.homeVisitPromptMoveDown) }
        case .hidden, .movedPrompt, .movedVisit, .together, .togetherToday:
            EmptyView()
        }
    }

    /// The headline with the details under it, on one line when they fit and otherwise one line
    /// each, so the dates never break in the middle. A `count` in the headline rolls when it
    /// changes, at midnight or after an edit.
    private func visitRow(headline: String, count: Int?, details: [String?]) -> some View {
        let lines = details.compactMap(\.self)
        return HStack(spacing: PaeoniaSpacing.space12) {
            icon
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(headline)
                    .font(PaeoniaTypography.title)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .paeoniaRollingNumber(Double(count ?? 0))
                    .animation(reduceMotion ? nil : PaeoniaMotion.countRoll, value: count)
                if !lines.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        detailText(lines.joined(separator: " · "))
                            .lineLimit(1)
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(lines, id: \.self) { line in
                                detailText(line)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                            }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            chevron
        }
        .contentShape(Rectangle())
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.paeoniaTextSecondary)
            .monospacedDigit()
            .multilineTextAlignment(.leading)
    }

    private var icon: some View {
        HomeCardIcon(systemName: "airplane")
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityHidden(true)
    }

    /// As tall as a locked answer row, so the cards under it stay on the first screen.
    private var promptRow: some View {
        card(identifier: "home.visit.prompt") {
            HStack(spacing: PaeoniaSpacing.space12) {
                icon
                Text(.homeVisitPromptTitle)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                chevron
            }
            .paeoniaTapTarget()
        }
    }
}

extension View {
    /// Redraw on calendar changes, as soon as the first of the two positions expires, even when
    /// neither phone has moved and no new map state arrives, and when the row about a hidden letter
    /// ends (`HomeGoodbyeLine.ends`).
    func visitClock(_ now: Binding<Date>, nearbyUntil: Date?, goodbyeUntil: Date?) -> some View {
        onCalendarDayChange { now.wrappedValue = Date() }
            .task(id: nearbyUntil) { await redraw(now, at: nearbyUntil) }
            .task(id: goodbyeUntil) { await redraw(now, at: goodbyeUntil) }
    }

    private func redraw(_ now: Binding<Date>, at date: Date?) async {
        guard let date else { return }
        let delay = date.timeIntervalSinceNow
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
        guard !Task.isCancelled else { return }
        now.wrappedValue = Date()
    }
}
