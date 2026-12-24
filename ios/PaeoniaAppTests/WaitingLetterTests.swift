import Foundation
import Testing
@testable import PaeoniaApp

/// The letter someone writes before their partner joins, with the real file on disk and a fake
/// server. Only its author's tap may send it, and only to the couple they saw.
@MainActor
struct WaitingLetterTests {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let owner = UUID()
    let couple = UUID()
    let started = Date(timeIntervalSince1970: 1_800_000_000)

    var store: WaitingLetterStore { WaitingLetterStore(directoryURL: directory) }
    var files: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    final class Operations: SyncClientOperationProviding {
        func makeOperation() -> SyncClientOperation {
            SyncClientOperation(clientID: UUID(), clientSequence: 1)
        }
    }

    /// Records each send, and refuses the first `failures` of them.
    actor Server: MailGateway {
        private(set) var sends: [LetterSend] = []
        private(set) var couples: [UUID] = []
        private var failures: Int

        init(failures: Int = 0) {
            self.failures = failures
        }

        // The protocol's calls go to a server, so they are async even where this fake answers at once.
        // swiftlint:disable async_without_await
        func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
            sends.append(letter)
            couples.append(coupleID)
            guard failures == 0 else {
                failures -= 1
                throw URLError(.networkConnectionLost)
            }
            return nil
        }
        func open(id: UUID) async throws -> Letter { throw URLError(.badServerResponse) }
        func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {}
        func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage { MailPage() }
        func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions { MailDeliveryOptions() }
        func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? { nil }
        // swiftlint:enable async_without_await
    }

    func model(
        _ server: Server = Server(), store: (any WaitingLetterStoring)? = nil, tries: Int = 3,
        delays: [Duration]? = nil, now: Date? = nil, clock: (() -> Date)? = nil
    ) -> WaitingLetterModel {
        let now = now ?? started
        return WaitingLetterModel(
            store: store ?? self.store,
            makeGateway: { server },
            makePairingService: { throw URLError(.notConnectedToInternet) },
            operations: Operations(),
            retryDelays: delays ?? Array(repeating: .zero, count: tries),
            now: { clock?() ?? now }
        )
    }

    /// A model whose person has put one sentence in the envelope while nobody had joined.
    func written(_ server: Server = Server(), tries: Int = 3) -> WaitingLetterModel {
        let model = model(server, tries: tries)
        model.follow(.init(owner: owner))
        model.write("the lighthouse")
        #expect(model.putInEnvelope())
        return model
    }

    @Test func aVerifiedPairWithoutTheTapSendsNothing() async throws {
        let server = Server()
        let model = written(server)

        model.follow(.init(owner: owner, couple: couple))
        #expect(model.askAfterCelebration())
        await model.deliver()

        #expect(await server.sends.isEmpty)
        #expect(try store.letter(ownerUserID: owner)?.stage == .offered(couple: couple))
    }

    @Test func aFailedSendAfterTheTapKeepsTheLetterAndTheNextLaunchSendsTheSameOne() async throws {
        let server = Server(failures: 3)
        let first = written(server)
        first.follow(.init(owner: owner, couple: couple))
        #expect(first.give())
        await first.deliver()
        #expect(first.isNotSent)
        #expect(try store.letter(ownerUserID: owner)?.sentences.count == 1)

        // The app was closed and opens again.
        let second = model(server)
        second.follow(.init(owner: owner, couple: couple))
        await second.deliver()

        let sends = await server.sends
        #expect(sends.count == 4)
        #expect(Set(sends.map(\.id)).count == 1)
        #expect(sends.allSatisfy { $0 == sends[0] && $0.content.body.hasSuffix("the lighthouse") })
        #expect(await server.couples.allSatisfy { $0 == couple })
        #expect(second.letter == nil)
        #expect(files.isEmpty)
    }

    @Test func aSecondPartnerGetsNothingMadeForTheFirst() async throws {
        let server = Server(failures: 1)
        let model = written(server, tries: 1)
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.give())
        await model.deliver()

        // The first couple ended and the next one formed while the app was closed.
        let next = self.model(server)
        next.follow(.init(owner: owner, couple: UUID()))
        await next.deliver()

        #expect(await server.sends.count == 1)
        #expect(next.letter == nil)
        #expect(next.coupleToGive == nil)
        #expect(files.isEmpty)
    }

    /// Someone joined and left again before this phone saw either.
    @Test func aCoupleThatEndedUnseenTakesTheLetterWithIt() {
        let model = written()
        model.follow(.init(owner: owner, ended: .init(couple: UUID(), date: started.addingTimeInterval(60))))
        #expect(model.letter == nil)
        #expect(files.isEmpty)
    }

    @Test func aRelationshipThatEndedBeforeTheLetterWasStartedLeavesIt() {
        let model = written()
        model.follow(.init(owner: owner, ended: .init(couple: UUID(), date: started.addingTimeInterval(-60))))
        #expect(model.sentenceCount == 1)
    }

    /// The leave fails here, as on a lost connection, and the server ends the couple all the same.
    @Test func theWrongPersonGetsNothingAndTheLetterWaitsForTheRightOne() async throws {
        let server = Server()
        let model = written(server)
        model.follow(.init(owner: owner, couple: couple))
        #expect(await !model.leaveWrongPerson())
        try store.purge(ownerUserID: owner, scope: .relationshipContentPurged(clearAccessSnapshot: false))
        model.follow(.init(owner: owner, ended: .init(couple: couple, date: started.addingTimeInterval(60))))
        #expect(model.sentenceCount == 1)

        let right = UUID()
        model.follow(.init(owner: owner, couple: right))
        await model.deliver()
        #expect(await server.sends.isEmpty)
        #expect(model.coupleToGive == right)
    }

    @Test func theLetterOutlivesAnUnusedInvitationByThirtyDaysAndANewCodeExtendsIt() throws {
        let model = written()
        model.invitationRunsOut(at: started)
        let day: TimeInterval = 86_400

        let later = self.model(now: started.addingTimeInterval(29 * day))
        later.follow(.init(owner: owner))
        #expect(later.sentenceCount == 1)
        later.invitationRunsOut(at: started.addingTimeInterval(20 * day))

        let muchLater = self.model(now: started.addingTimeInterval(49 * day))
        muchLater.follow(.init(owner: owner))
        #expect(muchLater.sentenceCount == 1)

        let tooLate = self.model(now: started.addingTimeInterval(52 * day))
        tooLate.follow(.init(owner: owner))
        #expect(tooLate.letter == nil)
        #expect(files.isEmpty)
    }

    /// A sign-out in the middle of writing. The next letter typed must not bring the file back.
    @Test func typingAfterAPurgeBringsNothingBack() throws {
        let model = written()
        try store.purge(ownerUserID: owner, scope: .departingUser)
        model.write("one more")
        #expect(model.letter == nil)
        #expect(files.isEmpty)
    }

    @Test func aFullLetterFitsInOneNote() {
        let model = model()
        model.follow(.init(owner: owner))
        while !model.isFull {
            model.write(String(repeating: "ø", count: 500))
            #expect(model.room == 0)
            #expect(model.putInEnvelope())
        }
        #expect(model.sentenceCount == WaitingLetter.maxSentences)
        #expect(LetterBody.canSend(model.letter?.body ?? ""))
    }

    @Test func theFileHoldsNoReadableWords() throws {
        _ = written()
        let name = try #require(files.first)
        let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
        #expect(!bytes.contains(Data("lighthouse".utf8)))
    }
}
