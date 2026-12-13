import SwiftUI

/// The Us tab card about the next time the partners meet. While they are together it says until
/// when, or that they are together today when only their phones showed it, and that the streak
/// rests on the days it does. With a visit planned it counts the days and names the place and
/// dates. Without one it asks when they meet next. The person can swipe the countdown under the
/// other cards until the visit starts, and the question for 30 days. Each is a short row that
/// opens the visit screen with the shared list.
///
/// Home works out `card` (`visitClock`), so the page's change animation covers the card appearing.
struct HomeVisitCard: View {
    let visits: VisitsViewModel
    let card: HomeVisitCardState
    /// The time `card` was worked out for.
    let now: Date
    let streak: StreakPillState
    /// The card under the other cards, which shows only the question the person moved there.
    let isBelow: Bool

    private static let iconSize: CGFloat = 32

    @State private var isDetailPresented = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            .sheet(isPresented: $isDetailPresented) {
                VisitDetailView(visits: visits, isTogetherToday: card == .together(until: nil, place: nil))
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
                    visitCard(
                        headline: until.map { Visit.togetherUntilTitle($0) }
                            ?? String(localized: .homeVisitTogetherToday),
                        details: [
                            place?.nameAndCity,
                            streak.resolved(at: now).restsWhileTogether
                                ? String(localized: .streakTogetherResting) : nil,
                        ]
                    )
                }
            }
        }
    }

    private func countdown(_ visit: Visit) -> some View {
        let phase = visit.phase(on: LockScreenCalendarDate(containing: now, in: .current))
        let daysToGo: Int? = if case let .upcoming(days) = phase { days } else { nil }
        return cardButton {
            visitCard(
                headline: phase.headline ?? "",
                count: daysToGo,
                details: [visit.place?.nameAndCity, visit.dateRangeText()]
            )
        }
    }

    private func cardButton(@ViewBuilder _ card: () -> some View) -> some View {
        Button { isDetailPresented = true } label: { card() }
            .buttonStyle(.paeoniaPressableCard)
            .accessibilityIdentifier("home.visit.card")
            .transition(.opacity)
    }

    /// The headline with one line under it, two lines in all, so the tiles under it stay on the
    /// first screen. A `count` in the headline rolls when it changes, at midnight or after an edit.
    private func visitCard(headline: String, count: Int? = nil, details: [String?]) -> some View {
        let detail = details.compactMap(\.self).joined(separator: " · ")
        return PaeoniaCard(padding: PaeoniaSpacing.space12) {
            HStack(spacing: PaeoniaSpacing.space12) {
                icon
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    Text(headline)
                        .font(PaeoniaTypography.title)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .paeoniaRollingNumber(Double(count ?? 0))
                        .animation(reduceMotion ? nil : PaeoniaMotion.countRoll, value: count)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(.paeoniaTextSecondary)
                            .monospacedDigit()
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                            .multilineTextAlignment(.leading)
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
    /// Keeps `now` on the time the visit card is worked out for. It moves on at midnight, so
    /// the count moves on and a hidden question comes back while the app stays open, and when
    /// the streak starts or stops resting.
    func visitClock(_ now: Binding<Date>, streak: StreakPillState) -> some View {
        onCalendarDayChange { now.wrappedValue = Date() }
            .task(id: streak.changeDates) {
                for date in streak.changeDates where date > Date() {
                    try? await Task.sleep(for: .seconds(date.timeIntervalSinceNow))
                    guard !Task.isCancelled else { return }
                    now.wrappedValue = Date()
                }
            }
    }
}
