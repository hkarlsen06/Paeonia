import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PaeoniaBannerAccessibilityTests {
    @Test func rootHostDoesNotCoverTheFrontmostPresentation() {
        let center = PaeoniaBannerCenter()
        let root = UUID()
        let tabs = UUID()
        let sheet = UUID()
        center.registerHost(tabs)
        center.registerHost(sheet)
        center.registerHost(root, isRoot: true)
        #expect(center.isActiveHost(sheet))
        center.unregisterHost(sheet)
        #expect(center.isActiveHost(tabs))
        center.unregisterHost(tabs)
        #expect(center.isActiveHost(root))
    }

    @Test(arguments: [false, true])
    func clockAdviceSurvivesTheSendErrorInEitherOrder(adviceFirst: Bool) {
        let center = PaeoniaBannerCenter()
        let retry = PaeoniaBannerContent(style: .error, message: "Retry", action: {})
        let news = PaeoniaBannerContent.info(message: "News")
        if adviceFirst { center.showClockWarning("Check the clock") }
        center.show(retry)
        if !adviceFirst { center.showClockWarning("Check the clock") }
        center.showNews(news)
        #expect(center.content == retry)
        center.dismiss()
        #expect(center.content?.message == "Check the clock")
        let warningID = center.content?.id
        center.showClockWarning("Check the clock")
        #expect(center.content?.id == warningID)
        center.dismiss()
        #expect(center.content == news)
    }

    @Test func changingAccountsDropsWaitingClockAdvice() {
        let center = PaeoniaBannerCenter()
        let error = PaeoniaBannerContent.error(message: "Failed")
        center.show(error)
        center.showClockWarning("Check the clock")
        center.clearClockWarningForSessionChange()
        #expect(center.content == error)
        center.dismiss()
        #expect(center.content == nil)
    }

    @Test func signingOutWhileReadingClockAdviceDoesNotRevealWaitingNews() {
        let center = PaeoniaBannerCenter()
        center.showClockWarning("Check the clock")
        center.showNews(.info(message: "News"))
        center.clearClockWarningForSessionChange()
        #expect(center.content == nil)
    }

    @Test func errorRemainsUntilDismissedWithoutATimeLimit() async throws {
        let center = PaeoniaBannerCenter(infoDuration: .milliseconds(1), isVoiceOverRunning: { false })
        let error = PaeoniaBannerContent.error(message: "Could not save")
        center.show(error)
        try await Task.sleep(for: .milliseconds(40))
        #expect(center.content?.id == error.id)
        center.dismiss()
        #expect(center.content == nil)
    }

    @Test func actionableNoticeRemainsAvailableForSlowInput() async throws {
        let center = PaeoniaBannerCenter(infoDuration: .milliseconds(1), isVoiceOverRunning: { false })
        let notice = PaeoniaBannerContent.info(message: "Open the reply", isTappable: true)
        center.show(notice)
        try await Task.sleep(for: .milliseconds(40))
        #expect(center.content?.id == notice.id)
    }

    @Test func nonActionableNoticeStillDismisses() async throws {
        let center = PaeoniaBannerCenter(infoDuration: .milliseconds(1), isVoiceOverRunning: { false })
        center.show(.info(message: "Saved"))
        try await Task.sleep(for: .milliseconds(40))
        #expect(center.content == nil)
    }
}
