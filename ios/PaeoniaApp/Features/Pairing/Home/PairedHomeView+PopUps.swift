import SwiftUI

/// The cards that come and go above the tiles, most urgent first. On the map layout only the
/// first one with something to show sits above the tiles. The rest go under them, so the map
/// keeps its height however many there are.
enum HomePopUpCard: CaseIterable, Hashable {
    case accessNotice
    case streakSave
    case partnerGame
    case unreadChats
    case anniversaryRecap
    case waitingMail
    case waitingLetter
    case firstSteps
    case partnerName
    case visit
    case waitingVisitMemory

    /// The notices and the partner's game come before today's question, the rest after it.
    var leadsDailyQuestion: Bool {
        switch self {
        case .accessNotice, .streakSave, .partnerGame: true
        default: false
        }
    }
}

/// Keep the cards below the tiles there while someone reads. If the lead goes
/// away, wait for the top of the page before promoting another card.
struct HomePopUpOrder: Equatable {
    let lead: HomePopUpCard?
    let later: [HomePopUpCard]

    init(_ live: [HomePopUpCard], whileReading original: [HomePopUpCard]?) {
        if let original {
            lead = original.first.flatMap { live.contains($0) ? $0 : nil }
            later = original.dropFirst().filter(live.contains) + live.filter { !original.contains($0) }
        } else {
            lead = live.first
            later = Array(live.dropFirst())
        }
    }
}

extension PairedHomeView {
    /// The pop-up cards with something to show, most urgent first.
    var shownPopUps: [HomePopUpCard] {
        HomePopUpCard.allCases.filter(isShown)
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func isShown(_ card: HomePopUpCard) -> Bool {
        switch card {
        case .accessNotice:
            shownAccessNotice != nil
        case .streakSave:
            shownStreakSaveDeadline != nil
        case .partnerGame:
            partnerGameView != nil
        case .unreadChats:
            !unreadChats.isEmpty
        case .anniversaryRecap:
            recap.flatMap { recap in recap.homeRecap.map(recap.isAnniversaryToday) } ?? false
        case .waitingMail:
            !(mail?.waiting.isEmpty ?? true)
        case .waitingLetter:
            showsWaitingLetter
        case .firstSteps:
            firstSteps != nil
        case .partnerName:
            offersPartnerName
        case .visit:
            switch visitCardState {
            case .prompt, .visit, .together, .togetherToday: true
            case .hidden, .movedPrompt, .movedVisit, nil: false
            }
        case .waitingVisitMemory:
            hasWaitingVisitMemory
        }
    }

    /// The first pop-up card, on the side of today's question it belongs on.
    @ViewBuilder
    func leadPopUp(_ lead: HomePopUpCard?, beforeQuestion: Bool) -> some View {
        if let lead, lead.leadsDailyQuestion == beforeQuestion {
            // A new lead is a new view, so the old one leaves and the new one arrives with
            // the transition instead of one view swapping its content.
            popUpSlot(lead, transition: lead == .partnerGame && !reduceMotion ? .leadingGame : .homePopUpSlot)
                .id(lead)
        } else if !beforeQuestion, lead == nil, let visits, !visits.hasLoaded {
            // Measure the usual row while reading the cache so its arrival
            // doesn't push the question and the portraits up the screen.
            HomeVisitCard(visits: visits, card: .prompt, now: visitNow, isBelow: false)
                .hidden()
        }
    }

    /// The pop-up cards under the tiles.
    func laterPopUps(_ popUps: [HomePopUpCard]) -> some View {
        ForEach(popUps, id: \.self) { popUpSlot($0) }
    }

    /// The card in one view of its own. A card is a conditional view, and on one of those
    /// the transition would reach the views inside it, whose own fade then wins.
    private func popUpSlot(_ card: HomePopUpCard, transition: AnyTransition = .homePopUpSlot) -> some View {
        VStack(spacing: 0) {
            popUpCard(card)
        }
        .transition(transition)
    }

    @ViewBuilder
    // swiftlint:disable:next cyclomatic_complexity
    private func popUpCard(_ card: HomePopUpCard) -> some View {
        switch card {
        case .accessNotice: accessNoticeCard
        case .streakSave: streakSaveCard
        case .partnerGame:
            partnerGameCard
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { gameHeight = $0 }
        case .unreadChats: unreadChatsCard
        case .anniversaryRecap: anniversaryRecapCard
        case .waitingMail: waitingMailCard
        case .waitingLetter: waitingLetterCard
        case .firstSteps: firstStepsCard(inMapColumn: mapCardsColumnWidth != nil)
        case .partnerName: partnerNameCard
        case .visit: visitCard
        case .waitingVisitMemory: waitingVisitMemoryCard
        }
    }
}

extension AnyTransition {
    /// Undo the scroll adjustment for the outgoing card alone. Its bottom
    /// edge stays just above the envelope as the map appears behind it.
    fileprivate static let leadingGame = AnyTransition.asymmetric(
        insertion: .homePopUpSlot,
        removal: .modifier(active: DepartingGame(removed: true), identity: DepartingGame(removed: false))
            .combined(with: .opacity)
            .animation(PaeoniaMotion.stateChange)
    )

    /// A pop-up card that takes the lead leaves the footer under the tiles and shows up
    /// above them, in a different stack. Flying it there pulls it across the tiles. It
    /// fades out early in the page's glide, and fades in late, once the cards gliding past
    /// its new place are by.
    fileprivate static let homePopUpSlot = AnyTransition.modifier(
        active: PartialFade(progress: 0, start: 0.7), identity: PartialFade(progress: 1, start: 0.7)
    )
}

extension EnvironmentValues {
    @Entry var homeGameScroll: CGFloat = 0
}

private struct DepartingGame: ViewModifier {
    // The person can scroll after the transition is installed.
    @Environment(\.homeGameScroll) private var scroll
    let removed: Bool

    func body(content: Content) -> some View {
        content
            .offset(y: removed ? -scroll : 0)
            .transaction { $0.animation = nil }
    }
}

/// Fully clear until the animation passes `start`, then fully shown at its end. Going the
/// other way, it is clear once the animation is back to `start`.
private struct PartialFade: ViewModifier, Animatable {
    var progress: Double
    let start: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(max(0, (progress - start) / (1 - start)))
    }
}
