import SwiftUI

/// Paeonia in iOS's share menu (`Features/ShareMenu`).
extension MainTabView {
    /// These tabs show only for a couple with a subscription, so the share menu is open to nobody else.
    func followingShareMenu(on content: some View) -> some View {
        content.modifier(ShareMenuFollowing(
            stories: storiesViewModel, recentQuestions: recentQuestions(with:),
            history: { dailyChallengeViewModel.makeHistoryViewModel() }))
    }
}

private struct ShareMenuFollowing: ViewModifier {
    let stories: StoriesViewModel
    let recentQuestions: ([DailyChallengeQuestion]) -> [CameraQuestion]
    let history: () -> DailyChallengeHistoryViewModel

    @Environment(\.scenePhase) private var scenePhase
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @State private var startsApp = Self.iOSStartsApp
    /// Earlier days, when what the phone holds has fewer questions than the list shows.
    @State private var earlier: [DailyChallengeQuestion] = []
    /// From when this account's tabs came up. A sign-out or a breakup since then keeps the door closed.
    @State private var opening: (account: CameraSender.Account, token: LocalPrivacyWriteGuard.Token)?

    private struct Door: Equatable {
        let account: CameraSender.Account?
        let questions: [CameraQuestion]
        let startsApp: Bool
    }

    private struct Inbox: Equatable {
        let account: CameraSender.Account?
        let isActive: Bool
    }

    private static var iOSStartsApp: Bool { UIApplication.shared.backgroundRefreshStatus == .available }

    private var account: CameraSender.Account? {
        #if DEBUG
        // Developer scenarios keep nothing outside the app.
        if DeveloperScenarioLaunch.destination() != .production { return nil }
        #endif
        return stories.account
    }

    func body(content: Content) -> some View {
        let questions = recentQuestions(earlier)
        content
            .task(id: Door(account: account, questions: questions, startsApp: startsApp)) {
                guard let account else { return }
                if opening?.account != account {
                    opening = (account, LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: account.userID))
                }
                guard let token = opening?.token else { return }
                await ShareMenuStore.live.open(for: account, questions: questions, startsApp: startsApp, token: token)
            }
            .task(id: account) {
                earlier = []
                // Nothing on screen needs it, so it waits until the app has opened.
                guard account != nil, (try? await Task.sleep(for: .seconds(10))) != nil,
                      recentQuestions([]).count < CameraQuestion.shownCount else { return }
                let history = history()
                await history.load()
                if !Task.isCancelled { earlier = history.questions }
            }
            .task(id: Inbox(account: account, isActive: scenePhase == .active)) {
                guard scenePhase == .active, let account else { return }
                startsApp = Self.iOSStartsApp
                await takeIn(for: account)
                for await _ in ShareFolder.handedOver { await takeIn(for: account) }
            }
            .task(id: Inbox(account: account, isActive: scenePhase == .active)) {
                // One that the app closed in the middle of waits until now, so it never keeps Paeonia from opening.
                guard scenePhase == .active, let account, (try? await Task.sleep(for: .seconds(10))) != nil
                else { return }
                await takeIn(for: account, hasSettled: true)
            }
    }

    private func takeIn(for account: CameraSender.Account, hasSettled: Bool = false) async {
        if await ShareInbox.shared.takeIn(for: account, hasSettled: hasSettled) { await stories.syncNow() }
        guard scenePhase == .active, ShareMenuStore.live.folder?.takeLost() == true else { return }
        bannerCenter.show(.error(message: String(localized: .shareMenuNotSentMessage), timing: .untilDismissed))
    }
}
