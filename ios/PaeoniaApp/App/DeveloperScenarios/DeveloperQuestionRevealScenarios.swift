#if DEBUG
  import SwiftUI

  /// A "who is more likely" question's chat opening on Robin's new answer, so the reveal
  /// and the pick card play. Robin opens the page while the reveal plays, so Read lands on
  /// Alex's answer mid-reveal, as it does when both are on the page at once.
  nonisolated extension DeveloperScenario {
    static let questionReveal: [DeveloperScenario] = [questionChatRevealPick]

    static let questionChatRevealPick = DeveloperScenario(
      "question-chat-reveal-pick", "Questions · chat reveals a who-is-more-likely pick",
      "Each picked themselves. Robin's answer plays its reveal, then the pick card shows", .questions
    ) { _ in DeveloperQuestionRevealScreen() }
  }

  struct DeveloperQuestionRevealScreen: View {
    /// When Robin opens the page, counted from the chat showing.
    private static let partnerReadsAfter: Duration = .seconds(1.2)

    @State private var viewModel: ThreadChatViewModel?
    @State private var question = Self.makeQuestion(seenByPartner: false)

    var body: some View {
      NavigationStack {
        if let viewModel {
          ThreadChatView(viewModel: viewModel, question: question, participants: DeveloperCallFixture.participants)
            .task {
              try? await Task.sleep(for: Self.partnerReadsAfter)
              question = Self.makeQuestion(seenByPartner: true)
            }
        }
      }
      .task {
        let model = ThreadChatViewModel(
          question: question, participants: DeveloperCallFixture.participants, service: EmptyThreadChatService()
        )
        model.revealsPartnerAnswer = true
        await model.prepare()
        viewModel = model
      }
    }

    private static let questionID = UUID(uuidString: "5e1ec700-0000-4000-8000-000000000001") ?? UUID()
    private static let ownAnswerID = UUID(uuidString: "5e1ec700-0000-4000-8000-000000000002") ?? UUID()
    private static let partnerAnswerID = UUID(uuidString: "5e1ec700-0000-4000-8000-000000000003") ?? UUID()
    private static let startsAt = Date.now.addingTimeInterval(-3_600)

    private static func makeQuestion(seenByPartner: Bool) -> DailyChallengeQuestion {
      let alex = DeveloperScenarioFixture.currentUserID
      let robin = DeveloperScenarioFixture.partnerUserID
      let ownAt = startsAt.addingTimeInterval(600)
      let partnerAt = startsAt.addingTimeInterval(1_200)
      func detail(_ id: UUID, by user: UUID, at date: Date, picks pick: UUID) -> DailyQuestionAnswerDetail {
        DailyQuestionAnswerDetail(
          answerUserID: user, answerID: id, answeredAt: date, isOwnAnswer: user == alex, canViewAnswer: true,
          textBody: nil, selectedUserID: pick, mediaAssetIDs: []
        )
      }
      return DailyChallengeQuestion(
        id: questionID, coupleDayID: questionID, coupleID: DeveloperScenarioFixture.coupleID,
        localDate: "2026-07-16", effectiveLocalDate: "2026-07-16",
        startsAt: startsAt, endsAt: startsAt.addingTimeInterval(86_400), status: .active,
        questionID: questionID, questionVersionID: questionID, questionKey: "developer_zombie_question",
        prompt: "Which of you would last longest in a zombie film, and what would the plan be?",
        shortPrompt: "Last in a zombie film", answerKinds: [.partnerChoice],
        ownAnswer: DailyQuestionAnswerSummary(id: ownAnswerID, answeredAt: ownAt),
        partnerAnswer: DailyQuestionAnswerSummary(id: partnerAnswerID, answeredAt: partnerAt),
        canViewPartnerAnswer: true,
        ownAnswerDetail: detail(ownAnswerID, by: alex, at: ownAt, picks: alex),
        partnerAnswerDetail: detail(partnerAnswerID, by: robin, at: partnerAt, picks: robin),
        isCurrentDay: true,
        ownAnswerSeenByPartnerAt: seenByPartner ? .now : nil
      )
    }
  }
#endif
