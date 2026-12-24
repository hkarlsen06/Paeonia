import Foundation

extension DailyChallengeQuestion {
    /// Builds the domain questions from the backend read-model rows and the matching
    /// answer detail rows. Shared by today's snapshot and the Questions history, so
    /// both surfaces map rows the same way: shuffled instances are dropped and answer
    /// details are attached by answer id. The caller decides how to slice or group the
    /// result.
    ///
    /// `nonisolated` so the nonisolated `DailyChallengeSnapshot.make` and the
    /// `DailyChallengeService` actor can both build questions off the main
    /// actor (an extension doesn't inherit the type's `nonisolated` by default).
    nonisolated static func list(
        rows: [DailyQuestionRow],
        answerDetails: [DailyAnswerDetailRow],
        locale: Locale = .current
    ) -> [DailyChallengeQuestion] {
        let detailsByAnswerID = Dictionary(
            answerDetails.map { ($0.answerID, $0.detail) },
            uniquingKeysWith: { first, _ in first }
        )

        return list(rows: rows, detailsByAnswerID: detailsByAnswerID, locale: locale)
    }

    nonisolated static func list(
        rows: [DailyQuestionRow],
        detailsByAnswerID: [UUID: DailyQuestionAnswerDetail],
        locale: Locale = .current
    ) -> [DailyChallengeQuestion] {
        rows
            .filter { DailyQuestionInstanceStatus(rawValue: $0.instanceStatus) != .shuffled }
            .map {
                DailyChallengeQuestion(
                    row: $0,
                    detailsByAnswerID: detailsByAnswerID,
                    locale: locale
                )
            }
    }

    private nonisolated init(
        row: DailyQuestionRow,
        detailsByAnswerID: [UUID: DailyQuestionAnswerDetail],
        locale: Locale
    ) {
        let options = row.options(for: locale)
        // The row only names an answer. Who wrote it was checked when it was opened
        // (`DailyProtection`), so an answer never fills the other person's place.
        let ownAnswer = row.ownAnswerID.flatMap { detailsByAnswerID[$0] }.flatMap { $0.isOwnAnswer ? $0 : nil }
        let partnerAnswer = row.partnerAnswerID.flatMap { detailsByAnswerID[$0] }.flatMap { $0.isOwnAnswer ? nil : $0 }
        self.init(
            id: row.instanceID,
            coupleDayID: row.coupleDayID,
            coupleID: row.coupleID,
            localDate: row.localDate,
            effectiveLocalDate: row.effectiveLocalDate ?? row.localDate,
            startsAt: row.startsAt,
            endsAt: row.endsAt,
            status: DailyQuestionInstanceStatus(rawValue: row.instanceStatus),
            questionID: row.questionID,
            questionVersionID: row.questionVersionID,
            questionKey: row.questionKey,
            prompt: row.prompt(for: locale),
            shortPrompt: row.shortPrompt(for: locale),
            answerKinds: row.answerKinds,
            ownAnswer: row.ownAnswerSummary,
            partnerAnswer: row.partnerAnswerSummary,
            canViewPartnerAnswer: row.canViewPartnerAnswer,
            ownAnswerDetail: ownAnswer?.labelingPick(with: options),
            partnerAnswerDetail: partnerAnswer?.labelingPick(with: options),
            isCurrentDay: row.isCurrentDay,
            partnerAnswerSeenAt: row.partnerAnswerSeenAt,
            ownAnswerSeenByPartnerAt: row.ownAnswerSeenByPartnerAt,
            earlierRoundCount: row.earlierRoundCount ?? 0,
            latestEarlierRoundLocalDate: row.latestEarlierRoundLocalDate,
            hasSharedRound: row.chatAvailable ?? false,
            topicKey: row.topicKey,
            options: options,
            partnerHasDraft: row.partnerHasDraft ?? false,
            partnerSkippedInstanceID: row.partnerSkippedInstanceID
        )
    }
}

private extension DailyQuestionRow {
    nonisolated var ownAnswerSummary: DailyQuestionAnswerSummary? {
        ownAnswerID.map { DailyQuestionAnswerSummary(id: $0, answeredAt: ownAnsweredAt ?? startsAt) }
    }

    nonisolated var partnerAnswerSummary: DailyQuestionAnswerSummary? {
        partnerAnswerID.map { DailyQuestionAnswerSummary(id: $0, answeredAt: partnerAnsweredAt ?? startsAt) }
    }
}
