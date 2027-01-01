#if DEBUG
  import SwiftUI

  /// The scenarios outside the individual games, including the Games tab's setup
  /// and hub. Each game's own scenarios are in `DeveloperScenario+<Game>.swift`.
  nonisolated extension DeveloperScenario {
    static let app: [DeveloperScenario] = [
      welcome, signIn, signInInvite, onboardingEmpty, onboardingPrefilled, onboardingUsage,
      relationshipEnded, accountClosed, deletingAccount,
      localFlowFresh, localFlowOnboarding, localFlowPaywall, localFlowRedeemedCode, localFlowPairing,
      localFlowRestoreRequest, localFlowPaired,
      localFlowGameConversation, localFlowGameChatDrawing, localFlowGameChatBoard, localFlowGameChatFinishedRuns,
      localFlowCall, localFlowIncomingCall,
      avatarStoriesNew, avatarStoriesSeen, avatarStoriesEmpty, storyViewerPartner, storyViewerPartnerChat,
      storyViewerOwn, storyViewerOwnReplies, storyViewerOwnUnread,
      chatVoiceReview, chatVoiceReviewEmpty,
      storyComposerPhoto, storyComposerText, storyComposerTextBox, storyComposerDraw, storyComposerCrop,
      mailEmpty, mailMailbox, mailSent, mailComposerTemplates, mailComposerDelivery, mailComposerTogether,
      mailComposerTogetherUnchecked, mailComposerNoVisit, mailComposerVisitTooSoon, mailComposerBirthday,
      mailComposerChange, mailReader, mailReaderSealed, mailReaderSealedSent, mailReaderLocked,
      mailReaderGone, homeMailDraft,
      homeMailWaiting,
      homeLaunchDuringReveal, homeLaunchLocationFirst, homeLaunchCalendarFirst, homeLaunchOverlapping,
      homeAfterRestore, homeLaunchOneByOne, homeLaunchThingsToTry,
      pairingInviteReady, pairingJoin, pairingJoinRefused, pairingJoinPartner, pairingJoinExpired, pairingInviteExpired,
      pairingSafetyWarning, pairingInviteError, pairingJoinRestore, pairingJoinRestoreWaiting, pairingRestoreRequest,
      pairingCelebration, pairingCelebrationSettled, firstDayJoined, firstDayJoinedWidgetInstalled,
      firstDayJoinedDrewFirst, firstDayEnding,
      firstDayEndingQuestionTime,
      paywallTrial, paywallStandard, paywallDrawing, paywallPaired, paywallPairedEnded, paywallPairedPaymentFailed,
      paywallLoading, paywallPrivacy,
      pairedHome, homeLocationAsk, pairedHomeTodayOpens, homeUnreadChats, homeDrawingReacted, homeDrawingToReactTo,
      questions, chatsAttention, chatsAttentionAnswered, chatsQuestionRows, chatsCallCards,
      questionsPartial, questionsRevealed, questionsEmpty, questionsLoading,
      questionsError, questionsHistory, questionsOfflineQueued, questionAnswerFlow, questionAnswerFlowLoading,
      questionPartnerAnswersMeanwhile, questionPartnerWriting, questionPartnerSkips,
      streakHealthy, streakOneDay, streakAtRisk, streakFrozen, streakSaveHome, streakSaveDay, streakSaved, streakBroken,
      streakRestoreExpired, streakRestored, streakPaymentUnused, streakPaymentRefunded, streakPaymentWaits,
      streakPaymentUnanswered,
      memoriesEmpty, memoriesPopulated, memoriesCards, memoryDetail, memoryNotSent, memoryCelebration, memoryLivePhoto,
      mediaViewerPhoto, mediaViewerVideo,
      countdownMissing, countdownUpcoming, countdownToday, countdownEditor, countdownEditorRepeating,
      locationNotSharing, locationCurrentMissing, locationLive, locationStale, homeMapOutage, homeMapOffline,
      homeMapRecovery, homeMapSlowRender, homeMapApart, homeMapPartnerMoves, homeMapSmallMoves, homeMapShareLocation,
      homeMapShareLocationOutage, homeNoMap, homeNoMapUnanswered, homePartnerLeavesGame,
      homePartnerStatus, homePartnerStatusNone, homePartnerBusy, homeOwnBusy,
      widgetDrawing, widgetDrawingColors, widgetHistoryEmpty, widgetHistoryPopulated, widgetHistoryFocused,
      gamesSetup, gamesPartnerPicked, gamesHubYourTurn, gamesHubWaiting, gamesHubReveal, gamesHubPartnerHere,
      gamesHubBoardGames, gamesHubQuiet, liveActivityGame, liveActivityViews,
      notificationPrimer, locationPrimer, contactPrimer, youTab, settings, settingsAppLock, settingsPartnerPays,
      settingsNotificationsDenied, privacySafety, reportAndLeave, licences,
      deepLinkDailyToday, deepLinkDailyReveal, deepLinkWidget, deepLinkStreak, deepLinkSubscription,
    ] + paywallArrival

    // MARK: Launch and authentication

    static let homeLaunchDuringReveal = DeveloperScenario(
      "home-launch-during-reveal", "Home launch, reads during reveal",
      "Cold launch through the real root with Home reads finishing during the reveal", .launchAndAuth
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .duringReveal) }

    static let homeLaunchLocationFirst = DeveloperScenario(
      "home-launch-location-first", "Home launch, location first",
      "Cold launch through the real root with delayed question and calendar reads", .launchAndAuth
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .locationFirst) }

    static let homeLaunchCalendarFirst = DeveloperScenario(
      "home-launch-calendar-first", "Home launch, calendar first",
      "Cold launch through the real root with delayed question and location reads", .launchAndAuth
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .calendarFirst) }

    static let homeLaunchOverlapping = DeveloperScenario(
      "home-launch-overlapping", "Home launch, overlapping reads",
      "The map arrives while the question and calendar are animating", .launchAndAuth
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .overlapping) }

    static let homeLaunchOneByOne = DeveloperScenario(
      "home-launch-one-by-one", "Home launch, one read at a time",
      "Today's answered question, the calendar, the map, a letter, a visit and the drawing arrive 0.8 s apart. "
        + "A planned call arrives 12 s after the Us tab shows, once the map has settled",
      .launchAndAuth
    ) { _ in
      DeveloperLocalFlowHost(seed: .paired, homeLaunch: .oneByOne)
        .environment(\.callPlansGateway, DeveloperCallPlansGateway(
          reading: DeveloperCallPlanFixture.reading(talked: false), delay: .seconds(12)))
    }

    static let homeLaunchThingsToTry = DeveloperScenario(
      "home-launch-things-to-try", "Home launch, things to try still open",
      "The card and the reminder to draw back are there from the first frame. What Robin's phone says fades in 4 s "
        + "after launch, over Robin's story, and Robin's answer from yesterday comes 4 s later",
      .launchAndAuth
    ) { _ in DeveloperLocalFlowHost(seed: .paired, homeLaunch: .thingsToTry, avatarStories: .unseen) }

    static let homeAfterRestore = DeveloperScenario(
      "home-after-restore", "Home after bringing the couple back",
      "Tap Bring it back. The partner's place, the streak and the drawing arrive after Home shows",
      .launchAndAuth
    ) { _ in DeveloperLocalFlowHost(seed: .restoreRequested, homeLaunch: .afterRestore) }

    static let welcome = DeveloperScenario(
      "welcome", "Welcome", "Fresh install before authentication; I'm inviting walks the date and drawing",
      .launchAndAuth
    ) { _ in DeveloperWelcomeScenarioView(entry: .welcome) }
    static let signIn = DeveloperScenario(
      "sign-in", "Sign in · returning", "Visual provider state; use Local flow · fresh install for functional sign-in",
      .launchAndAuth
    ) { _ in DeveloperWelcomeScenarioView(entry: .returning) }
    static let signInInvite = DeveloperScenario(
      "sign-in-invite", "Sign in · invite saved", "Sign-in with a retained partner code", .launchAndAuth
    ) { _ in DeveloperWelcomeScenarioView(entry: .joining) }
    static let onboardingEmpty = DeveloperScenario(
      "onboarding-empty", "Onboarding · empty", "New profile with no display name", .launchAndAuth
    ) { _ in DeveloperOnboardingScenarioView(prefilled: false) }
    static let onboardingPrefilled = DeveloperScenario(
      "onboarding-prefilled", "Onboarding · name filled", "Profile setup with a suggested name", .launchAndAuth
    ) { _ in DeveloperOnboardingScenarioView(prefilled: true) }
    static let onboardingUsage = DeveloperScenario(
      "onboarding-usage", "Usage question", "Share usage statistics or not, asked after pairing",
      .launchAndAuth
    ) { DeveloperSignedInNoticeScenarioView(scenario: $0) }
    static let relationshipEnded = DeveloperScenario(
      "relationship-ended", "Relationship ended", "The partner left; acknowledge to go back to pairing",
      .launchAndAuth
    ) { DeveloperSignedInNoticeScenarioView(scenario: $0) }
    static let accountClosed = DeveloperScenario(
      "account-closed", "Account closed", "Banned account with support, subscription and account actions",
      .launchAndAuth
    ) { DeveloperSignedInNoticeScenarioView(scenario: $0) }
    static let deletingAccount = DeveloperScenario(
      "deleting-account", "Deleting account", "Progress while the account is deleted", .launchAndAuth
    ) { DeveloperSignedInNoticeScenarioView(scenario: $0) }

    // MARK: Interactive local flows

    static let localFlowFresh = localFlow(
      "local-flow-fresh", "Local flow · fresh install",
      "Apple or Google sign-in through the complete local app journey", seed: .fresh
    )
    static let localFlowOnboarding = localFlow(
      "local-flow-onboarding", "Local flow · onboarding",
      "Complete profile setup, purchase access, pair, and continue", seed: .onboarding
    )
    static let localFlowPaywall = localFlow(
      "local-flow-paywall", "Local flow · paywall", "Simulate a purchase, then continue into pairing", seed: .paywall
    )
    static let localFlowRedeemedCode = localFlow(
      "local-flow-redeemed-code", "Local flow · redeemed code",
      "Paeonia opens by itself for someone who redeemed an offer code in the App Store", seed: .redeemedCode
    )
    static let localFlowPairing = localFlow(
      "local-flow-pairing", "Local flow · pairing",
      "Create and share an invite", seed: .pairing
    )
    static let localFlowRestoreRequest = localFlow(
      "local-flow-restore-request", "Local flow · bring it back",
      "A former partner used the invite and asked to bring back what you had", seed: .restoreRequested
    )
    static let localFlowPaired = localFlow(
      "local-flow-paired", "Local flow · paired app",
      "Use the real tabs with local questions, memories, settings, and widget data", seed: .paired
    )

    static let localFlowGameConversation = DeveloperScenario(
      "local-flow-game-conversation", "Local flow · game conversation",
      "Open a finished Mind Meld, write about it, and find the conversation in Chats", .localFlows
    ) { _ in DeveloperLocalFlowHost(seed: .paired, gameConversation: .mindMeldWrite) }

    // MARK: Pairing

    static let pairingInviteReady = pairing(
      "pairing-invite-ready", "Pairing invite · ready", "Shareable local invite without a second account"
    )
    static let pairingJoin = pairing(
      "pairing-join", "Pairing · enter invite", "Six-character invite entry before authentication"
    )
    static let pairingJoinRefused = pairing(
      "pairing-join-refused", "Pairing · invite turned down",
      "Invite entry whose check turns every code down, to see the shake"
    )
    static let pairingJoinPartner = pairing(
      "pairing-join-partner", "Pairing · join partner",
      "Join screen for someone with a partner's code, in place of the paywall"
    )
    static let pairingJoinExpired = pairing(
      "pairing-join-expired", "Pairing · saved code expired",
      "Join screen whose saved partner code turns out to be expired, asking for a new one"
    )
    static let pairingInviteExpired = pairing(
      "pairing-invite-expired", "Pairing invite · expired", "Expired invite recovery state"
    )
    static let pairingSafetyWarning = pairing(
      "pairing-safety-warning", "Pairing · safety warning", "Join screen for a flagged invite"
    )
    static let pairingJoinRestore = pairing(
      "pairing-join-restore", "Pairing · join a former partner",
      "Join screen when the two can still bring back what they had"
    )
    static let pairingJoinRestoreWaiting = pairing(
      "pairing-join-restore-waiting", "Pairing · waiting to bring it back",
      "Join screen after asking to bring it back, waiting for the inviter's answer"
    )
    static let pairingRestoreRequest = pairing(
      "pairing-restore-request", "Pairing · answer a former partner",
      "The inviter's screen when a former partner asked to bring back what they had"
    )
    static let pairingInviteError = pairing(
      "pairing-invite-error", "Pairing invite · error", "Invite creation failure and retry"
    )
    static let pairingCelebration = pairing(
      "pairing-celebration", "Pairing celebration · intro", "Full relationship-link animation"
    )
    static let pairingCelebrationSettled = pairing(
      "pairing-celebration-settled", "Pairing celebration · settled", "Final celebration layout without animation"
    )
    static let firstDayJoined = DeveloperScenario(
      "first-day-joined", "First day · joined partner",
      "Celebration, then unwrap the gift, draw back, watch it land and add the widget", .pairing
    ) { _ in DeveloperPostPairingScenarioView() }
    static let firstDayJoinedWidgetInstalled = DeveloperScenario(
      "first-day-joined-widget-installed", "First day · joined with the widget",
      "Draw back and watch it land. The widget is already there, so Continue ends the sequence", .pairing
    ) { _ in DeveloperPostPairingScenarioView(hasWidget: true) }
    static let firstDayJoinedDrewFirst = DeveloperScenario(
      "first-day-joined-drew-first", "First day · joined after drawing first",
      "The partner took the inviter's path by mistake, so the opened gift offers Continue", .pairing
    ) { _ in DeveloperPostPairingScenarioView(drewBeforeJoining: true) }
    static let firstDayEnding = DeveloperScenario(
      "first-day-ending", "First day · ending",
      "After the first reveal, for someone iOS already asked about notifications", .pairing
    ) { _ in DeveloperFirstDayEndingScenarioView(asksQuestionTime: false) }
    static let firstDayEndingQuestionTime = DeveloperScenario(
      "first-day-ending-question-time", "First day · ending with question time",
      "After the first reveal, while iOS has not asked about notifications", .pairing
    ) { _ in DeveloperFirstDayEndingScenarioView(asksQuestionTime: true) }

    // MARK: Paywall

    static let paywallTrial = paywall(
      "paywall-trial", "Paywall · free trial", "Unpaired offer with eligible-trial copy"
    )
    static let paywallStandard = paywall(
      "paywall-standard", "Paywall · standard", "Unpaired offer without a trial"
    )
    static let paywallDrawing = paywall(
      "paywall-drawing", "Paywall · drawing ready", "Unpaired offer while the first drawing waits to send"
    )
    static let paywallPaired = paywall(
      "paywall-paired", "Paywall · paired", "Couple remains linked but access expired; the partner paid"
    )
    static let paywallPairedEnded = paywall(
      "paywall-paired-ended", "Paywall · paired, payer", "This person's own subscription ended; Manage subscription"
    )
    static let paywallPairedPaymentFailed = paywall(
      "paywall-paired-payment-failed", "Paywall · paired, payment failed",
      "Apple is still retrying this person's payment; Update payment instead of plans"
    )
    static let paywallLoading = paywall(
      "paywall-loading", "Paywall · loading", "Stable blank surface while products settle"
    )
    static let paywallPrivacy = paywall(
      "paywall-privacy", "Paywall · privacy settings",
      "The sheet behind the footer's Privacy settings: stop sharing location, and usage statistics"
    )

    // MARK: Questions

    static let pairedHome = pairedApp(
      "paired-home", "Paired home", "Entitled, paired couple with sample questions", .questions
    )
    static let homeLocationAsk = DeveloperScenario(
      "home-location-ask", "Home · ask for location",
      "You share and Robin doesn't. Ask for location takes a second, then says you asked", .questions
    ) {
      DeveloperPairedScenarioHost(scenario: $0)
        .environment(\.locationAskGateway, DeveloperLocationAskGateway())
    }
    static let homeUnreadChats = pairedApp(
      "home-unread-chats", "Home · new messages", "Robin wrote in two question chats Alex has not opened", .questions
    )
    static let homeDrawingReacted = pairedApp(
      "home-drawing-reacted", "Home · Robin reacted to your drawing",
      "Robin's reaction on the drawing tile", .widget
    )
    static let homeDrawingToReactTo = pairedApp(
      "home-drawing-to-react-to", "Home · react to Robin's drawing",
      "The reaction button on the drawing tile", .widget
    )
    static let pairedHomeTodayOpens = pairedApp(
      "paired-home-today-opens", "Paired home · today's question opens",
      "A plain open with today's question unanswered opens it over Home, on every run", .questions
    )
    static let questions = pairedApp(
      "questions", "Questions · unanswered", "Questions tab with answerable sample content", .questions
    )
    static let questionsPartial = pairedApp(
      "questions-partial", "Questions · partial", "Mixed answered and unanswered questions", .questions
    )
    static let questionsRevealed = pairedApp(
      "questions-revealed", "Questions · revealed", "Both replies visible in the read list", .questions
    )
    static let questionsEmpty = pairedApp(
      "questions-empty", "Questions · empty", "No challenge available for the day", .questions
    )
    static let questionsLoading = pairedApp(
      "questions-loading", "Questions · loading", "In-flight initial question load", .questions
    )
    static let questionsError = pairedApp(
      "questions-error", "Questions · error", "Failed initial load and retry state", .questions
    )
    static let questionsHistory = pairedApp(
      "questions-history", "Questions · history", "Earlier days listed under today's questions", .questions
    )
    static let questionsOfflineQueued = pairedApp(
      "questions-offline-queued", "Questions · saved offline", "Answer retained locally while waiting to send",
      .questions
    )
    static let questionAnswerFlow = pairedApp(
      "question-answer-flow", "Questions · answer flow", "Full-screen answer composer opened directly", .questions
    )
    static let questionAnswerFlowLoading = pairedApp(
      "question-answer-flow-loading", "Questions · answer flow loading",
      "Today's question takes three seconds to arrive, so the flow shows its skeleton first", .questions
    )
    static let questionPartnerAnswersMeanwhile = pairedApp(
      "question-partner-answers-meanwhile", "Questions · partner answers meanwhile",
      "Robin's answer lands right after yours, so the flow turns to the reveal", .questions
    )
    static let questionPartnerWriting = pairedApp(
      "question-partner-writing", "Questions · partner writing",
      "Robin is writing an answer, so Skip is off", .questions
    )
    static let questionPartnerSkips = pairedApp(
      "question-partner-skips", "Questions · partner skips",
      "Robin skips today's question while the answer flow is open", .questions
    )

    // MARK: Streak

    static let streakHealthy = streak(
      "streak-healthy", "Streak · healthy", "Current and longest streak detail"
    )
    static let streakOneDay = streak(
      "streak-one-day", "Streak · first day", "Pill and streak sheet on the first day of a streak"
    )
    static let streakAtRisk = streak(
      "streak-at-risk", "Streak · ending soon", "Five hours left to keep the streak"
    )
    static let streakFrozen = streak(
      "streak-frozen", "Streak · frozen", "An automatic freeze protects the streak"
    )
    static let streakSaveHome = pairedApp(
      "streak-save-home", "Streak · free save on Home", "Home card and paused pill the day after a missed day",
      .streak
    )
    static let streakSaveDay = streak(
      "streak-save-day", "Streak · free save day", "Streak sheet the day after a missed day, partner still to come"
    )
    static let streakSaved = streak(
      "streak-saved", "Streak · saved", "Both showed up on the free save day"
    )
    static let streakBroken = streak(
      "streak-broken", "Streak · restore offer", "Paid restore on the second or third day after the missed one"
    )
    static let streakRestoreExpired = streak(
      "streak-restore-expired", "Streak · gone for good", "The restore offer once the third day is over"
    )
    static let streakRestored = streak(
      "streak-restored", "Streak · restored", "Successful restore celebration"
    )
    static let streakPaymentUnused = streak(
      "streak-payment-unused", "Streak · payment not used", "The notice about a payment that came too late"
    )
    static let streakPaymentRefunded = streak(
      "streak-payment-refunded", "Streak · payment refunded", "The notice after Apple gave the money back"
    )
    static let streakPaymentWaits = streak(
      "streak-payment-waits", "Streak · payment waits", "The notice about a payment made without a subscription"
    )
    static let streakPaymentUnanswered = streak(
      "streak-payment-unanswered", "Streak · payment not confirmed",
      "Tap the button for the screen after a payment the server has not answered, and again for the help line"
    )

    // MARK: Memories

    static let memoriesEmpty = pairedApp(
      "memories-empty", "Memories · empty", "Paired Memories tab backed by an empty local store", .memories
    )
    static let memoriesPopulated = pairedApp(
      "memories-populated", "Memories · populated", "Several local memories with both partners' notes", .memories
    )
    static let memoriesCards = pairedApp(
      "memories-cards", "Memories · timeline cards",
      "Short, long and extreme titles, photos, notes, a place, a queued memory and one not sent", .memories
    )
    static let memoryDetail = DeveloperScenario(
      "memory-detail", "Memory · detail", "One memory with both partners' notes", .memories
    ) { _ in DeveloperMemoryDetailScenarioView() }
    static let memoryNotSent = DeveloperScenario(
      "memory-not-sent", "Memory · not sent", "One memory that the server refused", .memories
    ) { _ in DeveloperMemoryDetailScenarioView(isRefused: true) }

    // MARK: Countdown and location

    static let countdownMissing = relationship(
      "countdown-missing", "Countdown · date missing", "Relationship date setup state"
    )
    static let countdownUpcoming = relationship(
      "countdown-upcoming", "Countdown · upcoming", "Next relationship milestone countdown"
    )
    static let countdownToday = relationship(
      "countdown-today", "Countdown · milestone today", "Milestone-day celebration treatment"
    )
    static let countdownEditor = DeveloperScenario(
      "countdown-editor", "Countdown · editor", "Adding a new countdown, with the keyboard up", .relationship
    ) { _ in CountdownEditorView(countdown: nil) { _, _, _ in false } }
    static let countdownEditorRepeating = DeveloperScenario(
      "countdown-editor-repeating", "Countdown · editor, repeating", "Editing a countdown that comes back every month",
      .relationship
    ) { _ in
      CountdownEditorView(
        countdown: CustomCountdown(id: UUID(), title: "The day we met", targetDate: "2023-06-12", repeats: .monthly)
      ) { _, _, _ in false }
    }
    static let locationNotSharing = relationship(
      "location-not-sharing", "Location · partner not sharing", "Partner has not enabled location sharing"
    )
    static let locationCurrentMissing = relationship(
      "location-current-missing", "Location · current missing", "Current device needs a location refresh"
    )
    static let locationLive = relationship(
      "location-live", "Location · live", "Both partners on the iPad map card (MapKit). The iPhone map is paired-home"
    )
    static let locationStale = relationship(
      "location-stale", "Location · stale partner", "Partner location older than 24 hours"
    )

    // MARK: Widget

    static let widgetDrawing = widget(
      "widget-drawing", "Widget · drawing canvas", "Isolated PencilKit canvas with local no-op services"
    )
    static let widgetDrawingColors = widget(
      "widget-drawing-colors", "Widget · drawing colors",
      "Robin's drawing in custom colors, which the color row offers after the palette"
    )
    static let widgetHistoryEmpty = widget(
      "widget-history-empty", "Widget · empty history", "Drawing history empty state"
    )
    static let widgetHistoryPopulated = widget(
      "widget-history-populated", "Widget · populated history", "Drawing history with both partners' revisions"
    )

    static let widgetHistoryFocused = widget(
      "widget-history-focused", "Widget · focused history", "Opens an older drawing beyond the first page"
    )

    // MARK: Games tab

    static let gamesSetup = pairedApp(
      "games-setup", "Games · first-time setup",
      "Hub before the couple chose a play style and language. Open a game for setup", .games
    )
    static let gamesPartnerPicked = pairedApp(
      "games-partner-picked", "Games · partner already set up",
      "Open a game for the one-time moment that shows what the partner picked", .games
    )
    static let gamesHubYourTurn = pairedApp(
      "games-hub-your-turn", "Games · hub, your turn", "Hub with Draw & Guess waiting for your word", .games
    )
    static let gamesHubWaiting = pairedApp(
      "games-hub-waiting", "Games · hub, waiting for partner", "Hub while Robin has the next move", .games
    )
    static let gamesHubReveal = pairedApp(
      "games-hub-reveal", "Games · hub, drawing result",
      "An unseen drawing result can be opened or put aside while Robin has the next turn", .games
    )
    static let gamesHubPartnerHere = pairedApp(
      "games-hub-partner-here", "Games · hub, partner is here",
      "Hub with Robin's drawing waiting and Robin in the game", .games
    )
    static let gamesHubBoardGames = pairedApp(
      "games-hub-board-games", "Games · hub with the board games",
      "All four cards: Four in a Row on your move, Dots and Boxes with Robin in it, "
        + "Ultimate Tic-Tac-Toe won by Robin",
      .games
    )
    static let gamesHubQuiet = pairedApp(
      "games-hub-quiet", "Games · hub, nothing waiting",
      "Today's pick, a 4-day streak, and tiles with the couple's boards, drawing, creature, words and story",
      .games
    )

    // MARK: Settings and privacy

    static let notificationPrimer = settingsScreen(
      "notification-primer", "Notifications · primer", "Pre-permission notification explanation"
    )
    static let locationPrimer = settingsScreen(
      "location-primer", "Location · primer", "What sharing your location means, before iOS asks"
    )
    static let contactPrimer = settingsScreen(
      "contact-primer", "Contacts · primer", "What adding the partner to Contacts does, before iOS asks"
    )
    static let youTab = pairedApp(
      "you-tab", "You page", "The real paired tabs with the You page open on Us, with no birthdays set", .settings
    )
    static let settings = settingsScreen(
      "settings", "Settings", "Paired settings; Alex pays and is in the free trial"
    )
    static let settingsPartnerPays = settingsScreen(
      "settings-partner-pays", "Settings · partner pays", "Paired settings while Robin's subscription covers Alex"
    )
    static let settingsNotificationsDenied = settingsScreen(
      "settings-notifications-denied", "Settings · notifications denied",
      "In-app preferences while iOS notifications are off"
    )
    static let privacySafety = settingsScreen(
      "privacy-safety", "Privacy & safety", "Data requests, the Flirt switch and safety destinations"
    )
    static let reportAndLeave = settingsScreen(
      "report-and-leave", "Report and leave", "Conduct report form without submitting remotely"
    )
    static let licences = settingsScreen(
      "licences", "Licences", "The open source packages from the bundled licence file"
    )

    // MARK: Deep links and notifications

    static let deepLinkDailyToday = DeveloperScenario(
      "deep-link-daily-today", "Deep link · today's questions", "Notification route into today's answer flow",
      .deepLinks
    ) { _ in DeveloperPairedScenarioHost(scenario: .questionAnswerFlow) }
    static let deepLinkDailyReveal = DeveloperScenario(
      "deep-link-daily-reveal", "Deep link · revealed answer", "Notification route to a revealed exchange",
      .deepLinks
    ) { _ in DeveloperPairedScenarioHost(scenario: .questionsRevealed) }
    static let deepLinkWidget = DeveloperScenario(
      "deep-link-widget", "Deep link · widget drawing", "Notification route to the drawing canvas", .deepLinks
    ) { _ in DeveloperWidgetScenarioView(scenario: .widgetDrawing) }
    static let deepLinkStreak = DeveloperScenario(
      "deep-link-streak", "Deep link · streak", "Notification route to streak detail", .deepLinks
    ) { _ in DeveloperStreakScenarioView(scenario: .streakHealthy) }
    static let deepLinkSubscription = DeveloperScenario(
      "deep-link-subscription", "Deep link · subscription",
      "Subscription reminder destination without opening App Store", .deepLinks
    ) { _ in DeveloperSettingsScenarioView(scenario: .settings) }

    // MARK: Screens

    private static func localFlow(
      _ id: String, _ title: String, _ detail: String, seed: DeveloperLocalFlowSeed
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .localFlows) { _ in DeveloperLocalFlowHost(seed: seed) }
    }

    private static func pairing(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .pairing) { DeveloperPairingScenarioView(scenario: $0) }
    }

    private static func paywall(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .paywall) { DeveloperPaywallScenarioView(scenario: $0) }
    }

    /// The real paired tabs, opened on the tab the scenario is about.
    private static func pairedApp(
      _ id: String, _ title: String, _ detail: String, _ category: Category
    ) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, category) { DeveloperPairedScenarioHost(scenario: $0) }
    }

    private static func streak(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .streak) { DeveloperStreakScenarioView(scenario: $0) }
    }

    private static func relationship(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .relationship) { DeveloperRelationshipScenarioView(scenario: $0) }
    }

    private static func widget(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .widget) { DeveloperWidgetScenarioView(scenario: $0) }
    }

    private static func settingsScreen(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, title, detail, .settings) { DeveloperSettingsScenarioView(scenario: $0) }
    }
  }

  /// The signed-out flow with local stores that count nothing and keep the drawing in
  /// memory, opened at welcome, at the first drawing or at sign-in.
  struct DeveloperWelcomeScenarioView: View {
    enum Entry { case welcome, drawing, returning, joining }

    @State private var model: WelcomeFlowModel
    @State private var pendingInvite: PendingJoinInvite?

    init(entry: Entry) {
      let model = WelcomeFlowModel(
        store: InMemoryWelcomeFlowStore(),
        canvas: DeveloperWidgetCanvasService(),
        pendingUploads: WidgetPendingUploadStore(
          defaults: DeveloperInviterFixture.defaults,
          key: WelcomeDrawingStorage.pendingUploadKey
        )
      )
      switch entry {
      case .welcome, .joining:
        break
      case .drawing:
        model.chooseStart(carrying: nil)
        model.finishStartDate()
      case .returning:
        model.chooseReturning()
      }
      _model = State(initialValue: model)
      _pendingInvite = State(initialValue: entry == .joining ? PendingJoinInvite(code: "LOVE26") : nil)
    }

    var body: some View {
      WelcomeFlowView(
        model: model,
        isWorking: false,
        signingInWith: nil,
        pendingInvite: pendingInvite,
        onAppleSignIn: {},
        onGoogleSignIn: {},
        onSendEmailCode: { _ in nil },
        onVerifyEmailCode: { _ in nil },
        onSubmitInviteCode: { pendingInvite = $0 },
        onForgetInviteCode: { pendingInvite = nil }
      )
      .onDisappear { pendingInvite?.discard() }
    }
  }
#endif
