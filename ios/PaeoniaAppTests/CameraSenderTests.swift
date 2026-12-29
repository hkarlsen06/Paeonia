import Foundation
import SQLite3
import Testing
import UIKit
@testable import PaeoniaApp

/// One picture from the camera, sent to several places. It must reach every ticked place once, no
/// other place, and never be lost. The outbox and the memories are the app's own, in one database.
@MainActor
struct CameraSenderTests {
    private let account = CameraSender.Account(userID: UUID(), coupleID: UUID())
    private let question = UUID()

    // MARK: - Where it goes

    /// A link closed "Send to", and one of the ticked questions has left the list since.
    @Test func aQuestionThatLeftTheListIsNoLongerTicked() {
        let kept = CameraQuestion(id: UUID(), title: "Kept", date: .now)
        var choice = CameraSendChoice(memoryTitle: "A trip")
        for place in [CameraPlace.justUs, .question(kept.id), .question(UUID())] { choice.toggle(place) }

        let shown = choice.listed(in: [kept])
        #expect(shown.places == [.justUs, .question(kept.id)])
        #expect(shown.memoryTitle == "A trip")
    }

    @Test(arguments: [
        [.justUs], [.story], [.memories], [.question],
        [.justUs, .memories], [.story, .memories], [.justUs, .story, .question],
        [.justUs, .story, .memories, .question],
    ] as [Set<Place>])
    func onlyTheTickedPlacesGetIt(ticked: Set<Place>) async throws {
        let phone = try Phone(account: account)
        #expect(await phone.send(choice(ticked)) != nil)
        #expect(try await phone.queuedPlaces(question: question) == ticked.sorted())
        let memories = try await phone.memories.load(ownerUserID: account.userID)
        #expect(memories.count == (ticked.contains(.memories) ? 1 : 0))
    }

    @Test func nothingTickedSendsNothing() async throws {
        let phone = try Phone(account: account)
        #expect(await phone.send(CameraSendChoice()) == nil)
        #expect(try await phone.queued().isEmpty)
    }

    /// "Just us" stays view once when the picture is also a memory, and the two share no file or id,
    /// so opening one never takes the other away.
    @Test func viewOnceStaysViewOnceBesideAMemory() async throws {
        let phone = try Phone(account: account)
        let saved = try #require(await phone.send(choice([.justUs, .memories, .question])))
        let messages = try await phone.messages()
        #expect(messages.first { $0.subject == .couple }?.message.viewOnce == .unopened)
        #expect(messages.first { $0.subject == .question(question) }?.message.viewOnce == nil)
        #expect(messages.count == 2)
        #expect(saved.memory?.snapshot.media.count == 1)
        let ids = try await phone.allOperationIDs()
        #expect(Set(ids).count == ids.count)
    }

    @Test func aFirstMessageOpensTheChatAndLaterOnesUseIt() async throws {
        let phone = try Phone(account: account)
        #expect(await phone.send(choice([.justUs])) != nil)
        #expect(await phone.send(choice([.justUs])) != nil)
        #expect(try await phone.queued().map(\.operationKind) == [.createChatThreadWithMessage, .sendThreadMessage])
    }

    // MARK: - All or nothing

    @Test func anUnreadablePhotoGoesNowhere() async throws {
        let phone = try Phone(account: account)
        #expect(await phone.send(choice(Set(Place.allCases)), media: .photo(Data([1, 2, 3]))) == nil)
        try await phone.expectNothingSaved()
    }

    @Test func aMissingVideoGoesNowhere() async throws {
        let phone = try Phone(account: account)
        let video = try Self.video()
        try FileManager.default.removeItem(at: video.fileURL)
        #expect(await phone.send(choice(Set(Place.allCases)), media: .video(video)) == nil)
        try await phone.expectNothingSaved()
    }

    /// A breakup or a sign-out while the picture was in the editor.
    @Test func aBreakupBeforeSendGoesNowhere() async throws {
        let phone = try Phone(account: account)
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: account.userID)
        let files = Self.outgoingFiles()
        #expect(await phone.send(choice(Set(Place.allCases)), media: .video(try Self.video())) == nil)
        try await phone.expectNothingSaved()
        #expect(Self.outgoingFiles() == files)
    }

    /// The breakup comes after the copies are made, just before the save.
    @Test func aBreakupDuringSendGoesNowhere() async throws {
        for ticked in [Set(Place.allCases), [.justUs, .story]] {
            let phone = try Phone(account: account, breaksUpBeforeSave: true)
            let files = Self.outgoingFiles()
            #expect(await phone.send(choice(ticked), media: .video(try Self.video())) == nil)
            try await phone.expectNothingSaved()
            #expect(Self.outgoingFiles() == files)
        }
    }

    @Test func aNewRelationshipNeverGetsAnOldPicture() async throws {
        let phone = try Phone(account: account)
        phone.current = CameraSender.Account(userID: account.userID, coupleID: UUID())
        #expect(await phone.send(choice(Set(Place.allCases))) == nil)
        try await phone.expectNothingSaved()
    }

    // MARK: - Never lost, never twice

    /// The app is closed as soon as Send returns, before anything went out.
    @Test func everythingIsThereWhenTheAppOpensAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "store.sqlite")
        do {
            let phone = try Phone(account: account, store: PaeoniaLocalStore(url: url))
            #expect(await phone.send(choice(Set(Place.allCases)), media: .video(try Self.video())) != nil)
        }
        let reopened = try Phone(account: account, store: PaeoniaLocalStore(url: url))
        #expect(try await reopened.queuedPlaces(question: question) == Place.allCases.sorted())
        #expect(try await reopened.memories.load(ownerUserID: account.userID).count == 1)
        let videos = try await reopened.videoFiles()
        #expect(videos.count == 4)
        #expect(videos.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        for video in videos { try? FileManager.default.removeItem(at: video) }
    }

    /// The phone runs full after two of the four writes. None may stay, or trying again would send
    /// those two twice.
    @Test func aPhoneThatRunsFullSavesNothing() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "store.sqlite")
        let phone = try Phone(account: account, store: PaeoniaLocalStore(url: url))
        try await phone.expectNothingSaved()
        // The overflow is a write error, as a full disk is. RAISE counts as a duplicate, which SwiftData skips.
        try Self.run("""
            CREATE TRIGGER full BEFORE INSERT ON ZLOCALPENDINGSYNCOPERATION
            WHEN (SELECT COUNT(*) FROM ZLOCALPENDINGSYNCOPERATION) >= 2
            BEGIN SELECT abs(-9223372036854775807 - 1); END
            """, at: url)

        #expect(await phone.send(choice(Set(Place.allCases))) == nil)
        try await phone.expectNothingSaved()

        try Self.run("DROP TRIGGER full", at: url)
        #expect(await phone.send(choice(Set(Place.allCases))) != nil)
        #expect(try await phone.queuedPlaces(question: question) == Place.allCases.sorted())
        #expect(try await phone.memories.load(ownerUserID: account.userID).count == 1)
    }

    /// The app is closed while Send still works, with nothing saved yet. The picture is on the phone
    /// for the next time the camera opens, and gone from there once it is queued.
    @Test func thePictureIsKeptUntilItIsQueued() async throws {
        for media in [StoryPostMedia.photo(Self.photo), .video(try Self.video())] {
            let phone = try Phone(account: account)
            #expect(await phone.send(choice(Set(Place.allCases)), media: media) != nil)
            let kept = try #require(phone.keptBeforeSave)
            #expect(kept.caption == "Hi")
            #expect(kept.attachments.first?.localBytes == (media.isVideo ? nil : Self.photo))
            #expect((kept.attachments.first?.localFileURL != nil) == media.isVideo)
            #expect(await phone.sender.unsentPicture(of: account).read() == nil)
        }
    }

    /// The breakup's purge has cleared the chats when a send that had already saved gets to them.
    @Test func nothingComesBackInTheChatAfterAPurge() async throws {
        let phone = try Phone(account: account)
        let saved = try #require(await phone.send(choice([.justUs])))
        let message = try #require(saved.messages.first)
        let cache = InMemoryThreadChatCache()
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: account.userID)
        await cache.append(message, ownerUserID: account.userID, token: phone.token)
        #expect(await cache.unsentMessages(ownerUserID: account.userID).isEmpty)
    }

    /// Without a connection every place waits, and each goes out once when it is back. A place the
    /// server keeps refusing holds back none of the others and sends none of them again.
    @Test func onePlaceThatFailsLeavesTheOthersAlone() async throws {
        let phone = try Phone(account: account)
        #expect(await phone.send(choice(Set(Place.allCases))) != nil)
        let server = CameraTestServer()
        let stream = PendingSyncOperationDrainStream(
            handlers: CameraTestServer.kinds.map { CameraTestHandler(operationKind: $0, server: server) },
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )
        await server.refuse(Set(CameraTestServer.kinds), with: URLError(.notConnectedToInternet))
        try? await stream.push(context: phone.context)
        #expect(await server.accepted.isEmpty)
        // Not a lost connection, which stops the whole run and holds back whatever comes after.
        await server.refuse([.postStory], with: PaeoniaConvexError.server(code: "42501", message: "access denied"))
        for _ in 0..<3 { try? await stream.push(context: phone.context) }
        #expect(await server.accepted.count == 3)
        #expect(try await phone.queuedPlaces(question: question) == [.story])
        await server.acceptAll()
        for _ in 0..<2 { try? await stream.push(context: phone.context) }
        let accepted = await server.accepted
        #expect(accepted.count == 4)
        #expect(Set(accepted).count == 4)
        #expect(try await phone.queued().isEmpty)
    }

    /// Each place deletes its own copy once it is sent, and the editor deletes the original.
    @Test func everyPlaceHasItsOwnVideo() async throws {
        let phone = try Phone(account: account)
        let video = try Self.video()
        #expect(await phone.send(choice(Set(Place.allCases)), media: .video(video)) != nil)
        let copies = try await phone.videoFiles()
        #expect(Set(copies).count == 4)
        try FileManager.default.removeItem(at: video.fileURL)
        for (index, copy) in copies.enumerated() {
            #expect(copies[index...].allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
            try FileManager.default.removeItem(at: copy)
        }
    }

    /// The first try saved nothing, so a second is one send. Two quick taps are one send too.
    @Test func aRetryOrADoubleTapSendsOnce() async throws {
        let phone = try Phone(account: account)
        #expect(await phone.send(choice([.justUs, .story]), media: .photo(Data())) == nil)
        let token = phone.token
        let destination = CameraSendDestination(
            session: nil, people: StoryPeople(currentName: "Alex", partnerName: "Robin"), questions: []
        ) { media, choice, words, text in
            await phone.sender.send(
                media, to: choice, words: words, accessibilityText: text, from: phone.account, token: token) != nil
        }
        destination.choice = choice([.justUs, .story])
        async let first = destination.post(.photo(Self.photo), caption: "", accessibilityText: "")
        async let second = destination.post(.photo(Self.photo), caption: "", accessibilityText: "")
        let results = await [first, second]
        #expect(results.filter(\.self).count == 1)
        #expect(try await phone.queuedPlaces(question: question) == [.justUs, .story])
    }

    // MARK: - Helpers

    private func choice(_ ticked: Set<Place>) -> CameraSendChoice {
        var choice = CameraSendChoice(memoryTitle: "")
        for place in ticked { choice.toggle(place.camera(question: question)) }
        return choice
    }

    fileprivate static let photo = makeMemoryTestImageData(color: .systemPink)

    /// Nothing here plays it, so any bytes do.
    private static func video() throws -> PreparedVideo {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try Data(repeating: 7, count: 64).write(to: url)
        return PreparedVideo(fileURL: url, width: 9, height: 16, durationMs: 1_000, byteSize: 64)
    }

    private static func run(_ sql: String, at url: URL) throws {
        var database: OpaquePointer?
        try #require(sqlite3_open(url.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        try #require(sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK)
    }

    private static func outgoingFiles() -> Set<String> {
        Set([ThreadChatMediaFiles.directory, MemoryDraftMedia.videoDirectoryURL()].flatMap {
            (try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []
        })
    }
}

nonisolated enum Place: String, CaseIterable, Comparable, Sendable {
    case justUs, story, memories, question

    static func < (one: Self, other: Self) -> Bool { one.rawValue < other.rawValue }

    func camera(question: UUID) -> CameraPlace {
        switch self {
        case .justUs: .justUs
        case .story: .story
        case .memories: .memories
        case .question: .question(question)
        }
    }
}

/// A phone's outbox, memories and chats, over one database.
@MainActor
private final class Phone {
    let account: CameraSender.Account
    var current: CameraSender.Account?
    let token: LocalPrivacyWriteGuard.Token
    let outbox: SwiftDataPendingSyncOperationRepository
    let memories: SwiftDataMemoryRecordRepository
    private let chatCache = InMemoryThreadChatCache()
    private let breaksUpBeforeSave: Bool
    private let unsentPictures = FileThreadChatAttachmentDraftStore(
        directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    /// The unsent picture on disk just before everything is saved.
    private(set) var keptBeforeSave: ThreadChatAttachmentDraft?
    private var checks = 0

    init(
        account: CameraSender.Account, store: PaeoniaLocalStore? = nil, breaksUpBeforeSave: Bool = false
    ) throws {
        let store = try store ?? PaeoniaLocalStore(inMemory: true)
        self.account = account
        self.breaksUpBeforeSave = breaksUpBeforeSave
        current = account
        token = LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: account.userID)
        outbox = SwiftDataPendingSyncOperationRepository(container: store.container)
        memories = SwiftDataMemoryRecordRepository(container: store.container, mediaCache: nil)
    }

    var context: SyncContext {
        SyncContext(
            session: SyncSession(userID: account.userID, activeCoupleID: account.coupleID),
            reason: .localChange, pendingOperationStore: outbox)
    }

    var sender: CameraSender {
        CameraSender(
            outbox: outbox, memories: memories,
            chats: ThreadChatService(
                gateway: ChatTestGateway(threadID: UUID(), messageID: UUID()), cache: chatCache,
                pendingOperationStore: outbox),
            chatCache: chatCache, imageCache: MemoryTestImageCache(),
            operationProvider: MemoryTestOperationProvider(), unsentPictures: unsentPictures,
            currentAccount: { [self] in
                checks += 1
                if checks == 2 {
                    let unsent = CameraUnsentPicture(
                        ownerUserID: account.userID, coupleID: account.coupleID, store: unsentPictures)
                    keptBeforeSave = try? unsentPictures.read(unsent.key, generation: unsentPictures.generation)
                }
                // The second look is the last one before the save.
                if breaksUpBeforeSave, checks == 2 {
                    let account = account
                    defer { LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: account.userID) }
                    return account
                }
                return current
            }
        )
    }

    func send(
        _ choice: CameraSendChoice, media: StoryPostMedia = .photo(CameraSenderTests.photo)
    ) async -> CameraSender.Saved? {
        checks = 0
        return await sender.send(
            media, to: choice, words: "Hi", accessibilityText: "", from: account, token: token)
    }

    func queued() async throws -> [PendingSyncOperationSnapshot] {
        try await outbox.readyOperations(ownerUserID: account.userID, limit: 50, now: .distantFuture)
    }

    func messages() async throws -> [PendingChatContent] {
        try await queued().compactMap { PendingChatContent($0) }
    }

    func queuedPlaces(question: UUID) async throws -> [Place] {
        try await queued().map { operation -> Place in
            switch operation.operationKind {
            case .postStory: return .story
            case .createMemory: return .memories
            default:
                let content = try #require(PendingChatContent(operation))
                #expect(content.coupleID == account.coupleID)
                if content.subject == .couple { return .justUs }
                #expect(content.subject == .question(question))
                return .question
            }
        }.sorted()
    }

    func allOperationIDs() async throws -> [UUID] {
        let operations = try await queued()
        return operations.map(\.operation.id) + operations.flatMap { operation in
            MemoryQueuedUploads.uploads(in: operation).flatMap {
                [$0.mediaAssetID, $0.memoryMediaID, $0.reserveOperation.id, $0.finalizeOperation.id]
            }
        }
    }

    func videoFiles() async throws -> [URL] {
        let operations = try await queued()
        return operations.flatMap { MemoryQueuedUploads.uploads(in: $0).flatMap(\.fileURLs) }
            + operations.compactMap { PendingChatContent($0) }
            .flatMap { $0.message.attachments ?? [] }.compactMap(\.localFileURL)
    }

    func expectNothingSaved() async throws {
        #expect(try await queued().isEmpty)
        #expect(try await memories.load(ownerUserID: account.userID).isEmpty)
        #expect(await chatCache.unsentMessages(ownerUserID: account.userID).isEmpty)
    }
}

/// Takes each write once, unless its kind is refused for now.
private actor CameraTestServer {
    static let kinds: [SyncPendingOperationKind] = [
        .createChatThreadWithMessage, .sendThreadMessage, .postStory, .createMemory,
    ]
    private(set) var accepted: [UUID] = []
    private var refused: Set<SyncPendingOperationKind> = []
    private var refusal: any Error = URLError(.notConnectedToInternet)

    func refuse(_ kinds: Set<SyncPendingOperationKind>, with error: any Error) {
        refused = kinds
        refusal = error
    }

    func acceptAll() { refused = [] }

    func take(_ id: UUID, _ kind: SyncPendingOperationKind) throws {
        guard !refused.contains(kind) else { throw refusal }
        accepted.append(id)
    }
}

private struct CameraTestHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind
    let server: CameraTestServer

    func send(
        _ operation: PendingSyncOperationSnapshot, context _: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await server.take(operation.operation.id, operationKind)
        return .succeeded
    }
}
