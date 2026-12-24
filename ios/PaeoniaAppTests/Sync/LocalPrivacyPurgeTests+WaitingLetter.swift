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
            (.waiting, true), (.kept(from: couple, on: .now), true),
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

    /// A failed access check right after a pairing falls back on what the phone saved before it, and
    /// purges the couple that has just formed. Only the server can end a couple that new.
    @Test func anAccessCheckNeverTakesTheLetterOfANewCouple() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let owner = UUID(), couple = UUID(), joined = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        var letter = WaitingLetter(startedAt: joined.addingTimeInterval(-day))
        letter.unfinished.text = "the lighthouse"
        letter = letter.offered(to: couple, on: joined)

        func isLeft(after days: Double, isAccessCheck: Bool) throws -> Bool {
            let letters = WaitingLetterStore(directoryURL: directory) { joined.addingTimeInterval(days * day) }
            try letters.update(ownerUserID: owner) { $0 = letter }
            try letters.purge(
                ownerUserID: owner, scope: .relationshipContentPurged(clearAccessSnapshot: isAccessCheck)
            )
            return try letters.letter(ownerUserID: owner) != nil
        }
        #expect(try isLeft(after: 0, isAccessCheck: true))
        #expect(try !isLeft(after: 0, isAccessCheck: false))
        #expect(try !isLeft(after: 31, isAccessCheck: true))
        // The server says so when the couple has ended, and then the letter goes at the next look.
        let ended = WaitingLetter.Ended(couple: couple, date: joined.addingTimeInterval(60))
        #expect(letter.settled(couple: nil, ended: ended, now: joined.addingTimeInterval(120)) == nil)
        #expect(letter.settled(couple: couple, ended: nil, now: joined.addingTimeInterval(120)) == letter)
    }
}
