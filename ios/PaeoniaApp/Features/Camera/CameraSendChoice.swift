import Foundation

/// A place the camera in the tab bar can send a photo or video.
nonisolated enum CameraPlace: Hashable, Sendable {
    /// "Just us", to view once.
    case justUs
    case story
    case memories
    /// The chat of the question with this id.
    case question(UUID)
}

/// What the person ticked in "Send to" for one photo or video. Nothing is ticked to begin with,
/// not even what they picked last time, because a wrong tick could send a story as view once.
nonisolated struct CameraSendChoice: Equatable, Sendable {
    private(set) var places: Set<CameraPlace> = []
    /// What the person typed as the memory's title.
    var memoryTitle = ""
    /// The picture stays, so the person can still send it.
    private(set) var staysInEditor = false

    /// Only Memories, for the button that saves at once.
    static let memoriesOnly = CameraSendChoice(places: [.memories], staysInEditor: true)

    /// The memory's screen opens once it is saved. After a send to a chat or the story too, it would be in the way.
    var opensMemory: Bool { places == [.memories] && !staysInEditor }

    mutating func toggle(_ place: CameraPlace) {
        if places.remove(place) == nil { places.insert(place) }
    }

    /// Without the questions "Send to" no longer shows, so nothing is ticked out of sight.
    func listed(in questions: [CameraQuestion]) -> Self {
        var choice = self
        choice.places = places.filter { place in
            guard case let .question(id) = place else { return true }
            return questions.contains { $0.id == id }
        }
        return choice
    }

    /// A memory needs a title, so an emptied field gives the day's.
    func savedMemoryTitle(on date: Date) -> String {
        let typed = memoryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? Self.dayTitle(date) : typed
    }

    static func dayTitle(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year())
    }
}

/// A question whose chat both can write in, as "Send to" lists it.
nonisolated struct CameraQuestion: Identifiable, Equatable, Sendable {
    /// The question's id, which its chat goes by.
    let id: UUID
    let title: String
    let date: Date

    static let shownCount = 3

    /// The newest questions that both have answered. A private topic's questions stay out, because
    /// nothing about them shows outside the topic.
    static func recent(
        in questions: [DailyChallengeQuestion], isPrivate: (DailyChallengeQuestion) -> Bool
    ) -> [CameraQuestion] {
        var seen = Set<UUID>()
        return questions
            .filter { $0.isChatAvailable && !isPrivate($0) }
            .sorted { $0.latestAnswerDate > $1.latestAnswerDate }
            .filter { seen.insert($0.questionID).inserted }
            .prefix(shownCount)
            .map { CameraQuestion(id: $0.questionID, title: $0.shortPrompt, date: $0.latestAnswerDate) }
    }
}
