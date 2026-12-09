import Foundation
import Testing
@testable import PaeoniaApp

struct TodaysQuestionCheckTests {
    private let since = ContinuousClock.now
    private let today = "2026-11-15"

    private func check(
        visit: TodaysQuestionVisit? = nil,
        isAppReady: Bool = true,
        isIntroComplete: Bool = true,
        isHomeInFront: Bool = true,
        partnerHasAnswered: Bool = false,
        isCardLoaded: Bool = true,
        isAnswered: Bool = false,
        launchScreenGaveWay: Bool = false
    ) -> TodaysQuestionCheck {
        TodaysQuestionCheck(
            visit: visit ?? .ready(since: since),
            isAppReady: isAppReady,
            isIntroComplete: isIntroComplete,
            isHomeInFront: isHomeInFront,
            openable: isCardLoaded && !isAnswered
                ? TodaysQuestionCheck.Openable(day: today, partnerHasAnswered: partnerHasAnswered)
                : nil,
            isCardLoading: !isCardLoaded,
            launchScreenGaveWay: launchScreenGaveWay
        )
    }

    @Test func firstOpeningOfTheDayOpensInPlaceOnceTheLaunchScreenFades() {
        let yesterday = TodaysQuestionOpening(day: "2026-11-14", partnerHadAnswered: true)

        #expect(check(visit: .starting).action(lastOpening: yesterday, now: since) == .startWindow)
        #expect(
            check(isIntroComplete: false).action(lastOpening: yesterday, now: since) == .openInPlace
        )
        #expect(check().action(lastOpening: nil, now: since) == .openInPlace)
    }

    @Test func firstOpeningWaitsForTheCardWithinTheWindow() {
        let deadline = since + TodaysQuestionCheck.window

        #expect(check(isCardLoaded: false).action(lastOpening: nil, now: since) == .wait(until: deadline))
        #expect(check().action(lastOpening: nil, now: deadline) == .decide)
    }

    @Test func secondOpeningWaitsForThePartnersAnswerAndZoomsOnceHomeIsAtRest() {
        let openedToday = TodaysQuestionOpening(day: today, partnerHadAnswered: false)
        let deadline = since + TodaysQuestionCheck.window

        #expect(check().action(lastOpening: openedToday, now: since) == .wait(until: deadline))
        #expect(
            check(isIntroComplete: false, partnerHasAnswered: true)
                .action(lastOpening: openedToday, now: since) == .wait(until: deadline)
        )
        #expect(check(partnerHasAnswered: true).action(lastOpening: openedToday, now: since) == .openWithZoom)

        let openedAfterPartner = TodaysQuestionOpening(day: today, partnerHadAnswered: true)
        #expect(
            check(partnerHasAnswered: true).action(lastOpening: openedAfterPartner, now: since)
                == .wait(until: deadline)
        )
    }

    @Test func theLaunchScreenWaitsOnlyWhileTheFirstOpeningMayStillOpenInPlace() {
        let yesterday = TodaysQuestionOpening(day: "2026-11-14", partnerHadAnswered: false)
        let openedToday = TodaysQuestionOpening(day: today, partnerHadAnswered: false)

        #expect(check(visit: .starting, isAppReady: false).mayOpenInPlace(lastOpening: yesterday, now: since))
        #expect(check(isAppReady: false).mayOpenInPlace(lastOpening: yesterday, now: since))
        #expect(check(isCardLoaded: false).mayOpenInPlace(lastOpening: openedToday, now: since))
        #expect(check().mayOpenInPlace(lastOpening: yesterday, now: since))
        #expect(check().mayOpenInPlace(lastOpening: nil, now: since))

        #expect(!check().mayOpenInPlace(lastOpening: openedToday, now: since))
        #expect(!check(partnerHasAnswered: true).mayOpenInPlace(lastOpening: openedToday, now: since))
        #expect(!check(isAnswered: true).mayOpenInPlace(lastOpening: yesterday, now: since))
        #expect(!check(isHomeInFront: false).mayOpenInPlace(lastOpening: yesterday, now: since))
        #expect(!check(visit: .opened).mayOpenInPlace(lastOpening: nil, now: since))
        #expect(!check(visit: .decided).mayOpenInPlace(lastOpening: nil, now: since))
        #expect(!check(isCardLoaded: false).mayOpenInPlace(
            lastOpening: yesterday, now: since + TodaysQuestionCheck.launchScreenWait
        ))
        #expect(!check(launchScreenGaveWay: true).mayOpenInPlace(lastOpening: yesterday, now: since))
    }

    @Test func firstOpeningNeverOpensOverHomeOnceTheLaunchScreenGaveWay() {
        let yesterday = TodaysQuestionOpening(day: "2026-11-14", partnerHadAnswered: false)
        let openedToday = TodaysQuestionOpening(day: today, partnerHadAnswered: false)

        #expect(check(launchScreenGaveWay: true).action(lastOpening: yesterday, now: since) == .decide)
        #expect(
            check(partnerHasAnswered: true, launchScreenGaveWay: true)
                .action(lastOpening: openedToday, now: since) == .openWithZoom
        )
    }

    @Test func nothingOpensWhileLockedOrAwayFromHome() {
        #expect(check(visit: .starting, isAppReady: false).action(lastOpening: nil, now: since) == .none)
        #expect(check(isAppReady: false).action(lastOpening: nil, now: since) == .none)
        #expect(check(isHomeInFront: false).action(lastOpening: nil, now: since) == .decide)
    }

    @Test func aDestinationInTheVisitDecidesItAndClosesTheQuestionItOpened() {
        #expect(check(visit: .opened).action(lastOpening: nil, now: since) == .none)
        #expect(check(visit: .decided).action(lastOpening: nil, now: since) == .none)

        #expect(TodaysQuestionVisit.opened.destinationClosesQuestion(opensTodaysQuestion: false))
        #expect(!TodaysQuestionVisit.opened.destinationClosesQuestion(opensTodaysQuestion: true))
        #expect(!TodaysQuestionVisit.starting.destinationClosesQuestion(opensTodaysQuestion: false))
        #expect(!TodaysQuestionVisit.ready(since: since).destinationClosesQuestion(opensTodaysQuestion: false))
    }
}
