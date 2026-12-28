import Foundation
import Observation

/// The camera in the tab bar. Its editor opens "Send to" (`CameraSendSheet`), and the photo or
/// video goes to every place ticked there. The camera a chat opens sends straight to that chat
/// instead (`ThreadChatViewOnceDestination`).
@Observable
final class CameraSendDestination: StoryComposerDestination {
    /// Queues the photo or video for every place in the choice, or for none of them.
    typealias Sender = (
        _ media: StoryPostMedia, _ choice: CameraSendChoice, _ words: String, _ accessibilityText: String
    ) async -> Bool

    var people: StoryPeople
    var questions: [CameraQuestion]
    var choice = CameraSendChoice()
    private(set) var isPosting = false
    @ObservationIgnored private let session: StoryComposerSession?
    @ObservationIgnored private let send: Sender

    /// `session` ties the camera to the relationship it opened in.
    init(session: StoryComposerSession?, people: StoryPeople, questions: [CameraQuestion], send: @escaping Sender) {
        self.session = session
        self.people = people
        self.questions = questions
        self.send = send
    }

    var isCurrent: Bool { session?.isCurrent ?? true }

    func shareLabel(partnerName _: String) -> LocalizedStringResource { .cameraSendTo }
    var compactShareLabel: LocalizedStringResource { .cameraSendTo }
    /// The picture fills the screen as it did in the live camera, so it doesn't move once taken.
    var mediaMayFill: Bool { true }
    var discardTitle: LocalizedStringResource { .chatViewOnceComposerDiscardTitle }

    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String) async -> Bool {
        guard isCurrent, !isPosting, !choice.places.isEmpty else { return false }
        isPosting = true
        defer { isPosting = false }
        return await send(media, choice, caption, accessibilityText)
    }
}
