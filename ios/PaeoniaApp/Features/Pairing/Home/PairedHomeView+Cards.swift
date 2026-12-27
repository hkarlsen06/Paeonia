import SwiftUI

/// The cards `body` lays out.
extension PairedHomeView {
    /// The notices above the cards: access ending (`AccessNotice`), and a broken
    /// streak's free save day. Each stays away once this person swipes it away.
    @ViewBuilder
    var notices: some View {
        accessNoticeCard
        streakSaveCard
    }

    @ViewBuilder
    var accessNoticeCard: some View {
        if let accessNotice = shownAccessNotice {
            HomeAccessNoticeCard(notice: accessNotice)
                .homeCardSwipesAway(.commonClose) { dismissedAccessNoticeID = accessNotice.id }
                .transition(.opacity)
        }
    }

    @ViewBuilder
    var streakSaveCard: some View {
        if let saveDeadline = shownStreakSaveDeadline {
            HomeStreakSaveCard(streak: dailyChallengeStreak, onTap: onTapStreak)
                .homeCardSwipesAway(.commonClose) {
                    dismissedStreakSaveDeadline = saveDeadline.timeIntervalSince1970
                }
                .transition(.opacity)
        }
    }

    var shownAccessNotice: AccessNotice? {
        accessNotice.flatMap { $0.id == dismissedAccessNoticeID ? nil : $0 }
    }

    /// The end of the save day whose card shows, or nil when there is none or this person closed it.
    var shownStreakSaveDeadline: Date? {
        guard dailyChallengeStreak.isSavable, let deadline = dailyChallengeStreak.saveDeadline,
              deadline.timeIntervalSince1970 != dismissedStreakSaveDeadline else { return nil }
        return deadline
    }

    @ViewBuilder
    var unreadChatsCard: some View {
        if !unreadChats.isEmpty {
            HomeUnreadChatsCard(
                chats: unreadChats,
                partnerName: partnerName,
                partnerProfilePhotoAssetID: partnerProfilePhotoAssetID,
                onOpenChat: onOpenChat
            )
            .transition(.opacity)
        }
    }

    /// A letter that waits is for this person to open, so it sits with the cards on the first screen.
    @ViewBuilder
    var waitingMailCard: some View {
        if let mail, !mail.waiting.isEmpty {
            HomeMailCard(mail: mail, partnerName: partnerName)
        }
    }

    /// A letter not given yet has its own card the day the partner joins and the day after. Then it
    /// is a row in the Mail card further down, unless a letter waits there.
    var waitingLetterPlace: HomeWaitingLetterPlace? {
        guard let waitingLetter else { return nil }
        if waitingLetter.isNotSent { return .notSent }
        guard waitingLetter.coupleToGive != nil else { return nil }
        return !waitingLetter.isPartnerNew && mail?.waiting.isEmpty == true ? .mailCard : .card
    }

    var showsWaitingLetter: Bool { waitingLetterPlace == .card || waitingLetterPlace == .notSent }

    @ViewBuilder
    var waitingLetterCard: some View {
        if let waitingLetter, showsWaitingLetter {
            HomeWaitingLetterCard(
                letter: waitingLetter, partnerName: partnerName,
                newcomer: waitingLetter.greetsPartner ? partner?.sharedName : nil,
                sent: mail?.snapshot.sent.letters ?? []
            )
        }
    }

    /// The couple's planned calls, when they have any.
    @ViewBuilder
    var callPlanRow: some View {
        if callPlans.reading?.plans.isEmpty == false {
            HomeCallPlanRow(model: callPlans, partnerName: partnerName)
        }
    }

    /// The row that offers to write a letter, or to finish one. Nothing waits for the person
    /// here, so it goes under the tiles, where it takes no height from the map.
    @ViewBuilder
    var writeMailRow: some View {
        if let mail, mail.waiting.isEmpty {
            HomeMailCard(
                mail: mail, partnerName: partnerName,
                letterToGive: waitingLetterPlace == .mailCard ? waitingLetter : nil, isOver: isOver
            )
        }
    }

    /// The recap on the anniversary itself, among the first cards, since the day calls for it.
    @ViewBuilder
    var anniversaryRecapCard: some View {
        if let recap, let shown = recap.homeRecap, recap.isAnniversaryToday(shown) {
            recapCard(shown, isAnniversaryToday: true)
        }
    }

    /// The recap on the days after, below the tiles, so it never takes room from the map.
    @ViewBuilder
    var laterRecapCard: some View {
        if let recap, let shown = recap.homeRecap, !recap.isAnniversaryToday(shown) {
            recapCard(shown, isAnniversaryToday: false)
        }
    }

    private func recapCard(_ shown: AnniversaryRecap, isAnniversaryToday: Bool) -> some View {
        HomeRecapCard(recap: shown, isAnniversaryToday: isAnniversaryToday) {
            recap?.presented = shown
        }
        .transition(.opacity)
    }

    /// Let a swipe finish before removing the card. The presence chip
    /// still uses the current status while the scroll view slows down.
    var homeGame: (any GameHubModel)? {
        if let scrollingGame { return games?.game(scrollingGame) }
        return games?.partnerGame
    }

    /// Only the game the partner opened last. Whose turn it is belongs on the Games tab.
    @ViewBuilder
    var partnerGameCard: some View {
        if let card = partnerGameView, let kind = homeGame?.kind {
            card
                .id(kind)
                .transition(.opacity)
        }
    }

    var partnerGameView: AnyView? {
        guard let games, let game = homeGame else { return nil }
        return game.card(games.cardContext(for: game.kind, isOnHub: false), open: onOpenGame)
    }

    var mapCard: some View {
        CoupleMapCard(
            currentName: currentName,
            currentProfilePhotoAssetID: currentProfilePhotoAssetID,
            partnerName: partnerName,
            partnerProfilePhotoAssetID: partnerProfilePhotoAssetID,
            state: locationMapState,
            onPromptCurrentLocation: onPromptCurrentLocation,
            onPauseSharing: onPauseLocationSharing,
            hearts: hearts,
            locationAsk: locationAskOffer,
            onAskForLocation: askForLocation
        )
    }

    /// An old question, drawing or memory, below the map.
    @ViewBuilder
    var lookBackCard: some View {
        if let lookBack, let item = lookBack.item {
            HomeLookBackCard(
                item: item,
                currentUserID: currentUserID,
                partnerName: partnerName,
                thumbnailLoader: lookBack.thumbnailLoader,
                onOpen: { onOpenLookBack(item) }
            )
            .transition(.opacity)
        }
    }

    var visitCardState: HomeVisitCardState? {
        visits?.homeCard(at: visitNow, nearbyUntil: nearbyVisitExpiry)
    }

    /// The visit or planning question, in its usual place above the tiles.
    @ViewBuilder
    var visitCard: some View {
        if let visits, let visitCardState {
            HomeVisitCard(visits: visits, card: visitCardState, now: visitNow, isBelow: false, goodbye: goodbyeRow)
        }
    }

    /// The visit question or countdown, after the person swiped it to the bottom.
    @ViewBuilder
    var movedVisitCard: some View {
        if let visits, let visitCardState {
            HomeVisitCard(visits: visits, card: visitCardState, now: visitNow, isBelow: true, goodbye: goodbyeRow)
        }
    }

    private var isNearby: Bool { nearbyVisitExpiry.map { visitNow < $0 } ?? false }

    /// No visit holds today, and the two phones are not near each other.
    var isApart: Bool {
        guard let visits, visits.hasLoaded, !isNearby else { return false }
        return visits.state.stay(on: LockScreenCalendarDate(containing: visitNow, in: .current)) == nil
    }

    private func isOver(_ goodbye: LetterGoodbye) -> Bool {
        guard let visits, visits.hasLoaded else { return false }
        let today = LockScreenCalendarDate(containing: visitNow, in: .current)
        return visits.state.isOver(goodbye, isNearby: isNearby, today: today)
    }

    /// What the visit card says about a hidden letter.
    var goodbyeLine: HomeGoodbyeLine? {
        guard let visits, visits.hasLoaded, let mail else { return nil }
        return HomeGoodbyeLine(
            visits: visits.state, isNearby: isNearby, notes: visits.goodbyeNotes, letter: mail.letter(id:),
            now: visitNow
        )
    }

    private var goodbyeRow: HomeGoodbyeRow? {
        guard let goodbyeLine, let visits, let mail else { return nil }
        return HomeGoodbyeRow(line: goodbyeLine, visits: visits, mail: mail, partnerName: partnerName)
    }

    /// What both visit photo cards ask, for the page's change animation.
    var visitMemoryPrompts: [VisitMemoryPrompt] {
        guard let visits, let memories, let currentUserID else { return [] }
        return [true, false].compactMap { waiting in
            HomeVisitMemoryCard.prompt(
                visits: visits, memories: memories, viewerID: currentUserID, waiting: waiting, at: Date()
            )
        }
    }

    /// Where a memory saved from the visit photo card's form opens.
    func onOpenSavedMemory(_ open: @escaping (UUID) -> Void) -> Self {
        var view = self
        view.openSavedMemory = open
        return view
    }

    /// The partner's photos from a visit, waiting for this person's. Among the first cards.
    var waitingVisitMemoryCard: some View {
        visitMemoryCard(waiting: true)
    }

    var hasWaitingVisitMemory: Bool {
        guard let visits, let memories, let currentUserID else { return false }
        return HomeVisitMemoryCard.prompt(
            visits: visits, memories: memories, viewerID: currentUserID, waiting: true, at: Date()
        ) != nil
    }

    /// The ask for photos from a visit. Under the tiles, where it takes no room from the map.
    var visitMemoryAsk: some View {
        visitMemoryCard(waiting: false)
    }

    @ViewBuilder
    private func visitMemoryCard(waiting: Bool) -> some View {
        if let visits, let memories, let currentUserID {
            HomeVisitMemoryCard(
                visits: visits, memories: memories, viewerID: currentUserID, partnerName: partnerName,
                waiting: waiting, onOpen: { visitMemoryForm = $0 }
            )
        }
    }

    @ViewBuilder
    func firstStepsCard(inMapColumn: Bool) -> some View {
        if let firstSteps {
            HomeFirstStepsCard(
                steps: firstSteps,
                partnerName: partnerName,
                isCovered: isCovered,
                needsMapColumn: inMapColumn,
                onOpen: onOpenFirstStep,
                onFinished: onCloseFirstSteps
            )
            .homeCardSwipesAway(.homeFirstStepsClose) { onCloseFirstSteps() }
            // The card is tall, so on the map layout it pushes the tiles down instead of
            // taking the map's height.
            .homeMapPushesDown()
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.92)))
            // In front of the cards around it, so they don't hide the petals of its finish moment.
            .zIndex(1)
        }
    }

    var offersPartnerName: Bool {
        onNamePartnerInNotifications != nil && !partnerNameOfferAnswered
    }

    @ViewBuilder
    var partnerNameCard: some View {
        if offersPartnerName, let onNamePartnerInNotifications {
            HomePartnerNameCard(
                partnerName: partnerName,
                onTurnOn: onNamePartnerInNotifications,
                onNotNow: { partnerNameOfferAnswered = true }
            )
            .homeCardSwipesAway(.commonClose) { partnerNameOfferAnswered = true }
            .transition(.opacity)
        }
    }

    var dailyPromptCard: some View {
        DailyPromptCard(
            state: dailyChallengeCardState,
            partnerName: partnerName,
            partnerPhotoAssetID: partnerProfilePhotoAssetID,
            ownName: currentName,
            ownPhotoAssetID: currentProfilePhotoAssetID,
            prefersPartnerAnswersWhenComplete: true,
            zoomNamespace: zoomNamespace,
            onAnswer: onOpenDailyChallenge,
            onOpenPartnerQuestion: onOpenPartnerQuestion
        )
        .zoomSource(DailyFlowZoom.us, in: zoomNamespace, glow: DailyPromptCard.glow)
    }

    var currentName: String {
        currentDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationYouName)
    }

    var partnerDisplayName: String? { partner?.display }

    var partnerName: String {
        partnerDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationPartnerName)
    }
}
