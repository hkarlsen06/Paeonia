import Foundation

/// The message or answer Search just opened, until its chat has scrolled to it.
@MainActor
@Observable
final class ThreadChatLandings {
    nonisolated struct Landing: Equatable {
        let id = UUID()
        let subject: ThreadChatSubject
        let target: ThreadChatItemID
        fileprivate let expiresAt: Date
    }

    /// A chat that opens later than this was opened for another reason.
    private static let lifetime: TimeInterval = 10

    private var waiting: Landing?

    func ask(for target: ThreadChatItemID, in subject: ThreadChatSubject) {
        waiting = Landing(subject: subject, target: target, expiresAt: .now.addingTimeInterval(Self.lifetime))
    }

    func landing(in subject: ThreadChatSubject) -> Landing? {
        guard let waiting, waiting.subject == subject, waiting.expiresAt > .now else { return nil }
        return waiting
    }

    func finish(_ landing: Landing) {
        if waiting?.id == landing.id { waiting = nil }
    }
}
