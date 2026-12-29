import SwiftUI

/// A question's chat opened from Us. It slides in over Us, and going back returns there.
extension MainTabView {
    /// Today's chat, from the notes with both answers or the question's card.
    func openTodaysChatOverUs() {
        guard let today = dailyChallengeViewModel.snapshot.todayQuestion else { return }
        openChatOverUs(focusesNewest: false) { today }
    }

    /// The chat of the question that one day belongs to, scrolled to that day.
    func openChatOverUs(instanceID: UUID, questionID: UUID?) {
        openChatOverUs(focusesNewest: false) {
            await dailyChallengeViewModel.questionForChat(
                instanceID: instanceID, questionID: questionID, coupleID: identity.coupleID)
        }
    }

    /// A question's chat at its newest day.
    func openChatOverUs(questionID: UUID) {
        openChatOverUs(focusesNewest: true) { await questionForChat(questionID: questionID) }
    }

    /// Reads the chat from the phone and hides the tab bar, then pushes the chat, so it opens
    /// complete with nothing moving in after. Chats does the same (`DailyChallengeScreen.openChat`).
    private func openChatOverUs(
        focusesNewest: Bool, _ question: @escaping () async -> DailyChallengeQuestion?
    ) {
        guard !usChat.isOpening, usChat.question == nil else { return }
        usChat.isOpening = true
        Task {
            let question = await question()
            defer { usChat.isOpening = false }
            guard isUsInFront else { return }
            updateDailyChatBanner(for: question)
            guard let question else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { usChat.hidesTabBar = true }
            await dailyChallengeViewModel.prepareChat(for: question, focusesNewest: focusesNewest)
            await Task.yield()
            // The person can have gone to another tab from a notification meanwhile.
            guard isUsInFront else { return usChat.hidesTabBar = false }
            // One chat never stands open in both tabs.
            if dailyChatQuestion?.questionID == question.questionID { dailyChatQuestion = nil }
            usChat.question = question
        }
    }

    /// The person is still on Us itself, and not on You or the drawing over it.
    private var isUsInFront: Bool {
        selection.wrappedValue == .us && !models.youPage.isOpen && !widgetDrawingPresented.wrappedValue
    }

    /// Us with the question's chat pushed over it.
    func pushingUsChat(on home: some View) -> some View {
        @Bindable var chat = usChat
        models.dailyReply.openChat = openTodaysChatOverUs
        return home
            .modifier(TabBarRoomKept(isTabBarHidden: chat.hidesTabBar))
            .toolbarVisibility(chat.hidesTabBar ? .hidden : .automatic, for: .tabBar)
            .navigationDestination(item: $chat.question) { question in
                DailyQuestionChatPage(
                    question: question,
                    viewModel: dailyChallengeViewModel,
                    privacySafetyService: dependencies.settingsPrivacyService,
                    privacyOperationProvider: dependencies.settingsPrivacyOperationProvider,
                    onReportedAndLeft: actions.leftRelationship
                )
                .id(question.id)
            }
            .onChange(of: chat.question) { _, question in
                guard question == nil else { return }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { chat.hidesTabBar = false }
                Task { await dailyChallengeViewModel.keepReactionsFromClosedChat() }
            }
    }
}

/// The question's chat over Us.
@Observable
final class UsChatModel {
    var question: DailyChallengeQuestion?
    /// From just before the chat slides in until it is gone. Hiding the tab bar from the pushed chat
    /// instead would bring it back only after the back swipe ends.
    var hidesTabBar = false
    /// The chat is being read, so another tap waits for it.
    @ObservationIgnored var isOpening = false
}

/// Keeps the page's room at the bottom while the tab bar is gone, so Us stays still under the chat.
private struct TabBarRoomKept: ViewModifier {
    let isTabBarHidden: Bool
    /// The bar slides back over a moment, and its room grows with it. The page keeps its own until then.
    @State private var isBarReturning = false
    @State private var room: CGFloat = 0
    @State private var barRoom: CGFloat = 0

    private var keepsRoom: Bool { isTabBarHidden || isBarReturning }

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.bottom, keepsRoom ? room : 0)
            .ignoresSafeArea(.container, edges: keepsRoom ? .bottom : [])
            .transaction(value: keepsRoom) { $0.animation = nil }
            .background {
                Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { newRoom in
                    barRoom = newRoom
                    if !keepsRoom { room = newRoom }
                }
            }
            .task(id: isTabBarHidden) {
                if isTabBarHidden { return isBarReturning = true }
                guard isBarReturning else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                room = barRoom
                isBarReturning = false
            }
    }
}
