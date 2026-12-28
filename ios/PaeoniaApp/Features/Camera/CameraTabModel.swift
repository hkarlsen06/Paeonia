import Foundation
import Observation

/// The camera tab's camera, and the photo or video it holds. It outlives a trip to another tab, so
/// a link or a notification never costs the person their picture. Nothing is built, and nobody is
/// asked for the camera, before the tab first opens.
@Observable
final class CameraTabModel {
    private(set) var composer: StoryComposerModel?
    private(set) var session: StoryComposerSession?
    /// The tab the person came from. The partner sees them there while the camera is open.
    private(set) var previousTab = MainTab.us
    /// A story went from here, and Us hasn't shown since.
    private(set) var hasPosted = false
    @ObservationIgnored private let stories: StoriesViewModel
    @ObservationIgnored private var isShowing = false

    init(stories: StoriesViewModel) {
        self.stories = stories
    }

    /// A photo or video is in the editor, which takes the tab bar's place.
    var isEditing: Bool { composer?.media != nil }
    /// Something the person made is here, also while it records.
    var holdsMedia: Bool { composer?.holdsMedia == true }

    func opened(from tab: MainTab) {
        if tab != .camera { previousTab = tab }
    }

    /// Runs the camera while the tab shows. It ends the session on the way out only when nothing is held.
    func show(_ isShowing: Bool, onMessage: @escaping (PaeoniaBannerContent) -> Void) async {
        self.isShowing = isShowing
        dropEndedSession()
        guard isShowing else {
            composer?.updateCamera(isAppActive: false)
            if !holdsMedia { endSession() }
            return
        }
        if session == nil { session = stories.beginComposer() }
        guard let session else { return }
        if let composer {
            composer.updateCamera(isAppActive: true)
        } else {
            let composer = StoryComposerModel()
            composer.onMessage = onMessage
            self.composer = composer
            await composer.open()
            guard self.composer === composer else { return }
        }
        guard let composer else { return }
        await session.restoreComposerDraft { draft in
            let restored = await composer.restore(draft.media) { session.isCurrent }
            guard restored else { return false }
            composer.restoredCaption = draft.caption
            composer.restoredAccessibilityText = draft.accessibilityText
            return true
        }
        // The system's camera and microphone questions pause the app, which starts this again meanwhile.
        composer.updateCamera(isAppActive: self.isShowing)
    }

    /// Another relationship or a purge ended the session. What was made in it goes too.
    func dropEndedSession() {
        guard let session, !session.isCurrent else { return }
        self.session = nil
        composer?.close()
        composer = nil
        hasPosted = false
    }

    func posted() {
        hasPosted = true
        PaeoniaHaptics.storyShared()
    }

    /// True once after a story was posted, for the wave from the person's own picture on Us.
    func takePosted() -> Bool {
        defer { hasPosted = false }
        return hasPosted
    }

    private func endSession() {
        session?.finish()
        session = nil
    }
}
