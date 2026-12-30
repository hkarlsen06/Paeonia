import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// The person writes comments on a new memory and then deletes it. The server had put it into the partner's memory of
/// the same visit or an earlier call, and nothing of it may stay there.
@MainActor
struct MemoryDeletedWithCommentsTests {
    enum Origin: CaseIterable { case visit, call }

    enum Join: CaseIterable {
        /// The phone hears about it only after the deletion.
        case afterTheDeletion
        /// The app closes while the first comment moves, or with one of the two moved.
        case cutShortAtTheFirst, cutShortAfterTheFirst
        /// 1.1 also sent the moved one before the person deleted the memory.
        case cutShortAndTheFirstArrived
    }

    private let phone: RefusalPhone
    private let server: VisitJoinServer
    private let partner = UUID()
    private let partnerPhoto = UUID()
    private let visitID = UUID()
    private let joinedID = UUID()

    init() async throws {
        phone = try await RefusalPhone()
        server = VisitJoinServer(
            me: phone.owner, partner: partner, coupleID: phone.couple, joinedID: joinedID, visitID: visitID,
            uploads: phone.uploads
        )
        await server.useEncryptedJoin()
        await server.seedPartner(photo: partnerPhoto)
        await phone.chat.knowOnly([.memory(joinedID)])
    }

    @Test(arguments: Origin.allCases, Join.allCases)
    func theCommentsGoWithTheMemory(origin: Origin, join: Join) async throws {
        try await PaeoniaEncryption.$pendingIdentity.withValue(phone.encryption.requireIdentity()) {
            let memoryID = try await save(origin)
            try await phone.comment(on: memoryID)
            try await phone.addToChat(of: memoryID)
            let arrived = try await begin(join, origin)

            await phone.model.deleteMemory(try #require(phone.model.record(for: memoryID)))
            for _ in 0 ..< 3 { try await drain() }

            #expect(await server.visiblePhotos(of: phone.owner).isEmpty)
            #expect(await server.visiblePhotos(of: partner) == [partnerPhoto])
            #expect(await phone.chat.firstMessages + phone.chat.arrived == [])
            #expect(await Set(phone.chat.deletedMessageIDs).isSuperset(of: arrived))
            #expect(try await phone.isIdle())
            let kinds: [SyncPendingOperationKind] = [
                .createChatThreadWithMessage, .sendThreadMessage, .deleteThreadMessage
            ]
            for kind in kinds {
                #expect(try await phone.queue.operationsForMediaRetention(ownerUserID: phone.owner, kind: kind) == [])
            }
        }
    }

    /// The ones that had moved wait for the rest of the join, and then each goes once.
    @Test(arguments: Origin.allCases, [Join.cutShortAtTheFirst, .cutShortAfterTheFirst])
    func theCommentsOnOneThatStaysAllArrive(origin: Origin, join: Join) async throws {
        try await PaeoniaEncryption.$pendingIdentity.withValue(phone.encryption.requireIdentity()) {
            let memoryID = try await save(origin)
            try await phone.comment(on: memoryID)
            try await phone.addToChat(of: memoryID)
            _ = try await begin(join, origin)
            await server.failNextCreate(PaeoniaConvexError.server(code: "XX000", message: "internal error"))
            try await drain()
            #expect(await phone.chat.firstMessages.isEmpty)

            for _ in 0 ..< 2 { try await drain() }
            #expect(await phone.chat.firstMessages.count == 1)
            #expect(await phone.chat.arrived.count == 1)
            #expect(await phone.chat.deletedMessageIDs.isEmpty)
            #expect(try await phone.isIdle())
        }
    }

    /// The partner's memory already has a chat, so none of the comments has to wait for the first one to make it.
    @Test(arguments: Origin.allCases)
    func theCommentsArriveInOrder(origin: Origin) async throws {
        let chat = ThreadChatSubject.memory(joinedID)
        await phone.chat.start(chat)
        await FileThreadChatCache(directoryURL: phone.folder).saveSummaries([ThreadChatSummary(
            threadID: UUID(), coupleID: phone.couple, subject: chat, createdAt: Date(), updatedAt: Date(),
            lastMessageID: nil, lastMessageAt: nil, lastMessageSenderUserID: nil
        )], ownerUserID: phone.owner)
        try await PaeoniaEncryption.$pendingIdentity.withValue(phone.encryption.requireIdentity()) {
            let memoryID = try await save(origin)
            try await phone.comment(on: memoryID)
            try await phone.addToChat(of: memoryID)
            try await phone.addToChat(of: memoryID, "Same time tomorrow?")
            _ = try await begin(.cutShortAfterTheFirst, origin)
            #expect(try await phone.queued(.createChatThreadWithMessage).count == 1)

            for _ in 0 ..< 2 { try await drain() }
            #expect(await phone.chat.arrivedTexts == ["So cold", "And so clear", "Same time tomorrow?"])
            #expect(await phone.chat.firstMessages.isEmpty)
            #expect(try await phone.isIdle())
        }
    }

    private func save(_ origin: Origin) async throws -> UUID {
        guard origin == .call else { return try await phone.saveMemory(photos: 1, of: visitID) }
        let photo = makeMemoryTestImageData(color: .systemPink)
        return try #require(await phone.model.keepCallPhoto(photo, motion: nil, callID: UUID()))
    }

    /// The messages that the partner has.
    private func begin(_ join: Join, _ origin: Origin) async throws -> [UUID] {
        switch join {
        case .afterTheDeletion:
            await server.loseNextCreateAnswer()
            try await drain()
        case .cutShortAtTheFirst:
            try await quit(during: HookedPendingStore(phone.queue) { throw CancellationError() })
        case .cutShortAfterTheFirst, .cutShortAndTheFirstArrived:
            // A visit's note moves before the comments. A call has none.
            try await quit(during: HookedPendingStore(phone.queue, enqueuesBeforeQuitting: origin == .visit ? 2 : 1))
        }
        guard join == .cutShortAndTheFirstArrived else { return [] }
        let copy = try #require(try await phone.queued(.createChatThreadWithMessage).first).operation.id
        try await phone.queue.markSending(clientOperationID: copy, at: Date())
        try await phone.queue.markSucceeded(clientOperationID: copy, at: Date())
        return [copy]
    }

    private func drain(through store: HookedPendingStore? = nil) async throws {
        try await phone.drain(.manualRefresh, through: store, to: server, receipts: { [server] operation, _, _ in
            await server.receipt(for: operation)
        })
    }

    private func quit(during store: HookedPendingStore) async throws {
        await #expect(throws: CancellationError.self) { try await drain(through: store) }
        await phone.model.load()
        try await phone.queue.resetInFlight(ownerUserID: phone.owner)
    }
}
