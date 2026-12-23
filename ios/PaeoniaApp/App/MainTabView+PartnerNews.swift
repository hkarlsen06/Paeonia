import SwiftUI

/// Tells what the partner does while the app is open from the feeds that are always live, so the news
/// doesn't depend on a push, which never reaches the app while notifications are off. The router puts it
/// in the partner's avatar or a banner, and drops the push that says the same.
///
/// An isolated observer scope, so these updates never re-evaluate `MainTabView.body`.
struct MainTabPartnerNewsObserver: View {
    let dailyChallengeViewModel: DailyChallengeViewModel
    let mail: MailViewModel
    let storiesViewModel: StoriesViewModel
    let partnerUserID: UUID?
    let visibleChatSubject: ThreadChatSubject?
    let isActive: Bool
    /// When this person last came to the app. What happened before is not news.
    let startedAt: Date

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: dailyChallengeViewModel.snapshot.questions) { old, new in
                let news = PartnerNews.answers(
                    from: old, to: new, since: startedAt, isSending: dailyChallengeViewModel.isSending)
                if isActive, let open = new.first(where: { visibleChatSubject == .question($0.questionID) }),
                   open.hasPartnerAnswer {
                    PaeoniaNotificationRouter.shared.markTold([.dailyAnswer(instanceID: open.id)])
                }
                tell(news, isOnScreen: false)
            }
            .onChange(of: mail.waiting) { old, new in
                tell(PartnerNews.lettersArrived(from: old, to: new, since: startedAt), isOnScreen: shows(.received))
            }
            .onChange(of: mail.snapshot.sent.letters) { old, new in
                tell(PartnerNews.lettersOpened(from: old, to: new, since: startedAt), isOnScreen: shows(.sent))
            }
            .onChange(of: storiesViewModel.stories) { old, new in
                tell(PartnerNews.stories(from: old, to: new, by: partnerUserID, since: startedAt), isOnScreen: false)
            }
    }

    /// The mailbox is open on `tab`, with no letter over it.
    private func shows(_ tab: MailboxTab) -> Bool {
        mail.presentation.map { $0.tab == tab && $0.path.isEmpty } ?? false
    }

    /// While the app isn't active, the push still tells it.
    private func tell(_ news: [PaeoniaForegroundNotice], isOnScreen: Bool) {
        guard isActive else { return }
        let router = PaeoniaNotificationRouter.shared
        for notice in news {
            if isOnScreen { router.markTold(notice.events) } else { router.presentForegroundNotice(notice) }
        }
    }
}
