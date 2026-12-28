import Foundation
import Observation

/// "Send to" while it is open. The camera tab shows it and not the editor, so it slides away in its own time while the
/// editor under it is already gone.
struct CameraSendTo: Identifiable {
    let editor: StoryEditorModel
    let destination: CameraSendDestination

    var id: ObjectIdentifier { ObjectIdentifier(editor) }
}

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
    /// "Send to" has sent, and a memory opens under it.
    var hasSent = false
    /// The button that saves in Memories at once has saved.
    @ObservationIgnored var onRemembered: () -> Void = {}
    /// The person wants to pick places for what is in the editor (`CameraSendTo`).
    @ObservationIgnored var onPickPlaces: (StoryEditorModel) -> Void = { _ in }
    @ObservationIgnored private let session: StoryComposerSession?
    @ObservationIgnored private let send: Sender

    /// `session` ties the camera to the relationship it opened in.
    init(session: StoryComposerSession?, people: StoryPeople, questions: [CameraQuestion], send: @escaping Sender) {
        self.session = session
        self.people = people
        self.questions = questions
        self.send = send
    }

    /// The ticked places, by the names and in the order "Send to" lists them.
    var placeNames: [String] {
        let fixed: [(CameraPlace, LocalizedStringResource)] = [
            (.justUs, .chatsCoupleChatTitle), (.story, .chatHeaderYourStory), (.memories, .mainTabMemories),
        ]
        return fixed.filter { choice.places.contains($0.0) }.map { String(localized: $0.1) }
            + questions.filter { choice.places.contains(.question($0.id)) }.map(\.title)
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
