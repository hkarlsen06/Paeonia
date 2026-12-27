import SwiftUI

/// The camera in the middle of the tab bar. It opens over whatever tab is showing, and closing it
/// shows that tab as it was.
extension MainTabView {
    func openCamera() {
        guard camera == nil, let session = storiesViewModel.beginComposer() else { return }
        PaeoniaKeyboard.dismiss()
        // The camera slides in from the right by itself (`StoryComposerView`).
        withoutCoverSlide { camera = session }
    }

    func presentingCamera(on content: some View) -> some View {
        content
            // "Add to your story" in the story viewer, a refused story to send again, and the row
            // on Home's things to try.
            .onChange(of: storiesViewModel.isComposerRequested, initial: true) { _, isRequested in
                guard isRequested else { return }
                storiesViewModel.consumeComposerRequest()
                openCamera()
            }
            // Clear behind, so the tab shows as a swipe moves the camera away.
            .fullScreenCover(item: $camera, onDismiss: cameraClosed) { session in
                if session.isCurrent {
                    StoryComposerView(
                        destination: session, partnerName: dailyChallengeParticipants.partnerName,
                        onHoldsMedia: { cameraHoldsMedia = $0 },
                        onPosted: { cameraHasPosted = true }
                    )
                    .onDisappear { session.finish() }
                    .analyticsScreen("story_composer")
                    .presentationBackground(.clear)
                }
            }
            .onChange(of: storiesViewModel.composerID) { _, id in
                if camera?.id != id { camera = nil }
            }
    }

    /// A wave from a cover would play under it, so the story's wave waits for the camera to close.
    /// It rings out from your own picture, so on another tab only its tap is felt.
    private func cameraClosed() {
        cameraHoldsMedia = false
        guard cameraHasPosted else { return }
        cameraHasPosted = false
        if selection.wrappedValue == .us, !models.youPage.isOpen, !widgetDrawingPresented.wrappedValue,
           usChat.question == nil {
            storiesViewModel.playPostedWave()
        } else {
            PaeoniaHaptics.storyShared()
        }
    }
}
