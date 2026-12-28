import Foundation
import Observation

/// The camera tab's camera, and the photo or video it holds. It outlives a trip to another tab, so
/// a link or a notification never costs the person their picture. Nothing is built, and nobody is
/// asked for the camera, before the tab first opens.
@Observable
final class CameraTabModel {
    private(set) var composer: StoryComposerModel?
    private(set) var session: StoryComposerSession?
    /// "Send to", for as long as the session.
    private(set) var destination: CameraSendDestination?
    /// The tab the person came from. The partner sees them there while the camera is open.
    private(set) var previousTab = MainTab.us
    /// A story went from here, and Us hasn't shown since.
    private(set) var hasPosted = false
    /// A picture went from here to any place since the app opened.
    private(set) var hasSent = false
    /// The questions of earlier days, for "Send to". Read once for each session.
    private(set) var earlierQuestions: [DailyChallengeQuestion] = []
    @ObservationIgnored private let stories: StoriesViewModel
    @ObservationIgnored private let sending: CameraSending?
    @ObservationIgnored private var isShowing = false
    @ObservationIgnored private var people = StoryPeople(currentName: "", partnerName: "")
    @ObservationIgnored private var questions: [CameraQuestion] = []

    /// Without `sending`, nothing the camera takes can go anywhere, and it stays in the editor.
    init(stories: StoriesViewModel, sending: CameraSending?) {
        self.stories = stories
        self.sending = sending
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
        if session == nil, let begun = stories.beginComposer() {
            session = begun
            // From here on a breakup or a sign-out stops the picture, wherever it was going.
            let send = sending?.begin()
            destination = CameraSendDestination(session: begun, people: people, questions: questions) {
                await send?($0, $1, $2, $3) ?? false
            }
        }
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
        await session.restoreComposerDraft { await composer.restore($0, in: session) }
        if !composer.holdsMedia {
            await sending?.restoreUnsent { picture in
                guard let own = try? await picture.copyForComposer(in: composer.directory) else { return false }
                return await composer.restore(own, in: session)
            }
        }
        // The system's camera and microphone questions pause the app, which starts this again meanwhile.
        composer.updateCamera(isAppActive: self.isShowing)
    }

    /// Another relationship or a purge ended the session. What was made in it goes too.
    func dropEndedSession() {
        guard let session, !session.isCurrent else { return }
        self.session = nil
        destination = nil
        earlierQuestions = []
        composer?.close()
        composer = nil
        hasPosted = false
        hasSent = false
    }

    /// What "Send to" lists, as the app knows it now.
    func update(people: StoryPeople, questions: [CameraQuestion]) {
        self.people = people
        self.questions = questions
        destination?.people = people
        destination?.questions = questions
    }

    func readEarlierQuestions(from history: DailyChallengeHistoryViewModel) async {
        guard isEditing, earlierQuestions.isEmpty, let session else { return }
        await history.load()
        guard self.session === session, session.isCurrent else { return }
        earlierQuestions = history.questions
    }

    func posted() {
        hasSent = true
        if destination?.choice.places.contains(.story) == true { hasPosted = true }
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
        destination = nil
        earlierQuestions = []
    }
}

private extension StoryComposerModel {
    func restore(_ draft: StoryDraft, in session: StoryComposerSession) async -> Bool {
        guard await restore(draft.media, ifCurrent: { session.isCurrent }) else { return false }
        restoredCaption = draft.caption
        restoredAccessibilityText = draft.accessibilityText
        return true
    }
}
