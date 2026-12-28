import SwiftUI

/// The camera tab in the middle of the bar (`Features/Camera`).
extension MainTabView {
    var cameraTabModel: CameraTabModel { models.cameraTab }

    /// A photo or video on screen in the camera, which nothing may cover by itself.
    var isCameraBusy: Bool { selection.wrappedValue == .camera && cameraTabModel.holdsMedia }

    var cameraTab: some View {
        CameraTabView(
            model: cameraTabModel, isSelected: selection.wrappedValue == .camera,
            partnerName: dailyChallengeParticipants.partnerName
        )
        .analyticsScreen("story_composer")
    }

    func followingCamera(on content: some View) -> some View {
        content
            // "Add to your story" in the story viewer, a refused story to send again, and the row
            // on Home's things to try.
            .onChange(of: storiesViewModel.isComposerRequested, initial: true) { _, isRequested in
                guard isRequested else { return }
                storiesViewModel.consumeComposerRequest()
                selectTab(.camera)
            }
            .onChange(of: selection.wrappedValue) { old, new in
                if new == .camera { cameraTabModel.opened(from: old) }
                // The wave rings out from your own picture, which shows the story.
                if new == .us, !models.youPage.isOpen, !widgetDrawingPresented.wrappedValue, usChat.question == nil,
                   cameraTabModel.takePosted() {
                    storiesViewModel.playPostedWave()
                }
            }
    }
}
