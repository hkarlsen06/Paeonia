import SwiftUI

/// The camera tab in the middle of the bar (`Features/Camera`).
extension MainTabView {
    var cameraTabModel: CameraTabModel { models.cameraTab }

    /// Something opened over the tabs and hides the one in front, as a live round and Search do, while that
    /// tab stays selected. Small sheets with the camera still in view above them are not here. Nor is
    /// `rootCoversHome`: it is also true for the notification offer, a card that leaves the camera in view.
    private var isScreenOverTabs: Bool {
        isAnswerFlowPresented
            || partnerAnswerQuestion != nil
            || models.topicRounds.isPresenting
            || isSearchPresented
            || gameChatSheet != nil
            || isLookBackDrawingHistoryPresented
            || models.mail.presentation != nil
            || models.recap.presented != nil
    }

    /// A photo or video on screen in the camera, which nothing may cover by itself.
    var isCameraBusy: Bool { selection.wrappedValue == .camera && cameraTabModel.holdsMedia }

    var cameraTab: some View {
        CameraTabView(
            model: cameraTabModel, isSelected: selection.wrappedValue == .camera,
            people: storyPeople, questions: recentQuestions, memories: memoriesViewModel,
            isUnderScreen: isScreenOverTabs
        )
        // Read once a picture is taken, so opening the camera costs nothing.
        .task(id: cameraTabModel.isEditing) {
            await cameraTabModel.readEarlierQuestions(from: dailyChallengeViewModel.makeHistoryViewModel())
        }
        .analyticsScreen("story_composer")
    }

    /// Today's question and what the phone holds come first, and earlier days once they are read.
    var recentQuestions: [CameraQuestion] { recentQuestions(with: cameraTabModel.earlierQuestions) }

    func recentQuestions(with earlier: [DailyChallengeQuestion]) -> [CameraQuestion] {
        let known = dailyChallengeViewModel.snapshot.questions + Array(dailyChallengeViewModel.topicQuestions.values)
            + earlier
        return CameraQuestion.recent(in: known.filter { $0.coupleID == identity.coupleID }) { question in
            // A topic this phone doesn't know yet may be a private one.
            question.topicKey.map { topicsViewModel.topic($0)?.isPrivate != false } ?? false
        }
    }

    func followingCamera(on content: some View) -> some View {
        content
            // "Add to your story" in the story viewer, and a refused story to send again.
            .onChange(of: storiesViewModel.isComposerRequested, initial: true) { _, isRequested in
                guard isRequested else { return }
                storiesViewModel.consumeComposerRequest()
                cameraTabModel.showCamera()
                selectTab(.camera)
            }
            .onChange(of: selection.wrappedValue) { old, new in
                // The tab opens on the camera, also after a memory was left open there.
                cameraTabModel.showCamera()
                if new == .camera { cameraTabModel.opened(from: old) }
                // The wave rings out from your own picture, which shows the story.
                if new == .us, !models.youPage.isOpen, !widgetDrawingPresented.wrappedValue, usChat.question == nil,
                   cameraTabModel.takePosted() {
                    storiesViewModel.playPostedWave()
                }
            }
    }
}
