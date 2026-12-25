import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// A letter with a photo whose first try got no answer. The mailbox is the real one, with its file
/// cache in a temporary folder and a fake server.
@MainActor
struct LetterPhotoRetryTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let me = UUID()

    /// Keeps the first letter under each id, as `send_letter` does, and names its photo after the
    /// operation that reserved it, as `MediaUploader` does.
    private actor Server: MailGateway {
        enum Fault { case losesRequests, losesAnswers }

        private(set) var stored: [Letter] = []
        /// The bytes of each stored letter's photo, in the same order.
        private(set) var photos: [Data?] = []
        private var fault: Fault?
        private let author: UUID

        init(author: UUID) {
            self.author = author
        }

        func fail(_ fault: Fault?) { self.fault = fault }

        // The protocol's calls go to a server, so they are async even where this fake answers at once.
        // swiftlint:disable async_without_await
        func send(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? {
            if fault == .losesRequests { throw URLError(.notConnectedToInternet) }
            if !stored.contains(where: { $0.id == letter.id }) {
                stored.append(Letter(
                    id: letter.id, authorUserID: author, recipientUserID: UUID(),
                    templateKey: letter.content.templateKey, body: letter.content.trimmedBody,
                    mediaAssetID: photo.map { _ in letter.operations.reserve.id }, deliveryKind: .now, deliverAt: nil,
                    state: .delivered, deliveredAt: .now, openedAt: nil, createdAt: .now
                ))
                photos.append(photo?.data)
            }
            if fault == .losesAnswers { throw URLError(.timedOut) }
            return stored.first { $0.id == letter.id }
        }

        func change(_ letter: LetterSend, photo: MemoryUploadMedia?, coupleID: UUID) async throws -> Letter? { nil }
        func open(id: UUID) async throws -> Letter { throw URLError(.badServerResponse) }
        func delete(id: UUID, unsending: Bool, operation: SyncClientOperation) async throws {}
        func olderLetters(in list: MailboxTab, before: LetterCursor, limit: Int) async throws -> MailPage { MailPage() }
        func deliveryOptions(at now: Date) async throws -> MailDeliveryOptions { MailDeliveryOptions() }
        // swiftlint:enable async_without_await
    }

    /// How the phone learns that the first try reached the server.
    enum Discovery: CaseIterable {
        case nextAnswer, feed
        /// The next try gets no answer either. Then the feed shows the letter.
        case feedAfterAnotherTry
    }

    private func discover(
        _ discovery: Discovery, _ server: Server, _ mail: MailViewModel, _ cache: FileMailCache
    ) async {
        if discovery == .nextAnswer { await server.fail(nil) }
        if discovery != .feed { await mail.send() }
        if discovery != .nextAnswer { await show(await server.stored, in: mail, cache) }
    }

    /// The live feed stores the sent letters, and Mail reads them.
    private func show(_ sent: [Letter], in mail: MailViewModel, _ cache: FileMailCache) async {
        await cache.save(MailSnapshot(sent: MailPage(letters: sent)), ownerUserID: me)
        await mail.reload()
    }

    private func mail(_ server: Server) async -> (MailViewModel, FileMailCache) {
        let cache = FileMailCache(directoryURL: directory)
        let mail = MailViewModel(cache: cache, gateway: server, evictPhotos: { _ in })
        await mail.configure(ownerUserID: me, coupleID: UUID())
        return (mail, cache)
    }

    /// Picks a photo of one color and returns the bytes that go to the server.
    private func pick(_ color: UIColor, in mail: MailViewModel) async throws -> Data {
        let size = CGSize(width: 8, height: 8)
        let picture = UIGraphicsImageRenderer(size: size).pngData { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        #expect(await mail.composer.pickPhoto(picture))
        return try #require(mail.composer.photo)
    }

    /// The first try, with a red photo, ends in `fault`. The author has read that it failed.
    private func firstTry(
        endingIn fault: Server.Fault, _ server: Server, _ mail: MailViewModel
    ) async throws -> Data {
        mail.composer.choose(LetterTemplate(.missYou))
        mail.composer.updateBody("See you.")
        let photo = try await pick(.red, in: mail)
        await server.fail(fault)
        await mail.send()
        let failed = try #require(mail.notice)
        #expect(mail.takeNotice(failed.id) == (fault == .losesRequests ? .sendOffline : .sendFailed))
        return photo
    }

    @Test(arguments: Discovery.allCases)
    func anotherPhotoAfterALostAnswerStaysAndTheAuthorIsTold(_ discovery: Discovery) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server(author: me)
        let (mail, cache) = await mail(server)
        let first = try await firstTry(endingIn: .losesAnswers, server, mail)
        let second = try await pick(.blue, in: mail)
        #expect(first != second)

        await discover(discovery, server, mail, cache)
        #expect(mail.notice?.error == .changesNotAdded)
        #expect(mail.composer.photo == second)
        #expect(mail.composer.draft?.content.trimmedBody == "See you.")
        #expect(mail.composer.draft?.pendingSend == nil)
        #expect(mail.composer.sentLetterID == nil)

        // Sending what stayed makes a second letter with the new photo in it.
        await server.fail(nil)
        await mail.send()
        #expect(mail.composer.draft == nil)
        #expect(await server.photos == [first, second])
    }

    @Test(arguments: Discovery.allCases)
    func theSamePhotoAfterALostAnswerCountsAsSent(_ discovery: Discovery) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server(author: me)
        let (mail, cache) = await mail(server)
        let photo = try await firstTry(endingIn: .losesAnswers, server, mail)

        await discover(discovery, server, mail, cache)
        #expect(mail.composer.draft == nil)
        #expect(await mail.composer.sentLetterID == server.stored.first?.id)
        #expect(mail.notice?.error != .changesNotAdded)
        #expect(await server.photos == [photo])
    }

    @Test func anotherPhotoGoesInTheLetterWhenTheFirstTryNeverReachedTheServer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = Server(author: me)
        let (mail, _) = await mail(server)
        _ = try await firstTry(endingIn: .losesRequests, server, mail)
        let second = try await pick(.blue, in: mail)

        await server.fail(nil)
        await mail.send()
        #expect(mail.composer.draft == nil)
        #expect(mail.notice == nil)
        #expect(await server.photos == [second])
    }

    // MARK: A draft from version 1.0.2

    private let letterID = UUID()
    private let sentPhotoID = UUID()
    private let reserveID = UUID()

    /// The files 1.0.2 leaves after a send of `sentPhotoID` with no answer, now with `photoID` in the draft.
    private func leaveDraft(with photoID: UUID, _ photo: Data) throws {
        func content(_ photo: UUID) -> String {
            """
            {"templateKey": "miss_you", "body": "See you.", "delivery": {"now": {}}, "photo": {"id": "\(photo)",
             "mimeType": "image/jpeg", "fileExtension": "jpg", "width": 8, "height": 8}}
            """
        }
        func operation(_ id: UUID) -> String {
            #"{"id": "\#(id)", "clientID": "\#(UUID())", "clientSequence": 7, "localCreatedAt": 819849600}"#
        }
        let file = """
        {"schemaVersion": 5, "ownerUserID": "\(me)", "value": {"content": \(content(photoID)), "step": 3,
         "pendingSend": {"id": "\(letterID)", "content": \(content(sentPhotoID)), "operations": {
           "reserve": \(operation(reserveID)), "finalize": \(operation(UUID())), "send": \(operation(UUID()))}},
         "deliveryIsChosen": false, "keepsMeeting": false, "unconfirmed": false}}
        """
        let owner = me.uuidString.lowercased()
        let photoFile = "\(owner).\(photoID.uuidString.lowercased()).draft-photo"
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(file.utf8).write(to: directory.appendingPathComponent("\(owner).draft.json"))
        try photo.write(to: directory.appendingPathComponent(photoFile))
    }

    @Test(arguments: [true, false])
    func aDraftFromTheReleasedAppIsJudgedTheSameWay(hasAnotherPhoto: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let photo = Data("photo".utf8)
        try leaveDraft(with: hasAnotherPhoto ? UUID() : sentPhotoID, photo)
        let (mail, cache) = await mail(Server(author: me))
        #expect(mail.composer.draft?.pendingSend?.id == letterID)
        #expect(mail.composer.photo == photo)

        let sent = Letter(
            id: letterID, authorUserID: me, recipientUserID: UUID(), templateKey: .missYou, body: "See you.",
            mediaAssetID: reserveID, deliveryKind: .now, deliverAt: nil, state: .delivered, deliveredAt: .now,
            openedAt: nil, createdAt: .now
        )
        await show([sent], in: mail, cache)
        #expect(mail.notice?.error == (hasAnotherPhoto ? .changesNotAdded : nil))
        #expect(mail.composer.photo == (hasAnotherPhoto ? photo : nil))
        #expect(mail.composer.sentLetterID == (hasAnotherPhoto ? nil : letterID))
    }
}
