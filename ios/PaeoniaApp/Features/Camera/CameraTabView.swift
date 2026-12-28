import SwiftUI

/// The camera tab: the live camera over the whole screen, with the tab bar on it. A taken or chosen
/// photo or video turns the same screen into the editor. The picture stays where it is, and the
/// editor's buttons take the tab bar's place. The xmark brings the camera and the bar back.
struct CameraTabView: View {
    let model: CameraTabModel
    let isSelected: Bool
    let partnerName: String

    @Environment(\.scenePhase) private var scenePhase
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    /// Behind the app's lock the camera neither runs nor asks for access.
    private var isShowing: Bool {
        isSelected && scenePhase == .active && !AppLockModel.shared.isCovering
    }

    var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            if let composer = model.composer, let session = model.session {
                if composer.media == nil {
                    StoryViewfinder(model: composer)
                } else {
                    StoryEditorView(
                        model: composer, destination: CameraStoryDestination(session: session),
                        partnerName: partnerName, isInCameraTab: true, onPosted: model.posted
                    )
                }
            }
        }
        // The words being typed make room for the keyboard themselves, and the picture stays put.
        .ignoresSafeArea(.keyboard)
        .toolbarVisibility(model.isEditing ? .hidden : .automatic, for: .tabBar)
        .task(id: isShowing) {
            await model.show(isShowing) { bannerCenter.show($0) }
        }
        .onChange(of: model.session?.isCurrent) { model.dropEndedSession() }
        // The buttons VoiceOver was on are gone, so it starts from the top of the new ones.
        .onChange(of: model.isEditing) { AccessibilityNotification.ScreenChanged().post() }
    }
}

/// Posts to the story, and says so on the button, until "Send to" takes over.
final class CameraStoryDestination: StoryComposerDestination {
    private let session: StoryComposerSession

    init(session: StoryComposerSession) {
        self.session = session
    }

    var isPosting: Bool { session.isPosting }
    var isCurrent: Bool { session.isCurrent }
    var mediaMayFill: Bool { true }
    var discardTitle: LocalizedStringResource { session.discardTitle }
    var compactShareLabel: LocalizedStringResource { .cameraPostToStory }

    func shareHint(partnerName: String) -> LocalizedStringResource? { session.shareHint(partnerName: partnerName) }
    func shareLabel(partnerName _: String) -> LocalizedStringResource { .cameraPostToStory }

    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String) async -> Bool {
        await session.post(media, caption: caption, accessibilityText: accessibilityText)
    }
}
