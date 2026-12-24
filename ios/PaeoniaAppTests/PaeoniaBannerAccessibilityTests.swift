import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaBackend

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

    @Test func signingOutKeepsTheSessionEndedNoticeAndDropsWaitingClockAdvice() {
        let center = PaeoniaBannerCenter()
        let error = PaeoniaBannerContent.error(message: "Session ended")
        center.show(error, for: .sessionEnded)
        center.showClockWarning("Check the clock")
        center.resetForSessionChange(signedOut: true)
        #expect(center.content == error)
        center.dismiss()
        #expect(center.content == nil)
    }

    @Test func signingOutWhileReadingClockAdviceDoesNotRevealWaitingNews() {
        let center = PaeoniaBannerCenter()
        center.showClockWarning("Check the clock")
        center.showNews(.info(message: "News"))
        center.resetForSessionChange(signedOut: true)
        #expect(center.content == nil)
    }

    @Test(arguments: [false, true])
    func accountChangeDropsVisibleAndQueuedPreviews(queued: Bool) {
        let center = PaeoniaBannerCenter()
        if queued { center.show(EncryptionAccessIssue.offline.banner) }
        center.showNews(.info(message: "Private reply", action: {}))
        center.resetForSessionChange(signedOut: false)
        #expect(center.content == nil)
        center.networkRestored()
        center.dismiss()
        #expect(center.content == nil)
    }

    @Test(arguments: [false, true])
    func reconnectReleasesOnlyNewsThatIsStillCurrent(read: Bool) {
        let center = PaeoniaBannerCenter(isVoiceOverRunning: { true })
        center.show(EncryptionAccessIssue.offline.banner)
        var reply = PaeoniaBannerContent.info(message: "Reply", action: {})
        reply.chat = .couple
        center.showNews(reply)
        if read { center.dismiss(announcing: .couple) }
        center.networkRestored()
        #expect(center.content == (read ? nil : reply))
    }

    @Test func foregroundWhileOfflineKeepsTheWarningUntilThePathRecovers() async {
        let (paths, updates) = AsyncStream.makeStream(of: NetworkPathSnapshot.self)
        defer { updates.finish() }
        let signal = NetworkReconnectSignal(paths: { paths })
        var retries = signal.reconnects().makeAsyncIterator()
        let center = PaeoniaBannerCenter(network: signal)
        let warning = EncryptionAccessIssue.offline.banner
        center.show(warning)
        updates.yield(.init(isOnline: false, route: []))
        signal.notifyForegrounded()
        _ = await retries.next()
        await Task.yield()
        #expect(center.content == warning)
        updates.yield(.init(isOnline: true, route: ["en0"]))
        let dismissed = await waitUntil { center.content == nil }
        #expect(dismissed)
    }

    @Test func losingEncryptionAccessDropsThePreviewBeforeReconnection() {
        let center = PaeoniaBannerCenter()
        let warning = EncryptionAccessIssue.offline.banner
        center.show(warning)
        center.showNews(.info(message: "Private reply", action: {}))
        center.clearPartnerBanners()
        #expect(center.content == warning)
        center.networkRestored()
        #expect(center.content == nil)
        center.show(.error(message: "Private visit"), for: .partnerContent)
        center.clearPartnerBanners()
        #expect(center.content == nil)
        #expect(center.lastAcknowledgedID == nil)
    }

    /// A purge can make the client drop a check's reply, which reads as removal. The
    /// banner stays until dismissed, so the next check that succeeds must remove it.
    @Test func aCheckThatSucceedsClearsARemovalNotice() {
        let center = PaeoniaBannerCenter()
        let removed = EncryptionAccessIssue.revoked
        let notice = removed.banner
        center.show(notice, for: removed.bannerSource(needsConnection: false, phase: .unavailable))
        center.keysChecked(phase: .unavailable)
        #expect(center.content == notice)
        center.keysChecked(phase: .ready)
        #expect(center.content == nil)
    }

    @Test func recoveryOfAnOlderOperationCannotDismissANewerErrorWithTheSameText() {
        let center = PaeoniaBannerCenter()
        let offline = EncryptionAccessIssue.offline.banner
        center.show(offline, for: .pairingCode)
        let other = PaeoniaBannerContent.error(title: offline.title, message: offline.message)
        center.show(other, for: .paywallProducts)
        center.dismiss(for: .pairingCode)
        center.networkRestored()
        #expect(center.content == other)
    }

    @Test func reconnectKeepsAnUnconfirmedPurchaseAheadOfWaitingNews() {
        let center = PaeoniaBannerCenter()
        let pending = PaywallError.purchaseNotFinished(.offline)
        center.show(pending.bannerContent, for: pending.bannerSource)
        let news = PaeoniaBannerContent.info(message: "News")
        center.showNews(news)
        center.networkRestored()
        #expect(center.content?.message == PaywallError.purchaseNotFinished(.other).message)
        center.dismiss(for: .paywallPurchase)
        #expect(center.content == news)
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

    @Test func aHoldTakesTheBannerAwayAndKeepsNewOnesBack() {
        let center = PaeoniaBannerCenter()
        let flower = UUID()
        let refused = PaeoniaBannerContent.error(message: "Could not post")
        center.show(refused, for: .storyPost)
        center.hold(flower)
        #expect(center.visibleContent == nil)
        let reply = PaeoniaBannerContent.info(message: "Reply", action: {})
        center.showNews(reply)
        #expect(center.visibleContent == nil)
        center.release(flower)
        #expect(center.visibleContent == refused)
        center.dismiss()
        #expect(center.visibleContent == reply)
    }

    @Test func whatIsSettledDuringAHoldStaysAway() {
        let center = PaeoniaBannerCenter(isVoiceOverRunning: { false })
        let flower = UUID()
        func shownAfterwards(
            _ banner: PaeoniaBannerContent, for source: PaeoniaBannerSource? = nil, settle: () -> Void = {}
        ) -> PaeoniaBannerContent? {
            center.show(banner, for: source)
            center.hold(flower)
            settle()
            center.release(flower)
            return center.visibleContent
        }

        #expect(shownAfterwards(EncryptionAccessIssue.offline.banner, settle: center.networkRestored) == nil)
        #expect(shownAfterwards(.error(message: "Could not post"), for: .storyPost) {
            center.dismiss(for: .storyPost)
        } == nil)
        // The chat is closed, and the notice had its time.
        #expect(shownAfterwards(.error(message: "Could not load"), for: .chatLoad(.couple)) == nil)
        #expect(shownAfterwards(.info(message: "Saved")) == nil)
    }

    @Test func aNoticeFromDuringAHoldGetsItsTimeAfterwards() async throws {
        let center = PaeoniaBannerCenter(infoDuration: .milliseconds(1), isVoiceOverRunning: { false })
        let flower = UUID()
        let notice = PaeoniaBannerContent.info(message: "Saved")
        center.hold(flower)
        center.show(notice)
        try await Task.sleep(for: .milliseconds(40))
        center.release(flower)
        #expect(center.visibleContent == notice)
        let dismissed = await waitUntil { center.content == nil }
        #expect(dismissed)
    }

    @Test func aScreenThatLeavesLateDoesNotEndTheNextOnesHold() {
        let center = PaeoniaBannerCenter()
        let (old, new) = (UUID(), UUID())
        center.hold(old)
        center.hold(new)
        center.show(.error(message: "Could not save"))
        center.release(old)
        #expect(center.visibleContent == nil)
        center.release(new)
        #expect(center.visibleContent != nil)
    }
}
