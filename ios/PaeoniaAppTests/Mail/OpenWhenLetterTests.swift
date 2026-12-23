import Foundation
import Testing
@testable import PaeoniaApp

/// "Open when" letters on the phone, with the real file cache in a temporary folder.
@MainActor
struct OpenWhenLetterTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let me = UUID()
    private let partner = UUID()

    private final class Operations: SyncClientOperationProviding {
        func makeOperation() -> SyncClientOperation {
            SyncClientOperation(clientID: UUID(), clientSequence: 1)
        }
    }

    /// Opens `letter`, and refuses every "Open when" letter, as it does while the partner's apps are too
    /// old, and every unsending, as it does once the letter arrived.
    private actor Server: MailGateway {
        private let letter: Letter?
        private let options: MailDeliveryOptions?
        private let refusal: String

        init(letter: Letter? = nil, options: MailDeliveryOptions? = nil, refusal: String = "55000") {
            self.letter = letter
            self.options = options
            self.refusal = refusal
        }

        // The protocol's calls go to a server, so they are async even where this fake answers at once.
        // swiftlint:disable async_without_await
        func open(id: UUID) async throws -> Letter {
            guard let letter else { throw URLError(.notConnectedToInternet) }
            return letter
        }
        func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
            throw PaeoniaConvexError.server(code: refusal, message: "not now")
        }
        func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
            throw PaeoniaConvexError.server(code: refusal, message: "not now")
        }
        func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {
            if unsending { throw PaeoniaConvexError.server(code: "40001", message: "letter already arrived") }
        }
        func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage { MailPage() }
        func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions {
            guard let options else { throw URLError(.notConnectedToInternet) }
            return options
        }
        // swiftlint:enable async_without_await
    }

    /// A new cache each call, as after the app was closed and opened again.
    private func mail(_ server: Server = Server(), holding snapshot: MailSnapshot? = nil) async -> MailViewModel {
        let cache = FileMailCache(directoryURL: directory)
        if let snapshot { await cache.save(snapshot, ownerUserID: me) }
        let mail = MailViewModel(
            cache: cache, gateway: server, operationProvider: Operations(), evictPhotos: { _ in }
        )
        await mail.configure(ownerUserID: me, coupleID: UUID())
        return mail
    }

    private func letter(
        id: UUID = UUID(), mine: Bool, _ state: LetterState, occasion: LetterOccasion?, body: String? = nil
    ) -> Letter {
        Letter(
            id: id, authorUserID: mine ? me : partner, recipientUserID: mine ? partner : me,
            templateKey: body.map { _ in .missYou }, body: body, mediaAssetID: nil, deliveryKind: .openWhen,
            deliverAt: nil, state: state, deliveredAt: state == .opened ? .now : nil,
            openedAt: state == .opened ? .now : nil, createdAt: body.map { _ in .now }, occasion: occasion
        )
    }

    private func reopened(after composer: LetterComposer) async -> LetterDraft? {
        // Reads after the writes still queued, then starts over from the phone's storage.
        await composer.load(ownerUserID: me)
        return await mail().composer.draft
    }

    @Test func theEnvelopeIsKeptBeforeThereIsACard() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let composer = await mail().composer
        composer.pickEnvelope(.badDay)
        composer.updateStep(.template)

        let kept = try #require(await reopened(after: composer))
        #expect(kept.content.delivery == .openWhen(.badDay))
        #expect(kept.step == .template)
        #expect(kept.awaitsCard == true)

        composer.choose(LetterTemplate(.goodNight))
        #expect(composer.draft?.awaitsCard == nil)
        #expect(composer.draft?.content.body == LetterTemplate(.goodNight).startingBody)
        #expect(composer.draft?.content.delivery == .openWhen(.badDay))
    }

    @Test func nothingIsKeptForAnOrdinaryEnvelopeOrAnEmptyLine() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let composer = await mail().composer
        composer.pickEnvelope(nil)
        composer.pickEnvelope(.own(String(localized: .mailOccasionOwnStart)))
        #expect(composer.draft == nil)
        composer.pickEnvelope(.own("Open when it snows"))
        #expect(composer.draft != nil)
        composer.pickEnvelope(nil)
        #expect(composer.draft == nil)
        #expect(await reopened(after: composer) == nil)
    }

    @Test func anOpenedLetterLeavesTheOnesForLaterAndIsCountedNowhereBefore() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let id = UUID()
        let envelope = letter(id: id, mine: false, .sealed, occasion: nil)
        let opened = letter(id: id, mine: false, .opened, occasion: nil, body: "Call me.")
        let mail = await mail(Server(letter: opened), holding: MailSnapshot(forLater: [envelope]))
        #expect(mail.forLater == [envelope])
        #expect(mail.waiting.isEmpty)
        #expect(mail.received.isEmpty)
        // This phone can't read what stands on it, and it can be opened all the same.
        #expect(envelope.envelopeLine == String(localized: .mailOccasionUnreadable))

        #expect(await mail.open(envelope) == opened)
        #expect(mail.forLater.isEmpty)
        #expect(mail.received.map(\.id) == [id])
    }

    @Test func openingWithoutAConnectionKeepsTheLetterSealed() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let envelope = letter(mine: false, .sealed, occasion: .cantSleep)
        let mail = await mail(holding: MailSnapshot(forLater: [envelope]))
        #expect(await mail.open(envelope) == nil)
        #expect(mail.notice?.error == .openOffline)
        #expect(mail.forLater == [envelope])
    }

    @Test func aPartnerOnAnOlderVersionStopsTheLetterAndKeepsIt() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mail = await mail(Server(options: MailDeliveryOptions(takesOpenWhen: false)))
        // Nothing is known yet, so the author can write.
        #expect(!mail.partnerNeedsUpdate)
        mail.composer.pickEnvelope(.missMe)
        mail.composer.choose(LetterTemplate(.missYou))

        await mail.send()

        #expect(mail.notice?.error == .partnerNeedsUpdate)
        #expect(mail.composer.draft?.content.delivery == .openWhen(.missMe))
        #expect(mail.partnerNeedsUpdate)
    }

    @Test func aLetterOneTooManyIsKeptAndSaysWhy() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let mail = await mail(Server(options: MailDeliveryOptions(), refusal: "54000"))
        mail.composer.pickEnvelope(.missMe)
        mail.composer.choose(LetterTemplate(.missYou))
        await mail.send()
        #expect(mail.notice?.error == .tooManyForLater)
        #expect(mail.composer.draft?.content.delivery == .openWhen(.missMe))
    }

    /// The question "Unsend this letter?" was on screen when the partner opened it.
    @Test func aLetterThatWasOpenedFirstIsNotUnsentButCanStillBeDeleted() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let sent = letter(mine: true, .sealed, occasion: .badDay, body: "Look up.")
        let mail = await mail(holding: MailSnapshot(sent: MailPage(letters: [sent])))
        #expect(!(await mail.delete(sent, unsending: true)))
        #expect(mail.notice?.error == .unsendTooLate)
        #expect(mail.sent.map(\.id) == [sent.id])
        #expect(await mail.delete(sent, unsending: false))
        #expect(mail.sent.isEmpty)
    }

    @Test func aLetterThatAlreadyWaitsCanBeChangedWhateverThePartnerUses() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let sent = letter(mine: true, .sealed, occasion: .own("Open when it snows"), body: "Look up.")
        let mail = await mail(
            Server(options: MailDeliveryOptions(takesOpenWhen: false)),
            holding: MailSnapshot(sent: MailPage(letters: [sent]))
        )
        await mail.loadDeliveryOptions()
        #expect(mail.partnerNeedsUpdate)
        #expect(mail.change(sent))
        #expect(!mail.partnerNeedsUpdate)
        #expect(mail.composer.draft?.content.delivery == .openWhen(.own("Open when it snows")))
    }

    /// The server's copy of a sent letter ends the draft only when the envelope is the same too.
    @Test func theEnvelopeIsPartOfWhatTheServersLetterIsComparedWith() {
        var content = LetterContent(templateKey: .missYou, body: "Look up.")
        content.delivery = .openWhen(.own("  Open when  it snows "))
        #expect(content.matches(letter(mine: true, .sealed, occasion: .own("Open when it snows"), body: "Look up.")))
        #expect(content.matches(letter(mine: true, .sealed, occasion: nil, body: "Look up.")))
        #expect(!content.matches(letter(mine: true, .sealed, occasion: .missMe, body: "Look up.")))
        content.delivery = .now
        #expect(!content.matches(letter(mine: true, .sealed, occasion: .missMe, body: "Look up.")))
    }

    /// Version 1.0.0 wrote these files. An update must not lose the letter someone was writing.
    @Test func aDraftAndLettersFromVersion1StillOpen() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let owner = me.uuidString.lowercased()
        let draft = """
        {"schemaVersion":5,"ownerUserID":"\(me)","value":{"content":{"templateKey":"miss_you","body":"Three more",\
        "delivery":{"together":{}}},"step":3,"deliveryIsChosen":true,"keepsMeeting":false,"unconfirmed":false}}
        """
        let letters = """
        {"schemaVersion":5,"ownerUserID":"\(me)","value":{"waiting":[],"received":{"letters":[]},"sent":{"letters":[\
        {"id":"\(UUID())","author_user_id":"\(me)","recipient_user_id":"\(partner)","template_key":"blank",\
        "body":"Hi","delivery_kind":"together","state":"sealed","created_at":790000000}]}}}
        """
        try Data(draft.utf8).write(to: directory.appendingPathComponent("\(owner).draft.json"))
        try Data(letters.utf8).write(to: directory.appendingPathComponent("\(owner).letters.json"))

        let mail = await mail()
        #expect(mail.composer.draft?.content.body == "Three more")
        #expect(mail.composer.draft?.step == .delivery)
        #expect(mail.sent.map(\.body) == ["Hi"])
        #expect(mail.forLater.isEmpty)
    }
}
