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

    private static let iconSize: CGFloat = 32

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
                cardButton {
                    visitCard(headline: Visit.togetherUntilTitle(until), details: [place?.nameAndCity])
                }
            case .togetherToday:
                cardButton {
                    visitCard(headline: String(localized: .homeVisitTogetherToday), details: [])
                }
            }
        }
    }

    private func countdown(_ visit: Visit) -> some View {
        let phase = visit.phase(on: LockScreenCalendarDate(containing: now, in: .current))
        let daysToGo: Int? = if case let .upcoming(days) = phase { days } else { nil }
        let place = visit.unreadable == true ? String(localized: .visitsPlaceUnavailableHere) : visit.place?.nameAndCity
        return cardButton {
            visitCard(
                headline: phase.headline ?? "",
                count: daysToGo,
                details: [place, visit.shortDateRangeText(now: now)]
            )
        }
    }

    private func cardButton(@ViewBuilder _ card: () -> some View) -> some View {
        Button { isDetailPresented = true } label: { card() }
            .buttonStyle(.paeoniaPressableCard)
            .accessibilityIdentifier("home.visit.card")
            .transition(.opacity)
    }

    /// The headline with the details under it, on one line when they fit and otherwise one line
    /// each, so the dates never break in the middle. A `count` in the headline rolls when it
    /// changes, at midnight or after an edit.
    private func visitCard(headline: String, count: Int? = nil, details: [String?]) -> some View {
        let lines = details.compactMap(\.self)
        return PaeoniaCard(padding: PaeoniaSpacing.space12) {
            HStack(spacing: PaeoniaSpacing.space12) {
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
            .narrowsToHomeTiles(.trailing)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.paeoniaTextSecondary)
            .monospacedDigit()
            .multilineTextAlignment(.leading)
    }

    private var icon: some View {
        Image(systemName: "airplane")
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(width: Self.iconSize, height: Self.iconSize)
            .background(.paeoniaSurfaceSecondary, in: Circle())
            .accessibilityHidden(true)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaTextTertiary)
            .accessibilityHidden(true)
    }

    /// As tall as a locked answer row, so the cards under it stay on the first screen.
    private var promptRow: some View {
        PaeoniaCard(padding: PaeoniaSpacing.space12) {
            Button { isDetailPresented = true } label: {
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
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityIdentifier("home.visit.prompt")
            .narrowsToHomeTiles(.trailing)
        }
        .transition(.opacity)
    }
}

extension View {
    /// Redraw on calendar changes and as soon as the first of the two positions expires,
    /// even when neither phone has moved and no new map state arrives.
    func visitClock(_ now: Binding<Date>, nearbyUntil: Date?) -> some View {
        onCalendarDayChange { now.wrappedValue = Date() }
            .task(id: nearbyUntil) {
                guard let nearbyUntil else { return }
                let delay = nearbyUntil.timeIntervalSinceNow
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { return }
                now.wrappedValue = Date()
            }
    }
}
