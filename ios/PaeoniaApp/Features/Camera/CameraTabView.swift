import SwiftUI

/// The camera tab: the live camera over the whole screen, with the tab bar on it. A taken or chosen
/// photo or video turns the same screen into the editor. The picture stays where it is, and the
/// editor's buttons take the tab bar's place. The xmark brings the camera and the bar back.
struct CameraTabView: View {
    let model: CameraTabModel
    let isSelected: Bool
    let people: StoryPeople
    let questions: [CameraQuestion]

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
            if let composer = model.composer, let destination = model.destination {
                if composer.media == nil {
                    StoryViewfinder(model: composer)
                } else {
                    StoryEditorView(
                        model: composer, destination: destination,
                        partnerName: people.partnerName, isInCameraTab: true, onPosted: model.posted
                    )
                }
            }
        }
        .modifier(CameraNoteLayer(note: model.note))
        // The words being typed make room for the keyboard themselves, and the picture stays put.
        .ignoresSafeArea(.keyboard)
        .toolbarVisibility(model.isEditing ? .hidden : .automatic, for: .tabBar)
        .onChange(of: people, initial: true) { model.update(people: people, questions: questions) }
        .onChange(of: questions) { model.update(people: people, questions: questions) }
        .task(id: isShowing) {
            await model.show(isShowing) { bannerCenter.show($0) }
        }
        .onChange(of: model.session?.isCurrent) { model.dropEndedSession() }
        // The buttons VoiceOver was on are gone, so it starts from the top of the new ones.
        .onChange(of: model.isEditing) {
            model.forgetFailedSend()
            AccessibilityNotification.ScreenChanged().post()
        }
        // It stays until the person taps it away or tries again.
        .onChange(of: model.hasSendFailed) { _, hasFailed in
            if hasFailed {
                bannerCenter.show(.error(message: String(localized: .cameraSendFailed)), for: .cameraSend)
            } else {
                bannerCenter.dismiss(for: .cameraSend)
            }
        }
    }
}
