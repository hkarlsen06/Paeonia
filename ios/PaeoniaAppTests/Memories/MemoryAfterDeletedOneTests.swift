import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// The person deletes a memory of a visit or a call and saves a new one. The server puts a new one into the one it has,
/// so the new one would go with the deletion if it got there first.
@MainActor
struct MemoryAfterDeletedOneTests {
    enum Origin: CaseIterable { case visit, call }
    /// The server's answer about the old one was lost, or both partners had it.
    enum Old: CaseIterable { case tried, shared }

    private let phone: DeletingPhone
    /// Both are the ID of the visit or the call.
    private let sourceID = UUID()
    private let serverError = PaeoniaConvexError.server(code: nil, message: "Server Error")

    init() async throws { phone = try await DeletingPhone() }

    @Test(arguments: Origin.allCases, Old.allCases)
    func itWaitsUntilTheDeletionIsOver(origin: Origin, old: Old) async throws {
        let first = try await save(origin)
        if old == .tried { await phone.server.loseAnswers(true) }
        try await phone.drain()
        await phone.server.loseAnswers(false)
        let deleted = try await phone.delete(.memory, of: first)

        await phone.server.failUseUp(URLError(.timedOut))
        await phone.server.failHide(URLError(.timedOut))
        try await phone.drain(.localChange)
        let second = try await save(origin)
        #expect(second != first)
        try await phone.drain(.localChange)
        #expect(await phone.server.creates == 1)

        // Now the phone knows about the old one, and its deletion still gets no answer.
        await phone.server.failUseUp(nil)
        try await phone.drain()
        try await phone.drain(.localChange)
        #expect(await phone.server.creates == 1)
        #expect(await phone.server.has(deleted))

        await phone.server.failHide(nil)
        try await phone.drain()
        #expect(await phone.server.creates == 2)
        #expect(await !phone.server.has(deleted))
        #expect(await phone.server.memories[second]?.photos.count == 1)
        #expect(await phone.server.has(.memory(second)))
        #expect(try await phone.shows(.memory(second)))
        #expect(try await phone.isIdle())
    }

    /// The deletion goes again seconds later, and it would take the new one too.
    @Test(arguments: Origin.allCases, Old.allCases)
    func itOutlastsAPassingError(origin: Origin, old: Old) async throws {
        let first = try await save(origin)
        if old == .tried { await phone.server.loseAnswers(true) }
        try await phone.drain()
        await phone.server.loseAnswers(false)
        let deleted = try await phone.delete(.memory, of: first)

        await phone.server.failUseUp(serverError)
        await phone.server.failHide(serverError)
        let second = try await save(origin)
        try await phone.drain()
        #expect(await phone.server.creates == 1)

        await phone.server.failUseUp(nil)
        await phone.server.failHide(nil)
        try await phone.drain()
        #expect(await !phone.server.has(deleted))
        #expect(await phone.server.has(.memory(second)))
        #expect(await phone.server.memories[second]?.photos.count == 1)
        #expect(try await phone.shows(.memory(second)))
        #expect(try await phone.isIdle())
    }

    enum Trouble: CaseIterable { case refused, noAnswerForADay }

    @Test(arguments: Origin.allCases, Trouble.allCases)
    func itGoesWhenTheDeletionDoesNotGetThrough(origin: Origin, trouble: Trouble) async throws {
        let first = try await save(origin)
        try await phone.drain()
        _ = try await phone.delete(.memory, of: first)
        await phone.server.failHide(trouble == .refused ? serverError : URLError(.timedOut))
        _ = try await save(origin)
        for tries in 1 ... 3 {
            try await phone.drain()
            #expect(await phone.server.creates == (trouble == .refused && tries == 3 ? 2 : 1))
        }

        try phone.phone.changeQueue { write in
            if write.operationKind == .hideMemory { write.localCreatedAt.addTimeInterval(-86_400) }
        }
        try await phone.drain(.localChange)
        #expect(await phone.server.creates == 2)
        #expect(try await phone.queued(.createMemory).isEmpty)
    }

    /// Neither may wait for the other's deletion, which waits for its own memory.
    @Test func twoOfTheSameVisitCanBothBeDeleted() async throws {
        await phone.server.loseCreates(true)
        var memories: [UUID] = []
        for _ in 0 ..< 2 {
            memories.append(try await save(.visit))
            try await phone.drain(.localChange)
        }
        #expect(await phone.server.creates == 2)
        await phone.server.loseCreates(false)
        for memory in memories { _ = try await phone.delete(.memory, of: memory) }
        for _ in 0 ..< 2 { try await phone.drain() }
        await phone.server.deliverLateCreates()

        #expect(await phone.server.memories.isEmpty)
        #expect(try await phone.isIdle())
    }

    private func save(_ origin: Origin) async throws -> UUID {
        guard origin == .call else { return try await phone.phone.saveMemory(photos: 1, of: sourceID) }
        let photo = makeMemoryTestImageData(color: .systemPink)
        return try #require(await phone.model.keepCallPhoto(photo, motion: nil, callID: sourceID))
    }
}
