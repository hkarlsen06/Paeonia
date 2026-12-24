import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// What can go wrong on the letter's way: a server that refuses it, a phone that is full, and the
/// wrong person.
extension WaitingLetterTests {
    /// The real file on a phone that can run out of room.
    private final class FullPhone: WaitingLetterStoring {
        private let store: WaitingLetterStore
        private let full = Mutex(false)

        init(_ store: WaitingLetterStore) {
            self.store = store
        }

        func setFull(_ isFull: Bool) { full.withLock { $0 = isFull } }

        func letter(ownerUserID: UUID) throws -> WaitingLetter? { try store.letter(ownerUserID: ownerUserID) }
        func update(ownerUserID: UUID, _ change: (inout WaitingLetter?) -> Void) throws -> WaitingLetter? {
            var changed = try store.letter(ownerUserID: ownerUserID)
            let before = changed
            change(&changed)
            if changed != before, full.withLock(\.self) { throw CocoaError(.fileWriteOutOfSpace) }
            return try store.update(ownerUserID: ownerUserID, change)
        }
        func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) throws {
            try store.purge(ownerUserID: ownerUserID, scope: scope)
        }
    }

    // MARK: A letter that can't be sent

    /// The server can refuse a request for good, as when the couple's keys were replaced since.
    @Test func tryingAgainIsANewRequestForTheSameLetter() async throws {
        let server = Server(failures: 3)
        let model = written(server)
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.give())
        await model.deliver()
        #expect(model.isNotSent)

        model.sendAgain()
        await model.deliver()

        let sends = await server.sends
        let refused = try #require(sends.first), again = try #require(sends.last)
        #expect(sends.count == 4)
        #expect(again.id == refused.id && again.content == refused.content)
        #expect(again.operations.reserve != refused.operations.reserve)
        #expect(again.operations.finalize != refused.operations.finalize)
        #expect(again.operations.send != refused.operations.send)
        #expect(files.isEmpty)
    }

    /// The answer to the send was lost, so only Mail's list says that the letter arrived.
    @Test func aLetterThatMailListsAsSentHasArrived() async throws {
        let model = written(Server(failures: 3))
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.give())
        await model.deliver()
        let id = try #require(model.given?.send.id)

        model.forgetSent([sent(UUID())])
        #expect(model.isNotSent)
        model.forgetSent([sent(UUID()), sent(id)])
        #expect(model.letter == nil)
        #expect(files.isEmpty)
    }

    @Test func aLetterThatIsNotSentCanBeDeleted() async {
        let server = Server(failures: 3)
        let model = written(server)
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.give())
        await model.deliver()

        model.deleteLetter()
        await model.deliver()
        #expect(model.letter == nil)
        #expect(files.isEmpty)
        #expect(await server.sends.count == 3)
    }

    /// The card says that Paeonia keeps trying.
    @Test func theLastDelayRepeatsUntilTheLetterIsSent() async {
        let server = Server(failures: 6)
        let model = written(server)
        model.follow(.init(owner: owner, couple: couple))
        #expect(model.give())

        let patient = self.model(server, delays: [.zero, .milliseconds(1)])
        patient.follow(.init(owner: owner, couple: couple))
        await patient.deliver()
        #expect(await server.sends.count == 7)
        #expect(files.isEmpty)
    }

    private func sent(_ id: UUID) -> Letter {
        Letter(
            id: id, authorUserID: owner, recipientUserID: UUID(), templateKey: .blank, body: "",
            mediaAssetID: nil, deliveryKind: .now, deliverAt: nil, state: .delivered, deliveredAt: started,
            openedAt: nil, createdAt: started
        )
    }

    // MARK: A phone that is full

    @Test func wordsThatCouldNotBeSavedAreNeverReplacedByOlderOnes() throws {
        let phone = FullPhone(store)
        let model = model(store: phone)
        model.follow(.init(owner: owner))
        model.write("first words")

        phone.setFull(true)
        model.write("first words and many newer ones")
        #expect(model.isUnsaved)
        // Notification Center comes down and goes again.
        model.follow(.init(owner: owner, isActive: false))
        model.follow(.init(owner: owner))
        #expect(model.unfinished.text == "first words and many newer ones")
        #expect(model.isUnsaved)
        #expect(model.putInEnvelope())
        model.follow(.init(owner: owner, isActive: false))
        #expect(model.sentenceCount == 1)

        phone.setFull(false)
        model.follow(.init(owner: owner))
        #expect(!model.isUnsaved)
        #expect(try store.letter(ownerUserID: owner)?.sentences.first?.text.hasSuffix("many newer ones") == true)
    }

    @Test func aPurgeStillTakesWordsThatCouldNotBeSaved() throws {
        let phone = FullPhone(store)
        let model = model(store: phone)
        model.follow(.init(owner: owner))
        model.write("first words")
        phone.setFull(true)
        model.write("first words and many newer ones")
        try phone.purge(ownerUserID: owner, scope: .departingUser)
        phone.setFull(false)

        model.follow(.init(owner: owner))
        #expect(model.letter == nil)
        #expect(files.isEmpty)
    }

    @Test func aTapOnGiveThatCouldNotBeSavedSendsNothing() async {
        let server = Server()
        let phone = FullPhone(store)
        let model = model(server, store: phone)
        model.follow(.init(owner: owner))
        model.write("the lighthouse")
        #expect(model.putInEnvelope())
        model.follow(.init(owner: owner, couple: couple))

        phone.setFull(true)
        #expect(!model.give())
        await model.deliver()
        #expect(await server.sends.isEmpty)
        #expect(model.coupleToGive == couple)
    }

    // MARK: Beginnings

    @Test func anotherStartNeverCutsWhatWasWritten() {
        let model = model()
        model.follow(.init(owner: owner))
        model.write(String(repeating: "ø", count: 500))
        let words = model.unfinished.text
        #expect(model.room == 0)
        for _ in WaitingLetterStart.allCases {
            model.offerAnotherStart()
            #expect(model.unfinished.text == words)
            #expect(model.room >= 0)
        }
    }

    @Test func aWordAddedInTheMiddleOfAFullSentenceCostsOnlyItself() {
        let full = String(repeating: "a", count: 100) + " " + String(repeating: "b", count: 89)
        let longer = String(repeating: "a", count: 100) + " more" + " " + String(repeating: "b", count: 89)
        #expect(WaitingLetter.limited(longer, from: full, after: nil) == full)
    }

    // MARK: The wrong person, and a partner who is no longer new

    /// The author changed their mind after a leave that failed, and an ordinary end came later.
    @Test func aLaterEndTakesALetterWhoseWrongPersonStayed() async {
        let model = written()
        model.follow(.init(owner: owner, couple: couple))
        #expect(await !model.leaveWrongPerson())

        model.follow(.init(owner: owner, ended: .init(couple: couple, date: started.addingTimeInterval(3 * 86_400))))
        #expect(model.letter == nil)
        #expect(files.isEmpty)
    }

    @Test func theLetterStaysThirtyDaysAfterTheWrongPersonHoweverOldTheInvitation() async {
        let day: TimeInterval = 86_400
        written().invitationRunsOut(at: started)
        let late = started.addingTimeInterval(29 * day)
        model(now: late).follow(.init(owner: owner, couple: couple))
        let later = started.addingTimeInterval(65 * day)
        let model = self.model(now: later)
        model.follow(.init(owner: owner, couple: couple))
        #expect(await !model.leaveWrongPerson())

        let ended = WaitingLetterModel.Circumstances(
            owner: owner, ended: .init(couple: couple, date: later.addingTimeInterval(60))
        )
        self.model(now: later.addingTimeInterval(29 * day)).follow(ended)
        #expect(files.count == 1)
        self.model(now: later.addingTimeInterval(31 * day)).follow(ended)
        #expect(files.isEmpty)
    }

    /// The day the partner joins and the day after, in this phone's days.
    @Test func aPartnerIsNewForTwoDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        func march(_ day: Int, at hour: Int) throws -> Date {
            let midnight = try #require(calendar.nextDate(
                after: started, matching: DateComponents(month: 3, day: day), matchingPolicy: .nextTime
            ))
            return try #require(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: midnight))
        }
        let evening = try march(27, at: 23)
        let letter = WaitingLetter(startedAt: evening).offered(to: couple, on: evening)
        // The clocks go forward on the 28th, so that day has 23 hours.
        #expect(try letter.isPartnerNew(on: march(28, at: 23), calendar: calendar))
        #expect(try !letter.isPartnerNew(on: march(29, at: 0), calendar: calendar))
    }

    /// Until the access check has answered, no couple means only that nothing is known.
    @Test func nothingIsDecidedBeforeTheAccessCheckHasAnswered() {
        written().follow(.init(owner: owner, couple: couple))
        let next = model(now: started.addingTimeInterval(86_400))
        next.follow(.init(
            owner: owner, ended: .init(couple: couple, date: started.addingTimeInterval(60)), isKnown: false
        ))
        #expect(next.sentenceCount == 1)
        next.follow(.init(owner: owner, couple: couple))
        #expect(next.coupleToGive == couple)
    }
}
