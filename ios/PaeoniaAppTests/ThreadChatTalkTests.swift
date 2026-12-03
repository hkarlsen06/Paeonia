import Foundation
import Testing
@testable import PaeoniaApp

/// What an ask to talk's row says, on the reader's own calendar.
struct ThreadChatTalkTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .current
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        let parts = DateComponents(year: 2_026, month: 12, day: day, hour: hour, minute: minute)
        return calendar.date(from: parts) ?? .distantPast
    }

    private func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    @Test func aTonightAnswerForTheNextMorningSaysTomorrow() {
        let askedAt = date(3, 21)
        let morning = date(4, 8)
        let talk = ThreadChatTalk(
            state: .answered, expiresAt: date(3, 23), answer: .tonight, plannedFor: morning)
        #expect(talk.title(
            isFromCurrentUser: true, partnerName: "Robin", askedAt: askedAt, now: date(5, 9), calendar: calendar
        ) == String(localized: .callsTalkRowPlannedTomorrow(time(morning))))

        let evening = date(3, 22)
        let sameDay = ThreadChatTalk(
            state: .answered, expiresAt: date(3, 23), answer: .tonight, plannedFor: evening)
        #expect(sameDay.title(isFromCurrentUser: true, partnerName: "Robin", askedAt: askedAt, calendar: calendar)
            == String(localized: .callsTalkRowPlanned(time(evening))))
    }

    @Test func anAskWaitingForTheMorningCountsAndOffersAnswersOnlyFromThen() {
        let morning = date(4, 7)
        let talk = ThreadChatTalk(state: .asked, expiresAt: date(4, 9), deliverAt: morning)
        #expect(talk.waits(at: date(3, 23)))
        #expect(!talk.waits(at: morning))
        #expect(talk.title(isFromCurrentUser: false, partnerName: "Robin", askedAt: date(3, 23), now: date(3, 23))
            == String(localized: .callsTalkRowWaiting("Robin", time(morning))))
        // A "Tonight" answer the morning the ask reached the partner is that day.
        let answered = ThreadChatTalk(
            state: .answered, expiresAt: date(4, 9), answer: .tonight, plannedFor: date(4, 20), deliverAt: morning)
        #expect(answered.title(isFromCurrentUser: true, partnerName: "Robin", askedAt: date(3, 23), calendar: calendar)
            == String(localized: .callsTalkRowPlanned(time(date(4, 20)))))
    }
}
