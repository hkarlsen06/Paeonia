import Foundation
import Testing
@testable import PaeoniaApp

extension LocalPrivacyPurgeTests {
    /// A sign-out or a deleted account leaves no file, whoever the letter waits for. The end of a
    /// relationship takes a letter that waited for that partner, and keeps one that waits for a
    /// partner who has not joined or whose place the wrong person took.
    @Test(arguments: everyPurgeScope)
    func everyPurgeTakesTheWaitingLettersItShould(scope: LocalPrivacyPurgeScope) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let letters = WaitingLetterStore(directoryURL: directory.appendingPathComponent("letters"))
        let fixture = try LivePurgeFixture(widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
                                           memoryMediaURL: directory.appendingPathComponent("memory"),
                                           waitingLetters: letters)
        let couple = UUID()
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let send = LetterSend(
            id: UUID(), content: LetterContent(templateKey: .blank, body: "I still laugh about the lighthouse"),
            operations: LetterSendOperations(reserve: operation, finalize: operation, send: operation)
        )
        let stages: [(stage: WaitingLetter.Stage, survivesTheEnd: Bool)] = [
            (.waiting, true), (.kept(from: couple), true),
            (.offered(couple: couple), false), (.given(send, couple: couple), false),
        ]
        for (stage, survivesTheEnd) in stages {
            let owner = UUID()
            var letter = WaitingLetter(startedAt: .now)
            letter.unfinished.text = "the lighthouse"
            letter.stage = stage
            try letters.update(ownerUserID: owner) { $0 = letter }

            #expect(await fixture.purger.purge(ownerUserID: owner, scope: scope) == .completed)

            let survives = switch scope {
            case .departingUser: false
            case .relationshipContentPurged: survivesTheEnd
            case .relationshipAccessHidden: true
            }
            let left = try letters.letter(ownerUserID: owner)
            #expect(left == (survives ? letter : nil), "\(stage)")
        }
    }
}
