import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

extension MemoryVisitJoinTests {
    @Test(arguments: [true, false])
    func resumingAfterAnEditNeverSendsTheEarlierContribution(wasSeparate: Bool) async throws {
        let phone = try await phoneWithWaitingMemory()
        await phone.server.useEncryptedJoin()
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: me, memoryID: waitingID, expectedRevision: nil,
            body: wasSeparate ? String(repeating: "ø", count: 4_000) : "Rain all week",
            operation: phone.nextOperation()
        )
        try await joinThenEndTheApp(phone)
        let staged = try await phone.queued(.createMemory)
        #expect(staged.count == (wasSeparate ? 2 : 1))
        if wasSeparate {
            let pending = try #require(staged.first {
                $0.requestData.flatMap(MemoryPendingOperationRefresh.memoryID) != waitingID
            })
            let result = try await phone.createHandler.send(pending, context: phone.context)
            guard case .retry = result else {
                Issue.record("A staged copy was sent while its source was still waiting")
                return
            }
            #expect(await phone.server.separate == nil)
        }
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: me, memoryID: waitingID, expectedRevision: 1, body: "Early tea",
            operation: phone.nextOperation()
        )
        try await phone.drain()
        #expect(await phone.server.notes[me]?.body == "Bergen\n\nEarly tea")
        #expect(await phone.server.separate == nil)
        for pending in staged {
            let id = try #require(pending.requestData.flatMap(MemoryPendingOperationRefresh.memoryID))
            #expect(try await phone.store.load(ownerUserID: me, memoryID: id) == nil)
        }
        #expect(try await phone.isSettled())
    }

    @Test func aDeletedOverflowDraftIsNotSentAfterARestart() async throws {
        let phone = try await phoneWithWaitingMemory()
        await phone.server.useEncryptedJoin()
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: me, memoryID: waitingID, expectedRevision: nil, body: String(repeating: "ø", count: 4_000),
            operation: phone.nextOperation()
        )
        try await joinThenEndTheApp(phone)
        _ = try await phone.service.hideMemory(
            ownerUserID: me, memoryID: waitingID, expectedRevision: 1, operation: phone.nextOperation()
        )
        try await phone.drain()
        #expect(await phone.server.visiblePhotos(of: me).isEmpty)
        #expect(await phone.server.separate == nil)
        #expect(try await phone.isSettled())
    }

    @Test func aNoteThatGrowsWhileWaitingKeepsTheWholeTitleAndNote() async throws {
        let phone = try await phoneWithWaitingMemory()
        await phone.server.useEncryptedJoin()
        let body = String(repeating: "ø", count: 4_000)
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: me, memoryID: waitingID, expectedRevision: nil, body: body,
            operation: phone.nextOperation()
        )
        try await phone.drain()
        let sent = try #require(await phone.server.separate)
        #expect(sent.visitID == visitID)
        #expect(sent.noteBody == body && sent.title == "Bergen")
        #expect(sent.mediaAssetIDs.isEmpty && sent.optimisticMedia.isEmpty)
        #expect(await phone.server.visiblePhotos(of: me) == [myPhoto])
        #expect(await phone.server.notes[me] == nil)
        #expect(try await phone.isSettled())
    }

    @Test(arguments: [true, false])
    func anotherDeviceCanAddANoteBetweenTheJoinAndTheFollowUp(beforeRead: Bool) async throws {
        let phone = try await phoneWithWaitingMemory()
        await phone.server.useEncryptedJoin()
        let create = try #require(try await phone.queued(.createMemory).first)
        if beforeRead {
            await phone.server.runDuringNextLoad { [server = phone.server] in
                await server.seedOwnNote("Morning walk")
            }
        }
        _ = try await phone.createHandler.send(create, context: phone.context)
        if !beforeRead { await phone.server.seedOwnNote("Morning walk") }
        try await phone.drain()
        #expect(await phone.server.notes[me]?.body == "Morning walk")
        let sent = try #require(await phone.server.separate)
        #expect(sent.noteBody == "Rain" && sent.title == "Bergen")
        #expect(try await phone.isSettled())
    }

    @Test(arguments: ["Morning walk", "Bergen\n\nRain"])
    func deletingTheWaitingMemoryCannotDeleteWritingAddedOnAnotherPhone(text: String) async throws {
        let phone = try await phoneWithWaitingMemory()
        await phone.server.useEncryptedJoin()
        _ = try await phone.service.hideMemory(
            ownerUserID: me, memoryID: waitingID, expectedRevision: 1, operation: phone.nextOperation()
        )
        await phone.server.runDuringNextLoad { [server = phone.server] in
            await server.seedOwnNote(text)
        }
        try await phone.drain()
        #expect(await phone.server.visiblePhotos(of: me).isEmpty)
        #expect(await phone.server.notes[me]?.body == text)
        #expect(try await phone.isSettled())
    }

    @Test func aCombinedCallNoteOverTheLimitKeepsBothPieces() async throws {
        let previous = String(repeating: "a", count: 3_999)
        let phone = try await phoneWithWaitingCallPhoto(ownNoteOnJoined: previous)
        await phone.server.useEncryptedJoin()
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: me, memoryID: waitingID, expectedRevision: nil, body: "Later walk",
            operation: phone.nextOperation()
        )
        try await phone.drain()
        #expect(await phone.server.notes[me]?.body == previous)
        let sent = try #require(await phone.server.separate)
        #expect(sent.noteBody == "Later walk" && sent.callID == nil && sent.visitID == nil)
        #expect(sent.mediaAssetIDs.isEmpty)
        #expect(try await phone.isSettled())
    }

    @Test func aJoinedVisitQueuesItsLatestPlaceOnlyForAnEmptyDestination() async throws {
        let phone = try await phoneWithWaitingMemory()
        let place = Self.place("Ullevål")
        await phone.server.useEncryptedJoin()
        _ = try await phone.service.setMemoryPlace(
            ownerUserID: me, memoryID: waitingID, place: place, operation: phone.nextOperation()
        )
        let create = try #require(try await phone.queued(.createMemory).first)
        _ = try await phone.createHandler.send(create, context: phone.context)
        let item = try #require(try await phone.queued(.setMemoryPlace).first)
        let payload = try JSONDecoder().decode(SetMemoryPlaceOperationPayload.self, from: item.requestData ?? Data())
        #expect(payload.memoryID == joinedID)
        #expect(payload.place == place)
        let request = SetMemoryPlaceRequest(payload: payload, operation: item.operation)
        let data = try JSONEncoder().encode(request)
        let args = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(args["p_only_if_absent"] as? Bool == true)
        let local = try await phone.store.load(ownerUserID: me, memoryID: joinedID)
        #expect(local?.snapshot.place == place)
        try await phone.drain()
        #expect(await phone.server.place == place)
        #expect(await phone.server.notes[me]?.body == "Bergen\n\nRain")
        #expect(try await phone.isSettled())
    }

    @Test func theCombinedVisitNoteMustFitEvenWhenTheTitlesDiffer() throws {
        func keepSeparate(_ length: Int, visit: UUID?) throws -> Bool? {
            let request = CreateMemoryRequest(
                payload: .init(
                    memoryID: waitingID, coupleID: coupleID, title: "Bergen", memoryDate: "2026-06-30",
                    noteBody: String(repeating: "ø", count: length), mediaAssetIDs: [],
                    optimisticMedia: [], place: nil, visitID: visit
                ), operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
            )
            let data = try JSONEncoder().encode(request)
            let args = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return args["p_keep_separate"] as? Bool
        }
        #expect(try keepSeparate(3_992, visit: visitID) == nil)
        #expect(try keepSeparate(3_993, visit: visitID) == true)
        #expect(try keepSeparate(4_000, visit: nil) == nil)
    }

    @Test func theFollowUpOperationDoesNotIdentifyGuessableWriting() async throws {
        let phone = try await phoneWithWaitingMemory()
        await phone.server.useEncryptedJoin()
        let create = try #require(try await phone.queued(.createMemory).first)
        _ = try await phone.createHandler.send(create, context: phone.context)
        let item = try #require(try await phone.queued(.upsertMemoryNote).first)
        let digest = SHA256.hash(data: Data("Bergen\n\nRain".utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
        let oldID = UUID(hashing: "\(create.operation.id.uuidString)/note:\(digest)")
        #expect(item.operation.id != oldID)
    }
}
