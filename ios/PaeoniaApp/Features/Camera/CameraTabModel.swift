import Accessibility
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
    /// The phone couldn't save the last send, and the photo or video is still in the editor.
    private(set) var hasSendFailed = false
    /// Where the last photo or video went, for a moment after it left.
    private(set) var note: CameraNote?
    /// "Send to", while it is open.
    var sendTo: CameraSendTo?
    /// The memory that opened on top of the camera (`CameraTabModel+Memory`). Empty when the camera shows.
    var path: [MemoriesDestination] = []
    @ObservationIgnored var arriving: ArrivingMemory?
    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    @ObservationIgnored private let stories: StoriesViewModel
    @ObservationIgnored let sending: CameraSending?
    @ObservationIgnored private(set) var isShowing = false
    /// "Just us", the call or another screen lies over the tab, which is still there. The camera rests, and everything
    /// else waits as it was. A video call would lose its camera to a camera nobody sees.
    @ObservationIgnored var isCovered = false {
        didSet { if isCovered != oldValue { composer?.updateCamera(isAppActive: isInFront) } }
    }
    var isInFront: Bool { isShowing && !isCovered }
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

    /// The tab's screen is gone, as when the paywall takes the app's place while a picture is being sent.
    func disappeared() {
        isShowing = false
    }

    /// Runs the camera while the tab shows. It ends the session on the way out only when nothing is held.
    func show(_ isShowing: Bool, banners: PaeoniaBannerCenter) async {
        self.isShowing = isShowing
        dropEndedSession()
        guard isShowing else {
            composer?.updateCamera(isAppActive: false)
            if !holdsMedia { endSession() }
            return
        }
        if session == nil, let begun = stories.beginComposer() {
            session = begun
            destination = makeDestination(for: begun)
        }
        guard let session else { return }
        if let composer {
            composer.updateCamera(isAppActive: isInFront)
        } else {
            let composer = StoryComposerModel()
            composer.onMessage = { banners.show($0) }
            composer.onPhotoFailed = banners.cameraPhotoFailed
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
        composer.updateCamera(isAppActive: isInFront)
    }

    private func makeDestination(for session: StoryComposerSession) -> CameraSendDestination {
        // From here on a breakup or a sign-out stops the picture, wherever it was going.
        var send = sending?.begin()
        #if DEBUG
        if DeveloperCameraPicture.sending == "fails" { send = nil }
        #endif
        let destination = CameraSendDestination(
            session: session, people: people, questions: questions
        ) { [weak self, send] media, choice, words, accessibilityText in
            self?.hasSendFailed = false
            async let photos = self?.momentPhotos(of: media, for: choice)
            if let saved = await send?(media, choice, words, accessibilityText) {
                self?.arriving = choice.opensMemory ? ArrivingMemory(saved.memory, photos: await photos) : nil
                return true
            }
            // After a breakup or a sign-out there is nothing to try again.
            self?.hasSendFailed = session.isCurrent
            return false
        }
        destination.onRemembered = { [weak self] in self?.say(.savingToMemories) }
        destination.onPickPlaces = { [weak self, unowned destination] editor in
            self?.sendTo = CameraSendTo(editor: editor, destination: destination)
        }
        return destination
    }

    /// The photo or video that couldn't be sent is gone, or a new one is here.
    func forgetFailedSend() {
        hasSendFailed = false
    }

    /// Another relationship or a purge ended the session. What was made in it goes too.
    func dropEndedSession() {
        guard let session, !session.isCurrent else { return }
        self.session = nil
        destination = nil
        sendTo = nil
        earlierQuestions = []
        composer?.close()
        composer = nil
        hasPosted = false
        hasSent = false
        noteTimer?.cancel()
        note = nil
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
        // The memory's screen says it all, as after a save in Memories. The next session begins with the camera.
        guard path.isEmpty else { return endSession() }
        let places = destination?.placeNames ?? []
        Task {
            let isOnline = await isOnline()
            if session?.isCurrent != false { say(isOnline ? .sending(to: places) : .offline) }
        }
        if destination?.choice.places.contains(.story) == true { hasPosted = true }
        PaeoniaHaptics.storyShared()
    }

    private func isOnline() async -> Bool {
        #if DEBUG
        // A simulator keeps the Mac's connection.
        if DeveloperCameraPicture.sending == "offline" { return false }
        #endif
        return await NetworkPathSnapshot.isOnlineNow()
    }

    private func say(_ note: CameraNote) {
        self.note = note
        noteTimer?.cancel()
        noteTimer = Task {
            // The buttons just changed, and VoiceOver reads the first of them. The line comes after that.
            var words = AttributedString(localized: note.text)
            words.accessibilitySpeechAnnouncementPriority = .high
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            ScreenAnnouncement(words).post()
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { self.note = nil }
        }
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
