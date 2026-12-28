import SwiftUI

struct PairedHomeView: View {
    var currentUserID: UUID?
    var coupleID: UUID?
    let currentDisplayName: String?
    var currentProfilePhotoAssetID: UUID?
    /// Us shows `partnerDisplayName`. Only the letter's card says the name their phone shared.
    let partner: PartnerName?
    var partnerProfilePhotoAssetID: UUID?
    /// Shown above the cards before access ends (`AccessNotice`). Nil hides it.
    var accessNotice: AccessNotice?
    /// The day the relationship started (`yyyy-MM-dd`), driving the milestone countdown.
    var relationshipStartedOn: String?
    var milestoneIsSaving: Bool = false
    var milestoneIsLoading: Bool = false
    var onSaveRelationshipStartedOn: (Date) async -> Bool = { _ in false }
    /// The couple's countdowns and birthdays, shown on the milestone tile and its timeline.
    var coupleDates: CoupleDatesViewModel?
    var coupleDateNames = CoupleDateNames()
    var dailyChallengeCardState: DailyChallengeCardState = DailyChallengeCardState(kind: .loading)
    var dailyChallengeStreak: StreakPillState = .hidden
    var zoomNamespace: Namespace.ID?
    let locationMapState: CoupleMapState
    /// Whether OpenFreeMap can draw the map header. While it can't, a wide iPad's map is Apple Maps,
    /// and the phone shows the map card.
    let mapTiles: HomeMapTileStatus
    var onPromptCurrentLocation: () -> Void = {}
    var onPauseLocationSharing: ((Date) -> Void)?
    var unreadChats: [UnreadChatRow] = []
    var onOpenChat: (UUID) -> Void = { _ in }
    /// Shows a game's card while the partner has the game open, so an invite is one tap away.
    var games: GamesViewModel?
    /// Sends and receives the hearts on the map card.
    var hearts: HeartsViewModel?
    var onOpenGame: (GamesDestination) -> Void = { _ in }
    var onTapStreak: (() -> Void)?
    /// Opens "Just us" from the button in the header.
    var onOpenJustUs: () -> Void = {}
    var onOpenDailyChallenge: () -> Void = {}
    /// Opens the answer flow of an earlier question shown as a locked row on the daily card.
    var onOpenPartnerQuestion: (UUID) -> Void = { _ in }
    /// "Things to try together" after the first day. Nil hides the card.
    var firstSteps: HomeFirstSteps?
    var onOpenFirstStep: (HomeFirstStep) -> Void = { _ in }
    var onCloseFirstSteps: () -> Void = {}
    /// Turns on the partner's name in notifications. Nil hides the card that offers it.
    var onNamePartnerInNotifications: (() async -> Void)?
    var onOpenWidgetDrawing: () -> Void = {}
    /// The old question, drawing or memory shown under the daily card. Hidden when there is none.
    var lookBack: LookBackViewModel?
    var onOpenLookBack: (LookBackItem) -> Void = { _ in }
    /// The partners' avatars at the top, with their stories. Nil hides the row.
    var stories: StoriesViewModel?
    var storyPeople: StoryPeople?
    /// The couple's letters. Nil hides the Mail card.
    var mail: MailViewModel?
    /// The couple's memories, for the card that asks for photos after a visit. Nil hides it.
    var memories: MemoriesViewModel?
    /// Opens a memory the visit photo card's form saved, once the form is gone.
    var openSavedMemory: (UUID) -> Void = { _ in }
    var onRefresh: () async -> Void = {}
    /// The access notice this person closed (`AccessNotice.id`). A new notice shows again.
    @AppStorage("home.accessNotice.dismissed") var dismissedAccessNoticeID = ""
    /// The save day whose card this person closed, by its `saveDeadline`. A later broken
    /// streak has a new deadline, so its card shows again.
    @AppStorage("home.streakSave.dismissed") var dismissedStreakSaveDeadline: Double = 0
    /// The kind of location notice this person said "Not now" to. It shows again once the
    /// reason for having no map changes.
    @AppStorage("home.locationNotice.dismissed") private var dismissedMapNotice = ""
    /// This person turned the partner's name in notifications on once, or closed the card.
    @AppStorage(PartnerNameNotifications.offerAnsweredKey) var partnerNameOfferAnswered = false
    /// The next visit and the couple's list (`HomeVisitCard`). Nil hides the card.
    @Environment(VisitsViewModel.self) var visits: VisitsViewModel?
    @Environment(\.nearbyVisitExpiry) var nearbyVisitExpiry
    @Environment(RecapViewModel.self) var recap: RecapViewModel?
    /// The letter this person wrote before their partner joined, until it is given.
    @Environment(WaitingLetterModel.self) var waitingLetter: WaitingLetterModel?
    @Environment(\.callBubbleSource) var callOverlay
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.homeIsCovered) private var tabsCoverHome
    @Environment(\.launchContentRevealed) private var launchContentRevealed
    @Environment(\.deferredGift) private var deferredGift
    /// A sheet belongs to its presenting layout, even if the window changes size underneath it.
    @State private var headerUnderSheet: Bool?
    var isCovered: Bool { headerUnderSheet != nil }
    /// Keep the reader's layout and card order through tracking, scrolling and deceleration.
    @State private var reading: HomeReadingPosition?
    @State private var mapIsVisible = true
    @State var barRoom = PaeoniaBarRoom.allButtons
    @State var scrollingGame: GameKind?
    @State var gameHeight: CGFloat = 0
    @State private var gameScroll: CGFloat = 0
    @State var visitMemoryForm: VisitMemoryForm?
    /// The time the visit card is worked out for (`visitClock`).
    @State var visitNow = Date()
    /// The couple's planned calls, for `callPlanRow`.
    @State var callPlans = CallPlansModel()
    @Environment(\.callPlansGateway) private var callPlansGateway
    @State private var locationAsk = LocationAskModel()
    @Environment(\.locationAskGateway) private var locationAskGateway
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter: PaeoniaBannerCenter?

    private static let alertTypesSeenOnHome: Set<String> = [
        "widget_updated", "streak_reminder", "streak_save", "story_posted", "date_reminder", "partner_joined",
        "letter_arrived", "relationship_restore",
        // From a partner on 1.0.2 or earlier. No screen shows the photo, so Home clears its alert.
        "widget_photo_updated",
    ]

    var body: some View {
        ScrollViewReader { proxy in
            PaeoniaWindowLayout { wide in homeContent(wide: wide) }
                .environment(\.homeScrollProxy, proxy)
                .environment(\.homeIsCovered, tabsCoverHome || isCovered || visitMemoryForm != nil)
                .modifier(VisitMemoryFormSheet(
                    form: $visitMemoryForm, memories: memories, viewerID: currentUserID, onSaved: openSavedMemory
                ))
        }
        .onAppear { visitNow = Date() }
        .visitClock($visitNow, nearbyUntil: nearbyVisitExpiry, goodbyeUntil: goodbyeLine?.ends())
        .followsHiddenLetters(visits: visits, mail: mail, isApart: isApart)
        .heartsLifecycle(hearts, ownerUserID: currentUserID, partnerName: partnerName)
        .lookBackRefresh(lookBack, userID: currentUserID, coupleID: coupleID)
        // Home shows the couple's current drawing, the streak, the story ring and the next
        // date, so seeing it means the user has noticed a new drawing, a check-in reminder,
        // a story or a date reminder.
        .task {
            await DeliveredNotifications.clear(types: Self.alertTypesSeenOnHome)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await DeliveredNotifications.clear(types: Self.alertTypesSeenOnHome)
                }
                Task { await mapTiles.checkOnReturn() }
            }
        }
        .task { await callPlans.run(callPlansGateway) }
        .task(id: LocationAskFollow(coupleID: coupleID, isNeeded: partnerIsNotSharing)) {
            guard partnerIsNotSharing else { return }
            await locationAsk.run(locationAskGateway, coupleID: coupleID)
        }
        .task(id: mapTiles.tiles) {
            await mapTiles.watch()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Let the scroll view reach the bottom edge so the tab bar's automatic
        // content inset applies and cards scroll behind the floating glass bar,
        // instead of a flat background panel filling the space above it. The light
        // stays put while the cards scroll over it, so a pull to refresh never
        // reveals a plain strip above it.
        .paeoniaTabBackdrop()
        // In compact width Home draws its own header and leaves the navigation bar empty. A bar
        // takes every tap in its band, so the note bubbles that rise into that space couldn't
        // be tapped. In regular width the tab bar sits at the top, in the bar's row, so the bar
        // stays there with the streak beside the tabs.
        .emptyNavigationBar(drawsOwnHeader)
    }
}

extension PairedHomeView {
    /// Keep a single interactive layout. If the tile service fails or recovers while
    /// reading, switch only after returning to the top, without a delayed second tree.
    private func homeContent(wide: Bool) -> some View {
        let compactHeader = reading?.usesMapHeader ?? mapTiles.showsMapHeader(for: locationMapState)
        let usesMapHeader = headerUnderSheet ?? (drawsOwnHeader ? compactHeader : wide)
        return ZStack {
            if usesMapHeader {
                mapHeaderContent
            } else {
                classicContent
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: usesMapHeader)
        // Rotating across the column breakpoint replaces the scroll view.
        // Give the new one the same place on the page, before it appears.
        .defaultScrollAnchor(reading?.anchor, for: .initialOffset)
        .defaultScrollAnchor(reading?.anchor, for: .sizeChanges)
        .onPreferenceChange(HomeIsCoveredKey.self) { covered in
            headerUnderSheet = covered ? usesMapHeader : nil
        }
        .onScrollPhaseChange { previous, phase, context in
            if previous == .idle {
                scrollingGame = games?.partnerGame?.kind
                if scrollingGame != nil { gameScroll = 0 }
            }
            if phase == .idle { releaseGame(context.geometry, usesMapHeader: usesMapHeader) }
            let anchor = context.geometry.readingAnchor
            if phase == .idle, anchor == nil {
                reading = nil
                return
            }
            if reading == nil {
                reading = HomeReadingPosition(usesMapHeader: usesMapHeader, popUps: shownPopUps)
            }
            if phase == .idle { reading?.anchor = anchor }
        }
        .onBarRoomChange { barRoom = $0 }
        .toolbar {
            if !drawsOwnHeader {
                barItems
            }
        }
    }

    /// If the map still peeks out above the game, let it glide with the cards.
    /// Once out of view it can replace the game behind its last visible button.
    private func releaseGame(_ geometry: ScrollGeometry, usesMapHeader: Bool) {
        guard scrollingGame != nil else { return }
        scrollingGame = nil
        guard usesMapHeader, !mapIsVisible || mapCardsColumnWidth != nil, gameHeight > 0 else { return }
        let offset = geometry.contentOffset.y + geometry.contentInsets.top
        let height = gameHeight + PaeoniaSpacing.space16
        let isOversized = height > geometry.containerSize.height
        gameScroll = offset >= height || isOversized ? min(height, max(0, offset)) : 0
    }

    private var partnerIsNotSharing: Bool { locationMapState == .partnerUnknown(.notSharing) }

    var locationAskOffer: LocationAskModel.Offer? { partnerIsNotSharing ? locationAsk.offer : nil }

    func askForLocation() {
        Task {
            do {
                try await locationAsk.ask(locationAskGateway)
            } catch {
                bannerCenter?.showLocationAskFailure(error)
            }
        }
    }

    private var mapHeaderContent: some View {
        let cards = cardLayout
        let lead = cards.popUps.lead
        let gameLeft = reading?.popUps.first == .partnerGame && lead == nil && gameScroll > 0
        // When the card is taller than the screen, returning to the top
        // may take up only part of its height. Close the rest from there.
        let remaining = gameLeft ? max(0, gameHeight + PaeoniaSpacing.space16 - gameScroll) : 0
        return HomeMapLayout(
            mapState: locationMapState,
            partnerName: partnerName,
            stories: stories,
            storyPeople: storyPeople,
            hearts: hearts,
            mapTiles: mapTiles,
            onPromptCurrentLocation: onPromptCurrentLocation,
            onRefresh: onRefresh,
            cardsColumnWidth: mapCardsColumnWidth,
            gameLeft: gameLeft,
            cardsInset: lead?.leadsDailyQuestion == true ? 0 : HomeMapMetrics.questionInset,
            dismissedNotice: $dismissedMapNotice,
            locationAsk: locationAskOffer,
            onAskForLocation: askForLocation,
            mapIsVisible: $mapIsVisible
        ) { place in
            mapBarRow(place)
        } sheet: {
            // One pop-up card at most above the tiles, so the map keeps its height.
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                leadPopUp(lead, beforeQuestion: true)
                // When a game leaves, the question travels up the page.
                // Keep the new card below it throughout that movement.
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                    dailyPromptCard
                        .padding(.top, remaining)
                        .fixedSize(horizontal: false, vertical: true)
                        // While the two are together, the page leaves room under it (`HomeMapPageLayout`).
                        .frame(maxHeight: .infinity, alignment: .top)
                    leadPopUp(lead, beforeQuestion: false)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .geometryGroup()
            }
        } tiles: {
            // A planned call goes above the tiles, because it is the one thing here with a time.
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                callPlanRow
                milestoneAndWidget
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Room above the tab bar for the map's credit line, so it never sits on the tiles.
            // Beside the map, the line sits under the open map instead.
            .padding(.bottom, drawsOwnHeader ? PaeoniaSpacing.space32 : 0)
        } footer: {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                laterPopUps(cards.popUps.later)
                visitMemoryAsk
                laterRecapCard
                writeMailRow
                lookBackCard
                movedVisitCard
            }
        }
        // A game that disappears above the reader fades at its old position.
        // Moving the rest of the page as well would move the question twice.
        .environment(\.homeGameScroll, gameScroll)
        .onChange(of: lead) {
            if lead == .partnerGame { gameScroll = 0 }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top <= 1
        } action: { _, atTop in
            if atTop && gameLeft {
                withAnimation(cardAnimation) { reading = nil }
            }
        }
        .transaction(value: lead) { if gameLeft { $0.animation = nil } }
        .animation(cardAnimation, value: cards)
    }

    private var classicContent: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: PaeoniaSpacing.space16) {
                    // Match the map's center and top edge. A tab bar down
                    // the side leaves unequal card margins and no top inset.
                    homeHeader
                        .padding(.top, drawsOwnHeader ? max(0, PaeoniaSpacing.space8 - proxy.safeAreaInsets.top) : 0)
                    classicCards
                }
                .paeoniaReadableWidth()
            }
            .scrollIndicators(.hidden)
            .refreshable { await onRefresh() }
        }
    }

    private var classicCards: some View {
        // The spacing matches the gap inside the milestone/drawing tile row so the cards
        // read as one grid. The partner's game leads while they are in it, because it
        // is the one card that can't wait. Then today's questions, and the tiles
        // sit above the map, so a milestone day's celebration plays on screen.
        // The header with the partners' story avatars sits above every card.
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            notices
            VStack(spacing: PaeoniaSpacing.space16) {
                partnerGameCard
                dailyPromptCard
                    // It has no card, so it stands a little further from the cards around it, as in Chats.
                    .padding(.vertical, drawsOwnHeader ? 0 : PaeoniaSpacing.space12)
                    .environment(\.dailyPromptRoom, classicQuestionRoom)
                unreadChatsCard
                callPlanRow
                anniversaryRecapCard
                waitingMailCard
                waitingLetterCard
                firstStepsCard(inMapColumn: false)
                partnerNameCard
                visitCard
                waitingVisitMemoryCard
                milestoneAndWidget
                mapCard
                visitMemoryAsk
                laterRecapCard
                writeMailRow
                lookBackCard
                movedVisitCard
            }
        }
        .frame(maxWidth: .infinity)
        .homeCardInset()
        .contentMargins(for: .container, edges: .horizontal)
        // The header starts right under the status bar, where a navigation bar would
        // put the streak and the buttons.
        .padding(.bottom, PaeoniaSpacing.space16)
        .animation(cardAnimation, value: cardLayout)
    }

    private var cardAnimation: Animation? {
        reduceMotion || !launchContentRevealed ? nil : PaeoniaMotion.homeLayoutChange
    }

    private var cardLayout: HomeCardLayout {
        HomeCardLayout(
            popUps: HomePopUpOrder(shownPopUps, whileReading: reading?.popUps),
            unreadChats: unreadChats,
            mapNotice: HomeMapNotice.id(for: locationMapState),
            dismissedMapNotice: dismissedMapNotice,
            locationAsk: locationAskOffer,
            hasDeferredGift: deferredGift != nil,
            accessNotice: shownAccessNotice,
            streakSaveDeadline: shownStreakSaveDeadline,
            partnerGame: homeGame?.kind,
            lookBack: lookBack?.item,
            firstSteps: firstSteps,
            waitingLetter: waitingLetterPlace,
            dailyCard: dailyChallengeCardState,
            milestoneIsLoading: milestoneIsLoading,
            relationshipStartedOn: relationshipStartedOn,
            visitCard: visitCardState,
            goodbyeLine: goodbyeLine,
            waitingLetters: mail?.waiting.count,
            visitMemoryCard: visitMemoryPrompts,
            callPlans: callPlans.reading,
            recap: recap?.homeRecap
        )
    }
}

private struct LocationAskFollow: Equatable {
    let coupleID: UUID?
    let isNeeded: Bool
}

private struct HomeReadingPosition {
    let usesMapHeader: Bool
    let popUps: [HomePopUpCard]
    var anchor: UnitPoint?
}

/// A second unread row, a locked question or another planned call can change
/// the height of a card even when the same set of cards is on screen.
private struct HomeCardLayout: Equatable {
    let popUps: HomePopUpOrder
    let unreadChats: [UnreadChatRow]
    let mapNotice: String
    /// "Not now" on the location notice closes it, and the cards move up into its place.
    let dismissedMapNotice: String
    let locationAsk: LocationAskModel.Offer?
    let hasDeferredGift: Bool
    var accessNotice: AccessNotice?
    let streakSaveDeadline: Date?
    let partnerGame: GameKind?
    let lookBack: LookBackItem?
    let firstSteps: HomeFirstSteps?
    let waitingLetter: HomeWaitingLetterPlace?
    /// The daily card is tall until today's question is answered, then a short row.
    let dailyCard: DailyChallengeCardState
    var milestoneIsLoading: Bool = false
    var relationshipStartedOn: String?
    /// The visit card shows nothing until the cache is read, then a short question or a tall
    /// countdown. Either moves to the bottom when the person swipes it away.
    let visitCard: HomeVisitCardState?
    /// The row about a hidden letter on that card.
    let goodbyeLine: HomeGoodbyeLine?
    /// Nil until the mail is read. Then the letters that wait, or the row that offers to write one.
    let waitingLetters: Int?
    let visitMemoryCard: [VisitMemoryPrompt]
    /// Planned calls come only from the server, so the row always arrives after the page shows.
    let callPlans: CallPlansReading?
    let recap: AnniversaryRecap?
}

#Preview {
    NavigationStack {
        PairedHomeView(
            currentDisplayName: "Hjalmar",
            partner: PartnerName(accountName: "Oda", nickname: nil),
            relationshipStartedOn: "2026-01-08",
            locationMapState: .partnerUnknown(.notSharing),
            mapTiles: HomeMapTileStatus()
        )
    }
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
