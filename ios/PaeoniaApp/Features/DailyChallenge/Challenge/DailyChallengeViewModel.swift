import Foundation
import Observation
#if DEBUG
import OSLog
#endif

@Observable
final class DailyChallengeViewModel {
    enum Notice: Equatable {
        case loadFailed(PaeoniaFailure)
        case startFailed(PaeoniaFailure)
        case submitFailed
        case emptyAnswer
        case shuffleLimitReached
        /// The partner is answering the question or has answered it, so it can't be skipped.
        case partnerIsAnswering(partnerName: String)
        case shuffleFailed(PaeoniaFailure)
        case photoFailed
        case voiceFailed
        case dayEnded
    }

    let service: any DailyChallengeServicing
    let operationProvider: any SyncClientOperationProviding
    let draftStore: any DailyChallengeDraftStoring
    let firstDayDraftStore: UserDefaultsFirstDayAnswerDraftStore
    let mediaDraftStore: any DailyAnswerMediaDraftStoring
    let pendingOperationStore: any PendingSyncOperationPersisting
    let snapshotCache: any DailyChallengeSnapshotCaching
    let chatService: any ThreadChatServicing
    let now: @Sendable () -> Date
    let encoder = JSONEncoder()
    #if DEBUG
    let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "DailyChallenge"
    )
    #endif
    private(set) var localChangeSyncHandler: (@MainActor () async -> Void)?
    /// Refreshes a topic over HTTP after a queued topic answer finishes syncing, so
    /// the reveal does not wait on a reconnecting WebSocket.
    @ObservationIgnored var onTopicAnswerSynced: (@MainActor (_ topicKey: String) async -> Void)?
    private(set) var currentUserID: UUID?
    var reloadTask: Task<Void, Never>?
    var reloadTaskUserID: UUID?
    @ObservationIgnored private var startTodayTask: Task<Void, Never>?
    @ObservationIgnored private var startTodayRequestID: UUID?
    var answerDrafts: [UUID: DailyAnswerDraft] = [:]
    /// Whether today's challenge has resolved for the current user — set once the
    /// first load attempt has settled (applied a result or failed with a banner),
    /// not merely while a request is in flight. The home card shows its loading
    /// state until this is true, so the empty initial snapshot never flashes
    /// "no challenge" before we actually know; and once resolved the card keeps the
    /// real, last-known state through later refreshes instead of dropping back to
    /// loading. Reset when the signed-in user changes.
    var hasResolvedTodayState = false
    private(set) var todayLoadFailure: PaeoniaFailure?
    var liveUpdatesTask: Task<Void, Never>?
    /// Wakes when the active couple day ends, so it stops showing as today even when
    /// no live update or reload arrives (for example offline at midnight).
    var dayEndTask: Task<Void, Never>?
    /// One token per photo being prepared. A newer pick, a removal, or a skip replaces
    /// or clears it, so a slow earlier pick can't land on top of a later choice.
    var photoStagingTokens: [UUID: UUID] = [:]
    /// Typed text waiting for its delayed save, by question. See `scheduleDraftSave`.
    @ObservationIgnored var pendingDraftSaves: [UUID: Task<Void, Never>] = [:]
    static let draftSaveDelay: Duration = .milliseconds(500)
    /// The question whose voice answer is recording now.
    var recordingQuestionID: UUID?
    /// Follows `draftReport` for the signed-in user. See `observeDraftReports`.
    @ObservationIgnored var draftReportObservation: Task<Void, Never>?
    /// The report waiting out `draftReportDelay`, and its timer.
    @ObservationIgnored var scheduledDraftReport: DraftReport?
    @ObservationIgnored var draftReportTimer: Task<Void, Never>?
    /// What the server last heard about unsent work on today's question.
    @ObservationIgnored var reportedDraft: DraftReport?
    static let draftReportDelay: Duration = .seconds(1)

    private(set) var participants = DailyChallengeParticipants() {
        didSet { if participants.coupleID != oldValue.coupleID { showThreadSummaries() } }
    }
    var snapshot = DailyChallengeSnapshot.empty(currentUserID: nil)
    /// The questions of the topics the user has opened, by question id (the topic
    /// instance id). Topics put them here (`setTopicQuestions`), so answering one uses
    /// the same drafts, send queue, reveal and chat as a daily question.
    private(set) var topicQuestions: [UUID: DailyChallengeQuestion] = [:]
    /// Questions whose answer is saved on the device and finishing its send in the
    /// background, keyed to what's being sent so the "saved, sending" preview can show
    /// the text, the picked person, or a photo/voice note (and a voice note's length)
    /// without the editable draft.
    var sendingAnswers: [UUID: SendingAnswer] = [:]
    /// Bumped on every local send, so a store read that started before the send
    /// can't overwrite `sendingAnswers` with a list that misses it.
    var sendingGeneration = 0
    private(set) var isLoading = false
    private(set) var isStarting = false
    var submittingQuestionID: UUID?
    var shufflingQuestionID: UUID?
    var notice: Notice?
    /// The couple's shared streak, shown on the completion celebration. Loaded on
    /// demand and kept across failures so a transient error never blanks it.
    var streak = CoupleStreak.none
    /// A cached or server streak has been applied. Until then `streak` is a stand-in,
    /// so the pill stays hidden rather than showing 0.
    var hasLoadedStreak = false
    /// The streak pill, hidden until the streak is known so it fades in once with its count.
    var streakPill: StreakPillState { hasLoadedStreak ? StreakPillState(streak) : .hidden }
    var threadSummariesByQuestionID: [UUID: ThreadChatSummary] = [:]
    /// Every chat this phone holds, whatever couple it belongs to.
    @ObservationIgnored var cachedThreadSummaries: [ThreadChatSummary] = []
    /// When the user last saw each chat on this phone, keyed by thread id.
    var chatReadMarks: [UUID: ThreadChatMessageCursor] = [:]
    /// Questions whose page the user has opened since the partner's answer showed up.
    var seenPartnerAnswerIDs: Set<UUID> = []
    /// Seen answers being sent to the server right now, so a second trigger doesn't
    /// send the same one twice.
    @ObservationIgnored var seenAnswerUploads: Set<UUID> = []
    /// The user sent an answer since the app started. The notification ask
    /// waits for this.
    @ObservationIgnored var hasSentAnswer = false
    /// An answer sent since the last `takeAnswerAwaitingPartner()` was to a daily
    /// question, not a topic one, that the partner had not answered yet.
    @ObservationIgnored var hasAnswerAwaitingPartner = false
    /// The chat screen to open next, already read from this phone by `prepareChat(for:)`.
    @ObservationIgnored var preparedChat: ThreadChatViewModel?
    /// The question whose days were just read from the server to find the chat to open.
    /// `prepareChat(for:)` uses it once.
    @ObservationIgnored var questionWithFreshRounds: UUID?
    /// Today's chat as the card on Us shows it (`readTodayChat`). It is the model of the page the
    /// chat was last opened on, so a reaction given there is on the card at once.
    var todayChat: ThreadChatViewModel?
    @ObservationIgnored var todayChatRefreshedAt: Date?
    /// The day's question whose words this person hid on Us, on this phone (`hideTodayExchange`).
    var hiddenExchangeID: UUID?
    /// A live answer can arrive while the phone is still reading the person's choice.
    private(set) var isReadingHiddenExchange = false
    /// The day's question whose words this person brought back (`showTodayExchange`).
    @ObservationIgnored var shownAgainExchangeID: UUID?
    /// Hiding and bringing back reach the store in the order they happened.
    @ObservationIgnored var exchangeHiding: Task<Void, Never>?
    /// The day's question under which Us told this person that they can hide the words
    /// (`hidingTipShown`). Nil until it has.
    var hidingTipExchangeID: UUID?

    init(
        service: (any DailyChallengeServicing)? = nil,
        operationProvider: (any SyncClientOperationProviding)? = nil,
        draftStore: (any DailyChallengeDraftStoring)? = nil,
        firstDayDraftStore: UserDefaultsFirstDayAnswerDraftStore? = nil,
        mediaDraftStore: (any DailyAnswerMediaDraftStoring)? = nil,
        pendingOperationStore: (any PendingSyncOperationPersisting)? = nil,
        snapshotCache: (any DailyChallengeSnapshotCaching)? = nil,
        chatService: (any ThreadChatServicing)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.now = now
        self.service = service ?? DailyChallengeServiceFactory.makeDefault()
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.draftStore = draftStore ?? UserDefaultsDailyChallengeDraftStore.shared
        self.firstDayDraftStore = firstDayDraftStore ?? UserDefaultsFirstDayAnswerDraftStore.shared
        self.mediaDraftStore = mediaDraftStore ?? FileDailyAnswerMediaDraftStore.live()
        self.pendingOperationStore = pendingOperationStore ?? Self.makeDefaultPendingOperationStore()
        self.snapshotCache = snapshotCache ?? FileDailyChallengeSnapshotCache.live()
        if let chatService {
            self.chatService = chatService
        } else if service == nil {
            self.chatService = ThreadChatServiceFactory.makeDefault()
        } else {
            self.chatService = EmptyThreadChatService()
        }
    }

    private static func makeDefaultPendingOperationStore() -> any PendingSyncOperationPersisting {
        SwiftDataPendingSyncOperationRepository(container: PaeoniaLocalStore.shared.container)
    }

    /// Prints the real error behind a user-facing notice to the Xcode console in
    /// debug builds, so a failure that shows only a friendly banner can still be
    /// diagnosed. No-op in release.
    func logFailure(_ context: String, _ error: Error) {
        #if DEBUG
        logger.error("\(context, privacy: .public): \(error.logDescription)")
        #endif
    }

    /// Wires the daily challenge to the app's sync engine so a just-queued media
    /// answer is flushed promptly (mirrors the location pattern).
    func setLocalChangeSyncHandler(_ handler: (@MainActor () async -> Void)?) {
        localChangeSyncHandler = handler
    }

    func configure(currentUserID: UUID?) async {
        await configure(participants: DailyChallengeParticipants(currentUserID: currentUserID))
    }

    /// Configures the view model with both partners' identity. Display names may
    /// change without a reload; only a change of the signed-in user reloads and
    /// re-reads that person's drafts.
    func configure(participants: DailyChallengeParticipants) async {
        self.participants = participants
        let newUserID = participants.currentUserID

        guard self.currentUserID != newUserID else {
            if snapshot.currentUserID == nil, newUserID != nil {
                await reload()
            }
            return
        }

        // Typed text still waiting for its save belongs to the previous user.
        flushDraftPersistence()
        resetState(forNewUser: newUserID)
        guard let newUserID else { return }

        observeLiveUpdates(for: newUserID)
        observeDraftReports()
        await seedFromLocalStore(for: newUserID)
        // Answers still queued from before a relaunch count as answered from the first
        // frame, instead of showing an empty composer until the network load settles.
        await refreshSendingState()

        await reload()
    }

    private func resetState(forNewUser newUserID: UUID?) {
        self.currentUserID = newUserID
        reloadTask?.cancel()
        reloadTask = nil
        reloadTaskUserID = nil
        startTodayTask?.cancel()
        startTodayTask = nil
        startTodayRequestID = nil
        isStarting = false
        liveUpdatesTask?.cancel()
        liveUpdatesTask = nil
        dayEndTask?.cancel()
        dayEndTask = nil
        stopDraftReports()
        recordingQuestionID = nil
        photoStagingTokens = [:]
        isLoading = false
        // A new user hasn't resolved today's state yet, so the card returns to its
        // loading state until this user's first load settles.
        hasResolvedTodayState = false
        todayLoadFailure = nil
        streak = .none
        hasLoadedStreak = false
        // Restore any drafts this person saved earlier so reopening — or relaunching
        // the app — keeps their half-written answers.
        answerDrafts = newUserID.map { draftStore.drafts(for: $0) } ?? [:]
        snapshot = .empty(currentUserID: newUserID)
        topicQuestions = [:]
        sendingAnswers = [:]
        cachedThreadSummaries = []
        threadSummariesByQuestionID = [:]
        chatReadMarks = [:]
        seenPartnerAnswerIDs = []
        preparedChat = nil
        todayChat = nil
        todayChatRefreshedAt = nil
        hiddenExchangeID = nil
        isReadingHiddenExchange = newUserID != nil
        shownAgainExchangeID = nil
        hidingTipExchangeID = nil
    }

    private func seedFromLocalStore(for newUserID: UUID) async {
        // Before the questions, which let the words show, so hidden ones never flash at launch.
        let hidden = await chatService.hiddenExchange(ownerUserID: newUserID)
        let hidingTip = await chatService.hidingTipExchange(ownerUserID: newUserID)
        guard self.currentUserID == newUserID else { return }
        hiddenExchangeID = hidden
        hidingTipExchangeID = hidingTip
        isReadingHiddenExchange = false
        // Seed from the local cache so the first render uses real data instead of
        // placeholders. The cache holds the last successful network load for this
        // specific user, so a different signed-in user never sees stale content.
        // `reload()` runs immediately after and replaces the seed with fresh data;
        // the seed is only visible during that first network round-trip.
        let snapshotCache = self.snapshotCache
        let cached = await Task.detached(priority: .userInitiated) {
            snapshotCache.load(ownerUserID: newUserID)
        }.value
        // The disk read intentionally runs away from the main actor. Re-check the
        // identity after that suspension so a completed read for the previous user
        // can never update the newly signed-in user's screen.
        if self.currentUserID == newUserID, let cached {
            apply(cached.loadResult(currentUserID: newUserID, locale: .current), fromCache: true)
            // The cache is the server's last answer, so a day nobody has started yet
            // shows its start card now instead of loading until the server answers.
            hasResolvedTodayState = true
        }
        let cachedThreads = await chatService.cachedThreadSummaries(ownerUserID: newUserID)
        let readMarks = await chatService.chatReadMarks(ownerUserID: newUserID)
        let seenAnswers = await chatService.seenPartnerAnswers(ownerUserID: newUserID)
        if self.currentUserID == newUserID {
            applyThreadSummaries(cachedThreads)
            chatReadMarks = readMarks
            seenPartnerAnswerIDs = seenAnswers
            uploadSeenPartnerAnswers()
            await readTodayChat()
        }
    }

    /// Updates the partners' display data — names and profile photos — without
    /// touching the loaded question state. Cosmetic identity (a name or avatar that
    /// arrives or refreshes after launch) must not reload or, worse, cancel an
    /// in-flight load, so the view feeds those changes here while keying the load on
    /// the signed-in user alone. A change of the signed-in user still goes through
    /// `configure`, which reloads. See the `.task(id:)` note in docs/ios/architecture.md.
    func refreshParticipants(_ participants: DailyChallengeParticipants) {
        self.participants = participants
    }

}

extension DailyChallengeViewModel {
    func reload() async {
        guard let currentUserID else { return }
        if let reloadTask, reloadTaskUserID == currentUserID {
            await reloadTask.value
            return
        }

        reloadTask?.cancel()
        let taskUserID = currentUserID
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performReload(currentUserID: taskUserID)
        }
        reloadTask = task
        reloadTaskUserID = taskUserID

        await task.value
        if reloadTaskUserID == taskUserID {
            reloadTask = nil
            reloadTaskUserID = nil
        }
    }

    private func performReload(currentUserID: UUID) async {
        isLoading = true
        defer {
            if self.currentUserID == currentUserID {
                isLoading = false
            }
        }

        do {
            let result = try await service.loadToday(currentUserID: currentUserID)
            guard !Task.isCancelled, self.currentUserID == currentUserID else { return }
            apply(result)
            reportDraftAgain()
        } catch {
            guard !Task.isCancelled, self.currentUserID == currentUserID else { return }
            if !error.isCancellation {
                logFailure("Loading today's challenge failed", error)
                let failure = PaeoniaFailure(error)
                if snapshot.todayQuestion == nil {
                    // The card owns the error and retry. Avoid repeating it in a banner.
                    todayLoadFailure = failure
                } else if !hasResolvedTodayState {
                    // A refresh can fail after the screen already has a usable, previously-loaded
                    // challenge. Keep that state quietly; the debug log still captures the network
                    // failure, but the user should not see a banner for content that stayed usable.
                    notice = .loadFailed(failure)
                }
            }
        }
        guard !Task.isCancelled, self.currentUserID == currentUserID else { return }
        // The first load for this user has now settled — either it applied a result
        // above or it failed. Either way today's state is
        // resolved, so the home card stops showing loading and won't drop back to it
        // on later refreshes. A cancelled/superseded load returns before here and
        // lets the load that replaced it resolve instead.
        hasResolvedTodayState = true
        await refreshSendingState()
        await readTodayChat()
    }

    func startToday() async {
        guard let currentUserID else { return }
        if let startTodayTask {
            await startTodayTask.value
            return
        }
        cancelInFlightReload()
        isStarting = true
        let requestID = UUID()
        startTodayRequestID = requestID
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStartToday(currentUserID: currentUserID)
        }
        startTodayTask = task
        await task.value
        if startTodayRequestID == requestID {
            startTodayTask = nil
            startTodayRequestID = nil
            isStarting = false
        }
    }

    private func performStartToday(currentUserID: UUID) async {
        do {
            let result = try await service.startToday(
                currentUserID: currentUserID,
                operation: operationProvider.makeOperation()
            )
            guard !Task.isCancelled, self.currentUserID == currentUserID else { return }
            apply(result)
            hasResolvedTodayState = true
        } catch {
            guard !Task.isCancelled, self.currentUserID == currentUserID else { return }
            if !error.isCancellation {
                logFailure("Starting today's challenge failed", error)
                notice = .startFailed(PaeoniaFailure(error))
            }
        }
    }

    func dismissNotice() {
        notice = nil
    }

    /// Today's copy of a question, or the topic copy when it is a topic question.
    func knownQuestion(_ id: UUID) -> DailyChallengeQuestion? {
        snapshot.questions.first(where: { $0.id == id }) ?? topicQuestions[id]
    }

    /// Replaces one topic's questions. A topic's rows change when the partner answers
    /// or a send lands, so this also wakes an answer flow waiting for the reveal.
    func setTopicQuestions(_ questions: [DailyChallengeQuestion], topicKey: String) {
        var merged = topicQuestions.filter { $0.value.topicKey != topicKey }
        for question in questions {
            merged[question.id] = question
        }
        guard merged != topicQuestions else { return }
        topicQuestions = merged
        uploadSeenPartnerAnswers()
    }

    /// `fromCache` is true for the copy saved on this phone. Its questions may be
    /// from an earlier day, so first day text waits for the server's answer.
    func apply(_ result: DailyChallengeLoadResult, fromCache: Bool = false) {
        todayLoadFailure = nil
        // A cached day, or a response from just before the couple's day ended, must
        // not show as today.
        snapshot = result.snapshot.endingCurrentDay(ifEndedBy: now())
        if !fromCache {
            adoptFirstDayDrafts()
        }
        streak = result.streak
        hasLoadedStreak = true
        scheduleDayEnd()
        uploadSeenPartnerAnswers()
    }

}
