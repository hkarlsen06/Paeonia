import Foundation

nonisolated struct DailyChallengeRemoteSnapshotRow: Codable, Equatable, Sendable {
    let questions: [DailyQuestionRow]
    let answerDetails: [DailyAnswerDetailRow]
    let streak: CoupleStreakRow?
    let generatedAt: Date
    var anchorTimeZoneID = "UTC"
    /// The couple day this snapshot is for, and when it ends. Both are nil when
    /// today has no couple day yet.
    var coupleDayID: UUID?
    var endsAt: Date?

    enum CodingKeys: String, CodingKey {
        case questions
        case answerDetails = "answer_details"
        case streak
        case generatedAt = "generated_at"
        case anchorTimeZoneID = "anchor_time_zone_id"
        case coupleDayID = "couple_day_id"
        case endsAt = "ends_at"
    }
}

nonisolated struct DailyQuestionRow: Codable, Equatable, Sendable {
    let coupleDayID: UUID
    let coupleID: UUID
    let localDate: String
    /// The backend's recorded date for the latest answer, in that day's anchor zone.
    /// The Chats timeline groups answer instants in the snapshot's shared zone instead.
    let effectiveLocalDate: String?
    let startsAt: Date
    let endsAt: Date
    let instanceID: UUID
    let instanceStatus: String
    let questionID: UUID
    let questionVersionID: UUID
    let questionKey: String
    let promptEN: String
    let shortPromptEN: String
    let promptNB: String
    let shortPromptNB: String
    let answerKinds: [DailyChallengeAnswerKind]
    let ownAnswerID: UUID?
    let ownAnsweredAt: Date?
    let partnerAnswerID: UUID?
    let partnerAnsweredAt: Date?
    let canViewPartnerAnswer: Bool
    /// False for carried-over unresolved exchanges from earlier days.
    let isCurrentDay: Bool
    /// When this user first saw the partner's answer, on any device. Nil until seen.
    var partnerAnswerSeenAt: Date?
    /// When the partner first saw this user's answer, for the read receipt on it.
    var ownAnswerSeenByPartnerAt: Date?
    /// How many earlier days this user answered the question, in this couple.
    var earlierRoundCount: Int?
    /// The couple-local date of the user's latest earlier answer to the question.
    var latestEarlierRoundLocalDate: String?
    /// Some day of the question has answers from both partners, so its chat can start.
    var chatAvailable: Bool?
    /// The topic of a topic question, nil for a daily question.
    var topicKey: String?
    /// The two options of a pick-one-of-two question, in both languages.
    var optionAEN: String?
    var optionBEN: String?
    var optionANB: String?
    var optionBNB: String?
    /// The partner has unsent work on this question on their phone. Today's rows only.
    var partnerHasDraft: Bool?
    /// The question the partner skipped to get this one. Today's rows only, nil when
    /// this user skipped or nobody did.
    var partnerSkippedInstanceID: UUID?

    enum CodingKeys: String, CodingKey {
        case coupleDayID = "couple_day_id"
        case coupleID = "couple_id"
        case localDate = "local_date"
        case effectiveLocalDate = "effective_local_date"
        case startsAt = "starts_at"
        case endsAt = "ends_at"
        case instanceID = "instance_id"
        case instanceStatus = "instance_status"
        case questionID = "question_id"
        case questionVersionID = "question_version_id"
        case questionKey = "question_key"
        case promptEN = "prompt_en"
        case shortPromptEN = "short_prompt_en"
        case promptNB = "prompt_nb"
        case shortPromptNB = "short_prompt_nb"
        case answerKinds = "answer_kinds"
        case ownAnswerID = "own_answer_id"
        case ownAnsweredAt = "own_answered_at"
        case partnerAnswerID = "partner_answer_id"
        case partnerAnsweredAt = "partner_answered_at"
        case canViewPartnerAnswer = "can_view_partner_answer"
        case isCurrentDay = "is_current_day"
        case partnerAnswerSeenAt = "partner_answer_seen_at"
        case ownAnswerSeenByPartnerAt = "own_answer_seen_by_partner_at"
        case earlierRoundCount = "earlier_round_count"
        case latestEarlierRoundLocalDate = "latest_earlier_round_local_date"
        case chatAvailable = "chat_available"
        case topicKey = "topic_key"
        case optionAEN = "option_a_en"
        case optionBEN = "option_b_en"
        case optionANB = "option_a_nb"
        case optionBNB = "option_b_nb"
        case partnerHasDraft = "partner_has_draft"
        case partnerSkippedInstanceID = "partner_skipped_instance_id"
    }

    func prompt(for locale: Locale) -> String {
        prefersNorwegian(locale) ? promptNB : promptEN
    }

    func shortPrompt(for locale: Locale) -> String {
        prefersNorwegian(locale) ? shortPromptNB : shortPromptEN
    }

    private func prefersNorwegian(_ locale: Locale) -> Bool {
        let languageCode = locale.language.languageCode?.identifier
        return languageCode == "nb" || languageCode == "no"
    }
}

nonisolated struct CoupleStreakRow: Codable, Equatable, Sendable {
    let currentCount: Int
    let longestCount: Int
    let lastQualifiedDate: String?
    let restoreAvailable: Bool
    let restorableCount: Int
    let restoreDeadline: Date?
    let currentUserContributedToday: Bool
    let partnerContributedToday: Bool
    let freezeAvailable: Bool
    let freezeReadyAt: Date?
    let freezeSavedStreak: Bool
    let nextActivityDeadlineAt: Date?
    let saveDeadline: Date?
    let savedOn: String?
    let restStartsAt: Date?
    let restEndsAt: Date?

    init(
        currentCount: Int,
        longestCount: Int,
        lastQualifiedDate: String?,
        restoreAvailable: Bool,
        restorableCount: Int,
        restoreDeadline: Date?,
        currentUserContributedToday: Bool = false,
        partnerContributedToday: Bool = false,
        freezeAvailable: Bool = false,
        freezeReadyAt: Date? = nil,
        freezeSavedStreak: Bool = false,
        nextActivityDeadlineAt: Date? = nil,
        saveDeadline: Date? = nil,
        savedOn: String? = nil,
        restStartsAt: Date? = nil,
        restEndsAt: Date? = nil
    ) {
        self.currentCount = currentCount
        self.longestCount = longestCount
        self.lastQualifiedDate = lastQualifiedDate
        self.restoreAvailable = restoreAvailable
        self.restorableCount = restorableCount
        self.restoreDeadline = restoreDeadline
        self.currentUserContributedToday = currentUserContributedToday
        self.partnerContributedToday = partnerContributedToday
        self.freezeAvailable = freezeAvailable
        self.freezeReadyAt = freezeReadyAt
        self.freezeSavedStreak = freezeSavedStreak
        self.nextActivityDeadlineAt = nextActivityDeadlineAt
        self.saveDeadline = saveDeadline
        self.savedOn = savedOn
        self.restStartsAt = restStartsAt
        self.restEndsAt = restEndsAt
    }

    enum CodingKeys: String, CodingKey {
        case currentCount = "current_count"
        case longestCount = "longest_count"
        case lastQualifiedDate = "last_qualified_date"
        case restoreAvailable = "restore_available"
        case restorableCount = "restorable_count"
        case restoreDeadline = "restore_deadline"
        case currentUserContributedToday = "current_user_contributed_today"
        case partnerContributedToday = "partner_contributed_today"
        case freezeAvailable = "freeze_available"
        case freezeReadyAt = "freeze_ready_at"
        case freezeSavedStreak = "freeze_saved_streak"
        case nextActivityDeadlineAt = "next_activity_deadline_at"
        case saveDeadline = "save_deadline"
        case savedOn = "saved_on"
        case restStartsAt = "rest_starts_at"
        case restEndsAt = "rest_ends_at"
    }

    private var rest: Range<Date>? {
        guard let restStartsAt, let restEndsAt, restStartsAt < restEndsAt else { return nil }
        return restStartsAt..<restEndsAt
    }

    var streak: CoupleStreak {
        CoupleStreak(
            currentCount: currentCount,
            longestCount: longestCount,
            lastQualifiedDate: lastQualifiedDate,
            restoreAvailable: restoreAvailable,
            restorableCount: restorableCount,
            restoreDeadline: restoreDeadline,
            currentUserContributedToday: currentUserContributedToday,
            partnerContributedToday: partnerContributedToday,
            freezeAvailable: freezeAvailable,
            freezeReadyAt: freezeReadyAt,
            freezeSavedStreak: freezeSavedStreak,
            endsAt: nextActivityDeadlineAt,
            saveDeadline: saveDeadline,
            savedOn: savedOn,
            rest: rest
        )
    }
}

nonisolated struct DailyAnswerDetailRow: Codable, Equatable, Sendable {
    let coupleDayID: UUID
    let instanceID: UUID
    let answerUserID: UUID
    let answerID: UUID
    let answeredAt: Date
    let isOwnAnswer: Bool
    let canViewAnswer: Bool
    let textBody: String?
    let selectedUserID: UUID?
    let mediaAssetIDs: [UUID]
    var selectedOption: DailyAnswerOption?
    var mediaAccessibilityText: String?

    enum CodingKeys: String, CodingKey {
        case coupleDayID = "couple_day_id"
        case instanceID = "instance_id"
        case answerUserID = "answer_user_id"
        case answerID = "answer_id"
        case answeredAt = "answered_at"
        case isOwnAnswer = "is_own_answer"
        case canViewAnswer = "can_view_answer"
        case textBody = "text_body"
        case selectedUserID = "selected_user_id"
        case mediaAssetIDs = "media_asset_ids"
        case selectedOption = "selected_option"
        case mediaAccessibilityText = "media_accessibility_text"
    }

    var detail: DailyQuestionAnswerDetail {
        DailyQuestionAnswerDetail(
            answerUserID: answerUserID,
            answerID: answerID,
            answeredAt: answeredAt,
            isOwnAnswer: isOwnAnswer,
            canViewAnswer: canViewAnswer,
            textBody: textBody,
            selectedUserID: selectedUserID,
            mediaAssetIDs: mediaAssetIDs,
            selectedOption: selectedOption,
            mediaAccessibilityText: mediaAccessibilityText
        )
    }
}

extension DailyChallengeRemoteSnapshotRow {
    /// Converts the raw row into a `DailyChallengeLoadResult` using exactly the
    /// same field mapping as `DailyChallengeService.makeResult`. Extracting
    /// this here lets both the live service and the local snapshot cache build
    /// domain objects through a single path — no risk of the two diverging.
    ///
    /// `nonisolated` so it can be called from any isolation context (actors, tasks,
    /// and the cache — which is not isolated).
    nonisolated func loadResult(
        currentUserID: UUID,
        locale: Locale = .current
    ) -> DailyChallengeLoadResult {
        DailyChallengeLoadResult(
            snapshot: DailyChallengeSnapshot.make(
                currentUserID: currentUserID,
                rows: questions,
                answerDetails: answerDetails,
                locale: locale,
                refreshedAt: generatedAt,
                anchorTimeZoneID: anchorTimeZoneID
            ),
            streak: streak?.streak ?? .none
        )
    }
}
