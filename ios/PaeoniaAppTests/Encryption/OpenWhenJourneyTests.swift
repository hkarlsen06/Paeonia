#if DEBUG && targetEnvironment(simulator)
import Combine
@preconcurrency import ConvexMobile
import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

private typealias Failure = SimulatorProofFailure

/// Run alone with scripts/encryption-proof/app-offline, which starts a local Convex for this test.
/// Two people pair, and "Open when" letters go through the app's own composer, live feed, cache
/// and encryption on both sides. The helper reads the server's tables afterward.
@MainActor
struct OpenWhenJourneyTests {
    @Test(.enabled(if: SimulatorProof.Journey.offline.directory != nil))
    func twoPartnersWriteKeepAndOpenLetters() async throws {
        try await SimulatorProof.run(.offline, rehearse)
    }

    private func rehearse(_ pair: SimulatorProof) async throws {
        guard let marker = pair.marker, let invitation = pair.automaticInvite else { throw Failure.handoff }
        let files = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        defer { try? FileManager.default.removeItem(at: files) }
        let review = EncryptedReviewJourneyTests()
        let alice = try review.isolatedTester(pair.first, name: "First " + marker, host: pair.host, files: files)
        let bob = try review.isolatedTester(pair.second, name: "Second " + marker, host: pair.host, files: files)
        defer {
            for tester in [alice, bob] {
                tester.client.encryption.lock()
                tester.store.clean()
            }
        }
        let couple = try await review.pairPrivately(alice, bob, invitation: invitation)

        let writer = Phone(alice, couple: couple, files: files.appending(path: "writer"))
        let reader = Phone(bob, couple: couple, files: files.appending(path: "reader"))
        let tablet = Phone(bob, couple: couple, files: files.appending(path: "tablet"))
        defer { [writer, reader, tablet].forEach { $0.close() } }
        for (phone, login) in [(writer, pair.first), (reader, pair.second), (tablet, pair.second)] {
            try await phone.open(host: pair.host, token: login.token)
        }

        try await waitsForThePartnersUpdate(writer, alice: alice, bob: bob)
        let first = try await sendsAndChanges(writer, reader: reader)
        try await staysHiddenFromAnOlderApp(first, alice: alice, bob: bob)
        let second = try await survivesClosingWhileSending(writer, alice, couple: couple, host: pair)
        try await opensOnTwoDevices(first, reader: reader, tablet: tablet, files: files)
        try await survivesClosingWhileOpening(second, reader: reader, tablet: tablet)
        try await keepsTheLast(writer, reader: reader, tablet: tablet, opened: [first, second])
    }

    /// Bob's phone still runs a version without these letters. Then it updates.
    private func waitsForThePartnersUpdate(
        _ writer: Phone, alice: EncryptedReviewJourneyTests.Tester, bob: EncryptedReviewJourneyTests.Tester
    ) async throws {
        try await register(alice, updated: true)
        try await register(bob, updated: false)
        await writer.mail.loadDeliveryOptions()
        guard writer.mail.partnerNeedsUpdate else { throw Failure.stage("older partner not noticed") }
        writer.mail.composer.pickEnvelope(.missMe)
        guard writer.mail.composer.choose(LetterTemplate(.missYou)) else { throw Failure.stage("card") }
        writer.mail.composer.updateBody("Rehearsal one")
        await writer.mail.send()
        guard writer.mail.notice?.error == .partnerNeedsUpdate, writer.mail.sent.isEmpty,
              writer.mail.composer.draft?.content.delivery == .openWhen(.missMe) else {
            throw Failure.stage("older partner not refused")
        }
        try await register(bob, updated: true)
        await writer.mail.loadDeliveryOptions()
        guard !writer.mail.partnerNeedsUpdate else { throw Failure.stage("update not noticed") }
    }

    /// The letter from the refused send goes now, with a photo, and then gets another envelope.
    private func sendsAndChanges(_ writer: Phone, reader: Phone) async throws -> UUID {
        await writer.mail.pickPhoto(try EncryptedMediaTests.photo())
        await writer.mail.send()
        guard writer.mail.composer.draft == nil else { throw Failure.stage("send kept the draft") }
        try await wait("sent list") { !writer.mail.sent.isEmpty }
        guard let sent = writer.mail.sent.first, sent.isForLater, sent.occasion == .missMe else {
            throw Failure.stage("sent envelope")
        }
        guard sent.body == "Rehearsal one" else { throw Failure.stage("sent note") }
        guard sent.mediaAssetID != nil else { throw Failure.stage("sent photo") }
        try await wait("envelope") { reader.mail.forLater.first?.occasion == .missMe }
        guard let envelope = reader.mail.forLater.first, envelope.id == sent.id, envelope.body == nil,
              envelope.templateKey == nil, envelope.mediaAssetID == nil, envelope.createdAt == nil,
              reader.mail.waiting.isEmpty, reader.mail.received.isEmpty else {
            throw Failure.stage("envelope holds more")
        }

        guard writer.mail.change(sent) else { throw Failure.stage("change") }
        writer.mail.composer.pickEnvelope(.badDay)
        writer.mail.composer.updateBody("Rehearsal one, changed")
        await writer.mail.send()
        guard writer.mail.composer.draft == nil else { throw Failure.stage("save the change") }
        try await wait("changed envelope") { reader.mail.forLater.first?.occasion == .badDay }
        guard reader.mail.forLater.count == 1 else { throw Failure.stage("one letter") }
        return sent.id
    }

    /// Version 1.0.1 asks for Mail and opens letters without `p_open_when`.
    private func staysHiddenFromAnOlderApp(
        _ letter: UUID, alice: EncryptedReviewJourneyTests.Tester, bob: EncryptedReviewJourneyTests.Tester
    ) async throws {
        for tester in [alice, bob] {
            let mail: MailSnapshot = try await tester.client.query("letters:get_letters")
            guard mail.letters.isEmpty, mail.forLater == nil else { throw Failure.stage("older app shows it") }
        }
        do {
            let _: Letter = try await bob.client.mutation(
                "letters:open_letter", args: ["p_letter_id": letter.uuidString]
            )
        } catch PaeoniaConvexError.server {
            return
        }
        throw Failure.stage("older app opened it")
    }

    /// The server stores the letter, and the app closes before it hears so.
    private func survivesClosingWhileSending(
        _ writer: Phone, _ alice: EncryptedReviewJourneyTests.Tester, couple: UUID, host: SimulatorProof
    ) async throws -> UUID {
        let closing = Phone(alice, couple: couple, files: writer.files, losesAnswers: true)
        await closing.mail.configure(ownerUserID: alice.user, coupleID: couple)
        closing.mail.composer.pickEnvelope(.own("Rehearsal when it snows"))
        guard closing.mail.composer.choose(LetterTemplate(.blank)) else { throw Failure.stage("second card") }
        closing.mail.composer.updateBody("Rehearsal two")
        await closing.mail.send()
        guard let pending = closing.mail.composer.draft?.pendingSend?.id else { throw Failure.stage("lost answer") }

        let reopened = Phone(alice, couple: couple, files: writer.files)
        defer { reopened.close() }
        try await reopened.open(host: host.host, token: host.first.token)
        try await wait("settled draft") {
            reopened.mail.composer.draft == nil && reopened.mail.sent.first?.id == pending
        }
        guard Set(reopened.mail.sent.map(\.id)).count == 2, reopened.mail.sent.count == 2 else {
            throw Failure.stage("sent twice")
        }
        return pending
    }

    private func opensOnTwoDevices(_ letter: UUID, reader: Phone, tablet: Phone, files: URL) async throws {
        try await wait("both devices") { reader.mail.forLater.count == 2 && tablet.mail.forLater.count == 2 }
        guard let here = reader.mail.letter(id: letter), let there = tablet.mail.letter(id: letter) else {
            throw Failure.stage("envelopes")
        }
        guard let opened = await reader.mail.open(here), opened.body == "Rehearsal one, changed",
              opened.occasion == .badDay, opened.templateKey == .missYou, let photo = opened.mediaAssetID else {
            throw Failure.stage("open")
        }
        try await wait("moved to the letters") {
            !reader.mail.forLater.contains { $0.id == letter } && reader.mail.received.first?.id == letter
        }
        // The tablet still showed the envelope when the person tapped it there.
        guard let again = await tablet.mail.open(there), again.body == opened.body,
              again.openedAt == opened.openedAt else { throw Failure.stage("open again") }
        let images = MemoryMediaImageService(client: reader.client, directoryURL: files.appending(path: "photos"))
        let context = MediaReadContext(.letter, parentID: letter, authorID: opened.authorUserID)
        // The composer compressed it, so the bytes differ from the picked ones.
        guard let data = await images.imageData(for: photo, context: context),
              UIImage(data: data)?.size == CGSize(width: 20, height: 10) else { throw Failure.stage("photo") }
    }

    /// The server opens the letter, and the app closes before it is stored. It waits in the mailbox.
    private func survivesClosingWhileOpening(_ letter: UUID, reader: Phone, tablet: Phone) async throws {
        _ = try await reader.gateway.open(id: letter)
        for phone in [reader, tablet] {
            try await wait("opened elsewhere") {
                phone.mail.forLater.isEmpty && phone.mail.received.first?.body == "Rehearsal two"
            }
            guard phone.mail.received.first?.envelopeLine == "Rehearsal when it snows" else {
                throw Failure.stage("own words")
            }
        }
    }

    private func keepsTheLast(_ writer: Phone, reader: Phone, tablet: Phone, opened: Set<UUID>) async throws {
        writer.mail.composer.pickEnvelope(.cantSleep)
        guard writer.mail.composer.choose(LetterTemplate(.goodNight)) else { throw Failure.stage("third card") }
        writer.mail.composer.updateBody("Rehearsal three")
        await writer.mail.send()
        try await wait("kept") {
            [reader, tablet].allSatisfy { $0.mail.forLater.map(\.occasion) == [.cantSleep] }
        }
        // The author sees which ones were opened, and that the last one was not.
        try await wait("statuses") {
            Set(writer.mail.sent.filter { $0.state == .opened }.map(\.id)) == opened
                && writer.mail.sent.first?.isForLater == true
        }
        guard reader.mail.waiting.isEmpty else { throw Failure.stage("last letter") }
        // The author was still asked whether to unsend one when the partner opened it.
        guard let read = writer.mail.sent.first(where: { $0.state == .opened }) else { throw Failure.stage("read") }
        guard !(await writer.mail.delete(read, unsending: true)), writer.mail.notice?.error == .unsendTooLate,
              writer.mail.letter(id: read.id) != nil else { throw Failure.stage("unsent an opened letter") }
        // An older app reads the opened ones like any other letters.
        let older: MailSnapshot = try await reader.client.query("letters:get_letters")
        guard Set(older.letters.map(\.id)) == opened,
              older.letters.allSatisfy({ $0.deliveryKind == nil && $0.occasion == nil && $0.body != nil }) else {
            throw Failure.stage("older app after opening")
        }
    }

    private func register(_ tester: EncryptedReviewJourneyTests.Tester, updated: Bool) async throws {
        let token = tester.user.encryptionID.replacing("-", with: "")
        let push = token + token
        if updated {
            let _: UUID = try await tester.client.mutation("identity:register_user_device", args: RegisterDeviceRequest(
                pushToken: push, apnsEnvironment: "sandbox", locale: "nb_NO", timeZoneID: "Europe/Oslo",
                appVersion: "1.0.2", voipPushToken: nil
            ))
            return
        }
        let older: [String: String?] = [
            "p_platform": "ios", "p_push_token": push, "p_apns_environment": "sandbox", "p_app_version": "1.0.1",
            "p_voip_push_token": nil,
        ]
        let _: UUID = try await tester.client.mutation("identity:register_user_device", args: older)
    }

    /// The lists on a phone settle a moment after a write, since a live result can overtake the
    /// phone's own reading of them.
    private func wait(_ stage: StaticString, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure.stage(stage) }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}

/// One installation of the app as far as Mail goes: its view model, stored files and live feed.
@MainActor
private final class Phone {
    let mail: MailViewModel
    let gateway: any MailGateway
    let client: PaeoniaConvexClient
    let files: URL
    private let user: UUID
    private let couple: UUID
    private let cache: FileMailCache
    private var tasks: [Task<Void, Never>] = []

    init(_ tester: EncryptedReviewJourneyTests.Tester, couple: UUID, files: URL, losesAnswers: Bool = false) {
        user = tester.user
        client = tester.client
        self.couple = couple
        self.files = files
        cache = FileMailCache(directoryURL: files)
        let live = LiveMailGateway(
            client: tester.client,
            uploader: LiveMemoryMediaUploadService(client: tester.client, isSignedIn: { true })
        )
        gateway = losesAnswers ? LostAnswers(live: live) : live
        mail = MailViewModel(cache: cache, gateway: gateway, evictPhotos: { _ in })
    }

    /// Runs what the app runs while it is open.
    func open(host: URL, token: String) async throws {
        await mail.configure(ownerUserID: user, coupleID: couple)
        let socket = LetterSocket(host: host, token: token)
        try await socket.login()
        let live = LiveQueryService(transport: socket, encryption: client.encryption)
        let session = SyncSession(userID: user, activeCoupleID: couple)
        tasks = [
            Task { [mail] in await mail.observeStoreChanges() },
            Task { [cache] in await MailLiveFeed(cache: cache).run(session: session, live: live) },
        ]
    }

    func close() {
        tasks.forEach { $0.cancel() }
        tasks = []
    }
}

/// Sends for real and never tells the app that it did.
private struct LostAnswers: MailGateway {
    let live: LiveMailGateway

    func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        _ = try await live.send(letter, photo: photo, coupleID: coupleID)
        throw URLError(.networkConnectionLost)
    }

    func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
        try await live.change(letter, photo: photo, coupleID: coupleID)
    }

    func open(id: UUID) async throws -> Letter { try await live.open(id: id) }

    func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {
        try await live.delete(id: id, unsending: unsending, operation: operation)
    }

    func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage {
        try await live.olderLetters(in: list, before: before, limit: limit)
    }

    func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions {
        try await live.deliveryOptions(at: now)
    }
}

/// The app's live connection signs in through Clerk. This one hands the test's token to the same client.
nonisolated private struct TokenAuth: ConvexMobile.AuthProvider {
    let token: String
    func login(onIdToken: @Sendable @escaping (String?) -> Void) -> Bool { true }
    func loginFromCache(onIdToken: @Sendable @escaping (String?) -> Void) -> Bool { true }
    func extractIdToken(from authResult: Bool) -> String { token }
    func logout() {}
}

nonisolated private final class LetterSocket: LiveQueryTransport, @unchecked Sendable {
    private let client: ConvexClientWithAuth<Bool>

    init(host: URL, token: String) {
        client = ConvexClientWithAuth(deploymentUrl: host.absoluteString, authProvider: TokenAuth(token: token))
    }

    func login() async throws {
        guard case .success = await client.loginFromCache() else { throw Failure.login }
    }

    func updates(
        path: String, args: [String: String]
    ) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream { stream in
            let task = Task {
                do {
                    let encoded = args.mapValues {
                        ConvexLiveTransport.PreEncodedArgument(json: $0) as ConvexEncodable?
                    }
                    for try await frame in client.subscribe(to: path, with: encoded, yielding: LiveJSON.self).values {
                        stream.yield(.value(try frame.normalizedData()))
                    }
                    stream.finish()
                } catch {
                    stream.finish(throwing: error)
                }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
