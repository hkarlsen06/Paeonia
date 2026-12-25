import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

struct DailyChallengeHistoryTests {
    private static let day3 = "2026-06-27"

    /// A row the user answered on `localDate`, at `answeredAt`.
    private func answeredOwnRow(
        localDate: String,
        answeredAt: Date,
        ownAnswerID: UUID = UUID()
    ) -> DailyQuestionRow {
        dailyQuestionRow(
            coupleDayID: UUID(),
            localDate: localDate,
            ownAnswerID: ownAnswerID,
            ownAnsweredAt: answeredAt
        )
    }

    private func historyQuestions(
        _ rows: [DailyQuestionRow],
        details: [DailyAnswerDetailRow] = []
    ) -> [DailyChallengeQuestion] {
        DailyChallengeQuestion.list(
            rows: rows,
            answerDetails: details,
            locale: Locale(identifier: "en_US")
        )
    }

    /// Nothing signs which answer a row puts where. Who wrote an answer is checked when it opens.
    @Test func anAnswerNeverFillsTheOtherPersonsPlace() {
        let mine = UUID()
        let theirs = UUID()
        let details = [
            dailyAnswerDetail(answerID: mine, isOwnAnswer: true, textBody: "Mine"),
            dailyAnswerDetail(
                answerUserID: TestDailyChallengeIDs.partnerUser, answerID: theirs, isOwnAnswer: false,
                textBody: "Theirs"
            ),
        ]
        let questions = historyQuestions([
            dailyQuestionRow(ownAnswerID: theirs, partnerAnswerID: mine, canViewPartnerAnswer: true),
            dailyQuestionRow(ownAnswerID: mine, partnerAnswerID: theirs, canViewPartnerAnswer: true),
        ], details: details)

        #expect(questions[0].ownAnswerDetail == nil)
        #expect(questions[0].partnerAnswerDetail == nil)
        #expect(questions[1].ownAnswerDetail?.textBody == "Mine")
        #expect(questions[1].partnerAnswerDetail?.textBody == "Theirs")
    }

    @Test func theLatestAnswerDateIsTheLaterOfBothAnswers() {
        let early = TestDailyChallengeIDs.answerDate
        let late = early.addingTimeInterval(3_600)
        let questions = historyQuestions([
            dailyQuestionRow(
                localDate: Self.day3,
                ownAnswerID: UUID(),
                ownAnsweredAt: early,
                partnerAnswerID: UUID(),
                partnerAnsweredAt: late,
                canViewPartnerAnswer: true
            ),
        ])

        #expect(questions.map(\.latestAnswerDate) == [late])
    }

    @Test func parsesLocalDateToUTCMidnight() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let expected = calendar.date(from: DateComponents(year: 2_026, month: 6, day: 27))

        #expect(MemoryTimeline.parseLocalDate("2026-06-27") == expected)
        #expect(MemoryTimeline.parseLocalDate("not-a-date") == nil)
    }

    @Test func serviceLoadHistoryAttachesEachAnswersDetail() async throws {
        let ownAnswerID = UUID()
        let gateway = RecordingDailyChallengeReadGateway(
            rows: [],
            historyRows: [
                answeredOwnRow(
                    localDate: Self.day3,
                    answeredAt: TestDailyChallengeIDs.answerDate,
                    ownAnswerID: ownAnswerID
                ),
            ],
            historyDetails: [
                dailyAnswerDetail(answerID: ownAnswerID, isOwnAnswer: true, textBody: "A quiet morning together"),
            ]
        )
        let service = DailyChallengeService(gateway: gateway, locale: Locale(identifier: "en_US"))

        let questions = try await service.loadHistory(currentUserID: TestDailyChallengeIDs.currentUser)

        #expect(questions.count == 1)
        #expect(questions.first?.ownAnswerDetail?.textBody == "A quiet morning together")
    }

    @MainActor
    @Test func viewModelReloadFailureKeepsContentAndShowsBanner() async {
        let service = RecordingDailyChallengeService(
            snapshots: [],
            historyQuestions: historyQuestions([
                answeredOwnRow(localDate: Self.day3, answeredAt: TestDailyChallengeIDs.answerDate),
            ]),
            historyReloadError: URLError(.timedOut)
        )
        let viewModel = DailyChallengeHistoryViewModel(
            service: service,
            currentUserID: TestDailyChallengeIDs.currentUser
        )

        await viewModel.load()
        await viewModel.load()

        guard case let .content(questions) = viewModel.state else {
            Issue.record("Expected content to remain after a failed reload, got \(viewModel.state)")
            return
        }
        #expect(questions.count == 1)
        #expect(viewModel.notice == .loadFailed(.other))
    }
}
