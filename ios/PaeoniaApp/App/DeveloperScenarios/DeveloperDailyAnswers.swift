#if DEBUG
  import Foundation

  nonisolated extension DailySubmitAnswerOperationPayload {
    func ownAnswerDetail(currentUserID: UUID) -> DailyQuestionAnswerDetail? {
      var text: String?
      var selectedUserID: UUID?
      var option: DailyAnswerOption?
      switch content {
      case let .text(body):
        text = body
      case let .partnerChoice(userID):
        selectedUserID = userID
      case let .textAndPartnerChoice(body, userID):
        text = body
        selectedUserID = userID
      case let .optionChoice(choice):
        option = choice
      case let .textAndOptionChoice(body, choice):
        text = body
        option = choice
      case .media, .textAndMedia:
        // Nothing is uploaded here, so a photo or voice answer stays sending and keeps
        // showing the copy saved on this phone.
        return nil
      }
      return DailyQuestionAnswerDetail(
        answerUserID: currentUserID,
        answerID: answerID,
        answeredAt: Date(),
        isOwnAnswer: true,
        canViewAnswer: true,
        textBody: text,
        selectedUserID: selectedUserID,
        mediaAssetIDs: [],
        selectedOption: option
      )
    }
  }

  nonisolated extension DailyChallengeQuestion {
    /// Today's unanswered question, with the partner writing an answer to it.
    func withPartnerWriting() -> DailyChallengeQuestion {
      guard isCurrentDay, !hasOwnAnswer else { return self }
      var question = self
      question.partnerHasDraft = true
      return question
    }

    func withLockedPartnerAnswer(_ partnerAnswer: DailyQuestionAnswerSummary) -> DailyChallengeQuestion {
      DailyChallengeQuestion(
        id: id,
        coupleDayID: coupleDayID,
        coupleID: coupleID,
        localDate: localDate,
        effectiveLocalDate: effectiveLocalDate,
        startsAt: startsAt,
        endsAt: endsAt,
        status: status,
        questionID: questionID,
        questionVersionID: questionVersionID,
        questionKey: questionKey,
        prompt: prompt,
        shortPrompt: shortPrompt,
        answerKinds: answerKinds,
        ownAnswer: ownAnswer,
        partnerAnswer: partnerAnswer,
        canViewPartnerAnswer: ownAnswer != nil,
        ownAnswerDetail: ownAnswerDetail,
        partnerAnswerDetail: nil,
        isCurrentDay: isCurrentDay
      )
    }

    func answered(
      with ownDetail: DailyQuestionAnswerDetail,
      partnerAnswer: DailyQuestionAnswerSummary?
    ) -> DailyChallengeQuestion {
      let partnerDetail = partnerAnswer.map { summary in
        DailyQuestionAnswerDetail(
          answerUserID: DeveloperScenarioFixture.partnerUserID,
          answerID: summary.id,
          answeredAt: summary.answeredAt,
          isOwnAnswer: false,
          canViewAnswer: true,
          textBody: "The lake walk when it started pouring and we just kept going.",
          selectedUserID: nil,
          mediaAssetIDs: []
        )
      }
      return DailyChallengeQuestion(
        id: id,
        coupleDayID: coupleDayID,
        coupleID: coupleID,
        localDate: localDate,
        effectiveLocalDate: effectiveLocalDate,
        startsAt: startsAt,
        endsAt: endsAt,
        status: status,
        questionID: questionID,
        questionVersionID: questionVersionID,
        questionKey: questionKey,
        prompt: prompt,
        shortPrompt: shortPrompt,
        answerKinds: answerKinds,
        ownAnswer: DailyQuestionAnswerSummary(id: ownDetail.answerID, answeredAt: ownDetail.answeredAt),
        partnerAnswer: partnerAnswer,
        canViewPartnerAnswer: partnerDetail != nil,
        ownAnswerDetail: ownDetail,
        partnerAnswerDetail: partnerDetail,
        isCurrentDay: isCurrentDay,
        hasSharedRound: partnerDetail != nil
      )
    }
  }
#endif
