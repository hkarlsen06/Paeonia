import Foundation

nonisolated protocol PaeoniaSyncing: Actor {
    func configure(session: SyncSession?)
    func start()
    func runOnce(reason: SyncRequestReason) async -> SyncRunResult
    func stop()
    func prepareHistory(for owner: UUID, _ work: @Sendable () async throws -> Void) async throws
    func resetForUserChange() async
    @discardableResult
    func purgeRelationshipAccess(
        ownerUserID: UUID,
        permanently: Bool
    ) async -> LocalPrivacyPurgeResult
    @discardableResult
    func retryPendingPrivacyPurges() async -> LocalPrivacyPurgeRetryResult
    /// Tries to send every waiting write and returns after at most `timeout`.
    /// Sign-out calls it while the account can still send.
    func flushPendingWrites(timeout: Duration) async
}

extension PaeoniaSyncing {
    func prepareHistory(for owner: UUID, _ work: @Sendable () async throws -> Void) async throws {
        try await work()
    }

    // swiftlint:disable:next async_without_await
    func retryPendingPrivacyPurges() async -> LocalPrivacyPurgeRetryResult {
        .completed
    }

    // swiftlint:disable:next async_without_await
    func flushPendingWrites(timeout _: Duration) async {}
}

nonisolated protocol SyncStream: Sendable {
    var streamKey: SyncStreamKey { get }

    func scope(for session: SyncSession) -> SyncStreamScope?
    func pull(context: SyncContext) async throws -> SyncCursor?
    func push(context: SyncContext) async throws
}

nonisolated struct SyncSession: Equatable, Sendable {
    let userID: UUID
    let activeCoupleID: UUID?
    /// Current relationship identity used only to reject stale cross-couple
    /// privacy events. Unlike `activeCoupleID`, this remains populated while a
    /// relationship is paywalled or showing its ended notice.
    let relationshipCoupleID: UUID?

    init(
        userID: UUID,
        activeCoupleID: UUID? = nil,
        relationshipCoupleID: UUID? = nil
    ) {
        self.userID = userID
        self.activeCoupleID = activeCoupleID
        self.relationshipCoupleID = relationshipCoupleID ?? activeCoupleID
    }
}

nonisolated struct SyncContext: Sendable {
    let session: SyncSession
    let reason: SyncRequestReason
    let streamCursor: SyncCursor
    let pendingOperationStore: any PendingSyncOperationPersisting

    init(
        session: SyncSession,
        reason: SyncRequestReason,
        streamCursor: SyncCursor = SyncCursor(),
        pendingOperationStore: any PendingSyncOperationPersisting
    ) {
        self.session = session
        self.reason = reason
        self.streamCursor = streamCursor
        self.pendingOperationStore = pendingOperationStore
    }
}

nonisolated enum SyncScopeKind: String, Codable, CaseIterable, Sendable {
    case user
    case couple
    case thread
    case widgetCanvas = "widget_canvas"
}

nonisolated enum SyncStreamKey: String, Codable, CaseIterable, Sendable {
    case profile
    case relationship
    case relationshipEvents = "relationship_events"
    case entitlement
    case pendingOperations = "pending_operations"
    case settings
    case notifications
    case devices
    case media
    case daily
    case memories
    /// Local receipt for replaying historical pages once per verified history change. Never a remote feed.
    case historyRefresh = "history_refresh"
    /// Last archive allowed to populate these caches. No key material is stored here.
    case approvedArchive = "approved_archive"
    case threads
    case widget
    case location
    case reports
    case privacy
}

nonisolated enum SyncRecordStatus: String, Codable, CaseIterable, Sendable {
    case clean
    case dirty
    case pendingDelete = "pending_delete"
    case conflict
}

nonisolated enum SyncPendingOperationKind: String, Codable, CaseIterable, Sendable {
    case setRelationshipStartedOn = "set_relationship_started_on"
    case setFirstDayStartedOn = "set_first_day_started_on"
    case submitDailyAnswer = "submit_daily_answer"
    case createChatThreadWithMessage = "create_chat_thread_with_message"
    case sendThreadMessage = "send_thread_message"
    case deleteThreadMessage = "delete_thread_message"
    /// Opens, keeps or reports a screenshot of a view-once photo or video in a chat.
    case actOnViewOnceMessage = "act_on_view_once_message"
    /// Declines the partner's call and writes a reply in "Just us" in one server call.
    case declineCallWithReply = "decline_call_with_reply"
    case updateMediaAlternative = "update_media_accessibility_text"
    case createMemory = "create_memory"
    case updateMemory = "update_memory"
    case setMemoryPlace = "set_memory_place"
    case hideMemory = "hide_memory"
    case upsertMemoryNote = "upsert_memory_note"
    case deleteMemoryNote = "delete_memory_note"
    case attachMemoryMedia = "attach_memory_media"
    case removeMemoryMedia = "remove_memory_media"
    case updateLatestPartnerLocation = "update_latest_partner_location"
    case updateLocationSharingPreference = "update_location_sharing_preference"
    // Each game adds its cases below, named with its Swift prefix.
    case pickDrawWord = "pick_draw_word"
    case submitGameDrawing = "submit_game_drawing"
    case submitGameGuess = "submit_game_guess"
    case giveUpGameRound = "give_up_game_round"
    case reopenGameDrawing = "reopen_game_drawing"
    case markGameRoundResultSeen = "mark_game_round_result_seen"
    case storyChainStartStory = "story_chain_start_story"
    case storyChainAddLine = "story_chain_add_line"
    case storyChainNameStory = "story_chain_name_story"
    case storyChainMarkSeen = "story_chain_mark_seen"
    case lockMindMeldWord = "lock_mind_meld_word"
    case countMindMeldRound = "count_mind_meld_round"
    case markMindMeldRevealSeen = "mark_mind_meld_reveal_seen"
    case markMindMeldEndSeen = "mark_mind_meld_end_seen"
    case piccanteChoose = "piccante_choose"
    case piccanteHide = "piccante_hide"
    case piccanteBite = "piccante_bite"
    case piccanteSniff = "piccante_sniff"
    case piccanteRematch = "piccante_rematch"
    case piccanteSeen = "piccante_seen"
    case placeConsensioSpot = "place_consensio_spot"
    case guessConsensioSpot = "guess_consensio_spot"
    case markConsensioRevealSeen = "mark_consensio_reveal_seen"
    case guessMySpotSend = "guess_my_spot_send"
    case guessMySpotGuess = "guess_my_spot_guess"
    case guessMySpotRevealSeen = "guess_my_spot_reveal_seen"
    case guessMySpotDeleteRound = "guess_my_spot_delete_round"
    case exquisiteCorpseSubmitPart = "exquisite_corpse_submit_part"
    case exquisiteCorpseRevealSeen = "exquisite_corpse_reveal_seen"
    case sendHearts = "send_hearts"
    case markHeartsSeen = "mark_hearts_seen"
    case saveCountdown = "save_countdown"
    case deleteCountdown = "delete_countdown"
    case setBirthday = "set_birthday"
    case saveVisit = "save_visit"
    case deleteVisit = "delete_visit"
    case dismissVisitMemoryPrompt = "dismiss_visit_memory_prompt"
    case saveTogetherItem = "save_together_item"
    case setTogetherItemDone = "set_together_item_done"
    case deleteTogetherItem = "delete_together_item"
    case setFavorite = "set_favorite"
    case postStory = "post_story"
    // Board games (Connect Four, Dots and Boxes, Ultimate Tic-Tac-Toe)
    case boardGameMove = "board_game_move"
    case boardGameRematch = "board_game_rematch"
}

nonisolated enum SyncPendingOperationStatus: String, Codable, CaseIterable, Sendable {
    case queued
    case sending
    case retrying
    case failedRetryable = "failed_retryable"
    /// Delivery cannot be established. Retain the local copy outside every send queue.
    case unconfirmed
    case failedTerminal = "failed_terminal"
    case succeeded

    var canStart: Bool { self == .queued || self == .retrying || self == .failedRetryable }
}

nonisolated struct SyncCursor: Codable, Equatable, Sendable {
    var updatedAt: Date?
    var tieID: UUID?

    init(updatedAt: Date? = nil, tieID: UUID? = nil) {
        self.updatedAt = updatedAt
        self.tieID = tieID
    }
}

nonisolated enum SyncRequestReason: String, Codable, CaseIterable, Sendable {
    case startup
    case foreground
    case localChange = "local_change"
    case manualRefresh = "manual_refresh"
    case remoteNotification = "remote_notification"
    /// The phone's network changed and it may have a connection again.
    case reconnected
}

nonisolated enum SyncRunStatus: Equatable, Sendable {
    case succeeded
    case failed
    case coalesced
    case skippedNoSession
    case skippedInterval
    case cancelled
    case timedOut
}

nonisolated struct SyncRunResult: Equatable, Sendable {
    let status: SyncRunStatus
    let attemptedStreamCount: Int
    let completedStreamCount: Int
    let failedStreamKey: SyncStreamKey?
    let errorDescription: String?

    static func coalesced() -> SyncRunResult {
        SyncRunResult(
            status: .coalesced,
            attemptedStreamCount: 0,
            completedStreamCount: 0,
            failedStreamKey: nil,
            errorDescription: nil
        )
    }

    static func skippedNoSession() -> SyncRunResult {
        SyncRunResult(
            status: .skippedNoSession,
            attemptedStreamCount: 0,
            completedStreamCount: 0,
            failedStreamKey: nil,
            errorDescription: nil
        )
    }

    static func skippedInterval() -> SyncRunResult {
        SyncRunResult(
            status: .skippedInterval,
            attemptedStreamCount: 0,
            completedStreamCount: 0,
            failedStreamKey: nil,
            errorDescription: nil
        )
    }

    static func cancelled() -> SyncRunResult {
        SyncRunResult(
            status: .cancelled,
            attemptedStreamCount: 0,
            completedStreamCount: 0,
            failedStreamKey: nil,
            errorDescription: nil
        )
    }
}
