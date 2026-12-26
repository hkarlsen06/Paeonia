import Foundation
import Testing
@testable import PaeoniaApp

/// Keeps the first letter under each id, as `send_letter` does. While `losesAnswers` is set, the
/// letter is stored and the answer never arrives.
private actor Server: TestMailGateway {
    private(set) var stored: [UUID: Letter] = [:]
    private var unsent: Set<UUID> = []
    private(set) var goodbyes: [SentGoodbye?] = []
    private var losesAnswers = false
    private var visitEnds: Date?
    private var options = MailDeliveryOptions()

    func shareClock(_ partnerTimeZoneID: String?) { options.partnerTimeZoneID = partnerTimeZoneID }
    func loseAnswers(_ losesAnswers: Bool) { self.losesAnswers = losesAnswers }
    /// Either partner made the visit longer.
    func move(to deliverAt: Date) { stored = stored.mapValues { Self.moved($0, to: deliverAt) } }
    /// The visit is longer than the author's phone knows.
    func visitLasts(until deliverAt: Date) { visitEnds = deliverAt }
    /// The author takes every letter back on another device.
    func unsendAll() {
        unsent.formUnion(stored.keys)
        stored = [:]
    }

    // The protocol's calls go to a server, so they are async even where this fake answers at once.
    // swiftlint:disable async_without_await
    func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        if unsent.contains(letter.id) { return nil }
        goodbyes.append(letter.goodbye)
        if stored[letter.id] == nil { stored[letter.id] = Self.letter(letter) }
        if let visitEnds { move(to: visitEnds) }
        if losesAnswers { throw URLError(.timedOut) }
        return stored[letter.id]
    }

    func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        stored[letter.id] = Self.letter(letter)
        return stored[letter.id]
    }

    func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions { options }
    // swiftlint:enable async_without_await

    private static func moved(_ letter: Letter, to deliverAt: Date) -> Letter {
        var moved = Letter(
            id: letter.id, authorUserID: letter.authorUserID, recipientUserID: letter.recipientUserID,
            templateKey: letter.templateKey, body: letter.body, mediaAssetID: nil, deliveryKind: letter.deliveryKind,
            deliverAt: deliverAt, state: .sealed, deliveredAt: nil, openedAt: nil, createdAt: letter.createdAt
        )
        moved.askedDeliverAt = letter.askedDeliverAt ?? letter.deliverAt
        return moved
    }

    private static func letter(_ letter: LetterSend) -> Letter {
        let deliverAt: Date? = if case let .at(date) = letter.content.delivery { date } else { nil }
        return Letter(
            id: letter.id, authorUserID: HiddenLetterTests.owner, recipientUserID: UUID(),
            templateKey: letter.content.templateKey, body: letter.content.trimmedBody, mediaAssetID: nil,
            deliveryKind: letter.content.delivery.kind, deliverAt: deliverAt, state: .sealed, deliveredAt: nil,
            openedAt: nil, createdAt: .now
        )
    }
}

/// A hidden letter is written while the partners are still together, so nothing may send it at
/// once, and its author has to hear how it went, because no screen shows it by itself.
@MainActor
struct HiddenLetterTests {
    nonisolated static let owner = UUID()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let visitID = UUID()

    private final class Operations: SyncClientOperationProviding {
        func makeOperation() -> SyncClientOperation { SyncClientOperation(clientID: UUID(), clientSequence: 1) }
    }

    private func mail(_ server: Server = Server()) async -> MailViewModel {
        let mail = MailViewModel(
            cache: FileMailCache(directoryURL: directory), gateway: server, operationProvider: Operations(),
            evictPhotos: { _ in }
        )
        await mail.configure(ownerUserID: Self.owner, coupleID: UUID())
        return mail
    }

    /// The live feed shows what the server has.
    private func showSent(_ server: Server, _ mail: MailViewModel) async {
        let sent = MailPage(letters: Array(await server.stored.values))
        await FileMailCache(directoryURL: directory).save(MailSnapshot(sent: sent), ownerUserID: Self.owner)
        await mail.reload()
    }

    private func day(_ days: Int) -> LockScreenCalendarDate {
        let date = Calendar.current.date(byAdding: .day, value: days, to: .now) ?? .now
        return LockScreenCalendarDate(containing: date, in: .current)
    }

    private func goodbye(in days: Int) -> LetterGoodbye { LetterGoodbye(day: day(days), visitIDs: [visitID]) }

    private func visits(from start: Int = -1, through end: Int) -> CoupleVisits {
        let raw = { (days: Int) in
            let day = day(days)
            return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        }
        return CoupleVisits(visits: [Visit(id: visitID, startDate: raw(start), endDate: raw(end))])
    }

    private func evening(in days: Int) -> LetterDelivery { .at(goodbye(in: days).evening(after: .now)) }

    // MARK: The draft

    @Test func theDraftSurvivesClosingThePageAndTheAppButAnEmptyOneDoesNot() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = await mail()
        #expect(await first.hideLetter(after: goodbye(in: 2)))
        #expect(first.isHidingLetter)
        first.composer.updateBody("Your scarf is on the chair.")
        first.composer.updateCard(LetterTemplate(.goodNight))
        #expect(first.closeHidingPage())
        #expect(await first.hideLetter(after: goodbye(in: 2)))
        let written = try #require(first.composer.draft)
        #expect(written.content.body == "Your scarf is on the chair.")
        await first.composer.load(ownerUserID: Self.owner)

        let second = await mail()
        #expect(second.composer.draft == written)
        second.composer.updateBody(" ")
        await second.composer.load(ownerUserID: Self.owner)
        #expect(await mail().composer.draft == nil)
    }

    @Test func anOrdinaryLetterWithSomethingInItIsAskedAboutAndStaysAsItIs() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mail = await mail()
        for change in [
            { $0.updateBody("Sleep well, and call me.") }, { $0.updateDelivery(.morning) },
        ] as [(LetterComposer) -> Void] {
            mail.composer.choose(LetterTemplate(.goodNight))
            change(mail.composer)
            let written = mail.composer.draft
            #expect(await !mail.hideLetter(after: goodbye(in: 2)))
            #expect(!mail.isHidingLetter)
            #expect(mail.composer.draft == written)
            mail.composer.discard()
        }
        // One with nothing but its card gives way.
        mail.composer.choose(LetterTemplate(.goodNight))
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        #expect(mail.composer.draft?.goodbye == goodbye(in: 2))
    }

    // MARK: When it arrives

    @Test func itNeverGoesAtOnceAlsoWhenItsTimePassed() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        #expect(mail.composer.draft?.content.delivery == evening(in: 2))
        mail.composer.updateDelivery(.now)
        #expect(mail.composer.draft?.content.delivery == evening(in: 2))

        mail.composer.updateBody("Your scarf is on the chair.")
        mail.composer.updateDelivery(.at(.now.addingTimeInterval(-60)))
        await mail.send()
        #expect(mail.notice?.error == .timePassed)
        #expect(await server.stored.isEmpty)
        #expect(mail.composer.draft?.content.delivery == evening(in: 2))
    }

    @Test func aVisitThatMovesTakesTheLetterAlongButKeepsALaterPickedTime() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let composer = await mail().composer
        #expect(composer.hide(after: goodbye(in: 2)))
        composer.followVisits(visits(through: 4))
        #expect(composer.draft?.goodbye == goodbye(in: 4))
        #expect(composer.draft?.content.delivery == evening(in: 4))

        let later = LetterDelivery.at(.now.addingTimeInterval(6 * 86_400))
        composer.updateDelivery(later)
        composer.followVisits(visits(through: 3))
        #expect(composer.draft?.goodbye == goodbye(in: 3))
        #expect(composer.draft?.content.delivery == later)
    }

    /// The server says at that moment whether the partner shares their location. During a visit its
    /// zone is the author's own, so the remembered one is used.
    @Test func thePartnersEveningIsSuggestedOnlyWhileTheServerSaysTheyShareTheirLocation() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        let kiritimati = try #require(TimeZone(identifier: "Pacific/Kiritimati"))
        let there = LetterDelivery.at(goodbye(in: 3).evening(after: .now, partnerZone: kiritimati))
        try #require(evening(in: 3) != there)
        mail.partnerZoneID = kiritimati.identifier
        #expect(await mail.hideLetter(after: goodbye(in: 3)))
        #expect(mail.composer.draft?.content.delivery == evening(in: 3))

        await server.shareClock(TimeZone.current.identifier)
        await mail.loadDeliveryOptions()
        #expect(mail.composer.draft?.content.delivery == there)
        mail.partnerZoneID = nil
        #expect(mail.composer.draft?.content.delivery == evening(in: 3))
        mail.partnerZoneID = kiritimati.identifier
        #expect(mail.composer.draft?.content.delivery == there)
        await server.shareClock(nil)
        await mail.loadDeliveryOptions()
        #expect(mail.composer.draft?.content.delivery == evening(in: 3))
    }

    // MARK: Once it is hidden

    @Test func usFollowsTheHiddenLetterAndAChangeToItStaysHidden() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        mail.composer.updateBody("Your scarf is on the chair.")
        await mail.send()
        #expect(mail.composer.sentIsHidden)
        let hidden = try #require(mail.composer.takeSentGoodbye())
        #expect(hidden.goodbye == goodbye(in: 2))
        #expect(mail.composer.takeSentGoodbye() == nil)

        mail.goodbyeLetter = hidden
        let letter = try #require(mail.letter(id: hidden.letterID))
        #expect(mail.change(letter))
        #expect(!mail.composer.changes(letter))
        // The visit got longer on this phone, and the server doesn't know yet.
        mail.composer.followVisits(visits(through: 4))
        #expect(mail.composer.draft?.content.delivery == evening(in: 4))
        #expect(mail.composer.changes(letter))
        mail.composer.updateBody("Your scarf is on the chair. So is your hat.")
        await mail.send()
        #expect(mail.composer.takeSentGoodbye()?.goodbye == goodbye(in: 4))
        #expect(await server.stored[letter.id]?.arrives(as: evening(in: 4)) == true)
    }

    /// Either partner made the visit longer while the page was open. The page shows the server's time,
    /// so saving new words doesn't bring the letter forward, but a time the author picks counts.
    @Test func aChangeShowsTheTimeTheServerMovedTheLetterTo() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        mail.composer.updateBody("Your scarf is on the chair.")
        await mail.send()
        mail.goodbyeLetter = mail.composer.takeSentGoodbye()
        #expect(mail.change(try #require(mail.sent.first)))
        mail.composer.updateBody("Your scarf is on the chair. So is your hat.")

        guard case let .at(moved) = evening(in: 4) else { return }
        await server.move(to: moved)
        await showSent(server, mail)
        #expect(mail.composer.draft?.content.delivery == .at(moved))
        let picked = LetterDelivery.at(.now.addingTimeInterval(8 * 86_400))
        mail.composer.updateDelivery(picked)
        await server.move(to: moved.addingTimeInterval(86_400))
        await showSent(server, mail)
        #expect(mail.composer.draft?.content.delivery == picked)
    }

    /// The visit lasts longer than this phone knew, so the server gives a later time back.
    @Test func aLetterTheServerMovedAtOnceIsNoOldTime() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        mail.composer.updateBody("Your scarf is on the chair.")
        guard case let .at(later) = evening(in: 5) else { return }
        await server.visitLasts(until: later)
        await mail.send()
        #expect(mail.notice == nil)
        #expect(mail.sent.first?.deliverAt == later)
        #expect(await server.goodbyes == [SentGoodbye(goodbye(in: 2), arrives: evening(in: 2), partnerZone: nil)])
    }

    /// The first try reached the server and its answer was lost, so the app said that it failed. The
    /// live feed then closes the page by itself.
    @Test(arguments: [true, false])
    func aLetterThatWasSavedAfterAllTellsItsAuthor(movesTime: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        mail.composer.updateBody("Your scarf is on the chair.")
        await server.loseAnswers(true)
        await mail.send()
        #expect(mail.takeNotice(try #require(mail.notice).id) == .sendFailed)
        if movesTime { mail.composer.updateDelivery(.at(.now.addingTimeInterval(6 * 86_400))) }

        await showSent(server, mail)
        #expect(mail.composer.draft == nil)
        #expect(mail.notice?.error == (movesTime ? .oldTimeSaved : .savedAfterAll))
        #expect(await mail.composer.takeSentGoodbye()?.letterID == server.stored.keys.first)
    }

    /// The same, and the author went on writing before they tried again.
    @Test func wordsWrittenAfterALostAnswerChangeTheSameLetter() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        mail.composer.updateBody("Your scarf is on the chair.")
        await server.loseAnswers(true)
        await mail.send()
        await server.loseAnswers(false)

        mail.composer.updateBody("Your scarf is on the chair. So is your hat.")
        await mail.send()
        #expect(mail.notice?.error == .changesNotAddedYet)
        #expect(mail.composer.draft?.content.body == "Your scarf is on the chair. So is your hat.")
        await mail.send()
        #expect(mail.composer.draft == nil)
        #expect(await server.stored.values.map(\.body) == ["Your scarf is on the chair. So is your hat."])
    }

    /// The same, and the letter was unsent on another device before the next try. The envelope must
    /// not close over a letter that is gone.
    @Test func aLetterUnsentElsewhereIsKeptAsANewOne() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server()
        let mail = await mail(server)
        #expect(await mail.hideLetter(after: goodbye(in: 2)))
        mail.composer.updateBody("Your scarf is on the chair.")
        await server.loseAnswers(true)
        await mail.send()
        await server.loseAnswers(false)
        await server.unsendAll()

        await mail.send()
        #expect(mail.notice?.error == .changeLetterGone)
        #expect(mail.composer.draft?.content.body == "Your scarf is on the chair.")
        #expect(mail.composer.draft?.goodbye == goodbye(in: 2))
        await mail.send()
        #expect(mail.composer.draft == nil)
        #expect(await server.stored.count == 1)
    }
}

// MARK: A letter the visit moved

extension HiddenLetterTests {
    /// Hidden for Sunday 28 March at 20:00, and the longer visit moved it to Tuesday 20:00, before or
    /// while its author has it open. `letters.goodbye.test.ts` has the same times.
    @Test(arguments: [false, true])
    func openingALetterTheVisitMovedLeavesItsTimeAlone(whileOpen: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let composer = await mail().composer
        let sunday = letter(arrives: try march(28, 20))
        let tuesday = letter(arrives: try march(30, 20), asked: try march(28, 20))
        let goodbye = LetterGoodbye(day: LockScreenCalendarDate(year: 2_027, month: 3, day: 28), visitIDs: [visitID])
        #expect(composer.startChange(of: whileOpen ? sunday : tuesday, goodbye: goodbye))
        if whileOpen { composer.followMove(of: tuesday, from: sunday) }

        // The phone hears of the longer visit, and then it ends a day sooner and is longer again.
        for end in ["2027-03-30", "2027-03-29", "2027-03-30"] {
            composer.followVisits(visits(through: end), now: try march(29, 12))
            #expect(composer.draft?.content.delivery == .at(try march(30, 20)))
            #expect(!composer.changes(tuesday))
        }
        composer.followVisits(visits(through: "2027-04-01"), now: try march(29, 12))
        #expect(composer.draft?.content.delivery == .at(try march(32, 20)))

        // Friday morning is picked for after that visit, whatever the letter was first set for, and stays
        // so however often the visit gets longer.
        composer.updateDelivery(.at(try march(33, 10)))
        composer.followVisits(visits(through: "2027-04-02"), now: try march(29, 12))
        #expect(composer.draft?.content.delivery == .at(try march(34, 10)))
        composer.followVisits(visits(through: "2027-04-03"), now: try march(29, 12))
        #expect(composer.draft?.content.delivery == .at(try march(35, 10)))
    }

    /// A time by this phone's clock, in days from the start of March 2027.
    private func march(_ day: Int, _ hour: Int) throws -> Date {
        try #require(Calendar.current.date(from: DateComponents(year: 2_027, month: 3, day: day, hour: hour)))
    }

    private func visits(through end: String) -> CoupleVisits {
        CoupleVisits(visits: [Visit(id: visitID, startDate: "2027-03-26", endDate: end)])
    }

    private func letter(arrives: Date, asked: Date? = nil) -> Letter {
        var letter = Letter(
            id: visitID, authorUserID: Self.owner, recipientUserID: UUID(), templateKey: .missYou, body: "Hi",
            mediaAssetID: nil, deliveryKind: .at, deliverAt: arrives, state: .sealed, deliveredAt: nil,
            openedAt: nil, createdAt: nil
        )
        letter.askedDeliverAt = asked
        return letter
    }
}
