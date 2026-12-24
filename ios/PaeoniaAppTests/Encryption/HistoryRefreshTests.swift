import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

@MainActor
struct HistoryRefreshTests {
    private struct Fixture {
        let owner = UUID()
        let couple = UUID()
        let partner = UUID()
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let container: ModelContainer
        let cursor = SyncCursor(updatedAt: Date(timeIntervalSince1970: 1_700_000_000), tieID: UUID())
        let archive = UUID()

        init() throws {
            container = try PaeoniaLocalStore(inMemory: true).container
        }

        var scope: SyncStreamScope { SyncStreamScope(kind: .couple, id: couple) }
        var states: SwiftDataSyncStateRepository { SwiftDataSyncStateRepository(container: container) }
        var chats: FileThreadChatCache { FileThreadChatCache(directoryURL: root.appending(path: "Chats")) }
        var stories: FileStoriesCache {
            FileStoriesCache(directoryURL: root.appending(path: "Stories"), mediaCache: nil)
        }
        var reactions: FileReactionsCache { FileReactionsCache(directoryURL: root.appending(path: "Reactions")) }
        var service: HistoryRefresh {
            HistoryRefresh(container: container, chats: chats, stories: stories, reactions: reactions)
        }

        func seed(owner: UUID) async throws {
            let chat = chats
            let thread = UUID()
            let position = ThreadSummaryCursor(coupleID: couple, updatedAt: Date(), threadID: thread)
            await chat.saveSummaryPage(
                ThreadSummaryPage(changes: [], cursor: position),
                ownerUserID: owner, unlessPurgedSince: await chat.purgeGeneration()
            )
            await chat.markPartnerAnswerSeen(ownerUserID: owner, instanceID: thread)
            await chat.markRead(
                ownerUserID: owner, threadID: thread, through: .init(createdAt: Date(), messageID: UUID())
            )
            await chat.append(ThreadChatMessage(
                id: UUID(), threadID: thread, subjectID: UUID(), senderUserID: owner, body: "Unsent",
                createdAt: Date(), clientOperationID: UUID(), delivery: .sending
            ), ownerUserID: owner)
            let storyPosition = StoriesFeedCursor(
                coupleID: couple, updatedAt: "2026-01-01T00:00:00.000Z", storyID: UUID()
            )
            let note = StoryNote(userID: owner, text: "Keep", createdAt: Date())
            await stories.save(
                StoriesSnapshot(notes: [note], cursor: storyPosition, takenBackPostIDs: [storyPosition.storyID]),
                ownerUserID: owner
            )
            let change = ReactionChange(target: .story(storyPosition.storyID), userID: partner, emoji: "💛")
            await reactions.apply(
                RemoteReactions(coupleID: couple, reactions: [change], nextCursor: "kept"),
                ownerUserID: owner
            )
            try await states.markSucceeded(
                ownerUserID: owner, scope: scope, streamKey: .memories, cursor: cursor, at: Date()
            )
        }

        /// The same approved archive with a new verified change, so a refresh rewinds feeds without losing history.
        func access(_ revision: UUID = UUID()) -> EncryptionAccessState.HistoryAccess {
            .init(archive: archive, revision: revision)
        }

        func clean() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func onlyTheCurrentScopeRewindsAndLocalWorkSurvivesAReopen() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let other = UUID()
        let unrelated = SyncStreamScope(kind: .couple, id: UUID())
        _ = try await fixture.service.refresh(owner: owner, couple: fixture.couple, history: fixture.access())
        try await fixture.seed(owner: owner)
        try await fixture.seed(owner: other)
        try await fixture.states.markSucceeded(
            ownerUserID: owner, scope: unrelated, streamKey: .memories, cursor: fixture.cursor, at: Date()
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let original = ModelContext(fixture.container)
        original.insert(LocalPendingSyncOperation(
            ownerUserID: owner, operation: operation, operationKind: .sendThreadMessage, idempotencyScope: "pending"
        ))
        try original.save()

        let changed = try await fixture.service.refresh(
            owner: owner, couple: fixture.couple, history: fixture.access()
        )
        #expect(changed)
        try await verifyPreservedWork(fixture, operation: operation)
        let states = fixture.states
        #expect(try await states.cursor(ownerUserID: owner, scope: fixture.scope, streamKey: .memories) == SyncCursor())
        #expect(try await states.cursor(ownerUserID: owner, scope: unrelated, streamKey: .memories) == fixture.cursor)
        let unaffected = try await states.cursor(ownerUserID: other, scope: fixture.scope, streamKey: .memories)
        #expect(unaffected == fixture.cursor)
        #expect(await fixture.chats.summaryCursor(ownerUserID: other) != nil)
        #expect(await fixture.stories.snapshot(ownerUserID: other).cursor != nil)
        #expect(await fixture.reactions.cursor(ownerUserID: other, coupleID: fixture.couple) == "kept")
    }

    private func verifyPreservedWork(_ fixture: Fixture, operation: SyncClientOperation) async throws {
        let owner = fixture.owner
        let chats = fixture.chats
        #expect(await chats.summaryCursor(ownerUserID: owner) == nil)
        #expect(await chats.readMarks(ownerUserID: owner).count == 1)
        #expect(await chats.seenPartnerAnswers(ownerUserID: owner).count == 1)
        #expect(await chats.unsentMessages(ownerUserID: owner).map(\.body) == ["Unsent"])
        let stories = await fixture.stories.snapshot(ownerUserID: owner)
        #expect(stories.cursor == nil)
        #expect(stories.notes.map(\.text) == ["Keep"])
        #expect(stories.takenBackPostIDs.count == 1)
        #expect(await fixture.reactions.cursor(ownerUserID: owner, coupleID: fixture.couple) == nil)
        #expect(await fixture.reactions.rows(ownerUserID: owner).count == 1)
        let remaining = try ModelContext(fixture.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(remaining.map(\.clientOperationID) == [operation.id])
    }

    @Test func repeatedDirectoryObservationsDoNotRewindFreshlySavedCursors() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let couple = fixture.couple
        let access = fixture.access()
        let service = fixture.service
        #expect(try await !service.refresh(owner: owner, couple: couple, history: nil))
        #expect(try await !service.refresh(owner: owner, couple: nil, history: access))
        #expect(try await service.refresh(owner: owner, couple: couple, history: access))
        try await fixture.seed(owner: owner)
        let reopened = fixture.service
        #expect(try await !reopened.refresh(owner: owner, couple: couple, history: access))
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) != nil)
        #expect(try await reopened.refresh(owner: owner, couple: couple, history: fixture.access()))
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) == nil)
    }

    @Test func approvedHistoryRewindsAnExistingCursorOnlyWhenTheSetOfKeysChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let couple = fixture.couple
        let keys = UUID()
        let archive = UUID()
        func check(_ access: UUID) async throws -> Bool {
            try await fixture.service.refresh(
                owner: owner, couple: couple, history: .init(archive: archive, revision: access)
            )
        }
        #expect(try await check(keys))
        try await fixture.seed(owner: owner)
        #expect(try await !check(keys))
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) != nil)
        #expect(try await check(UUID()))
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) == nil)
    }

    @Test func startingOverWithholdsOldNotesAndEmojisButKeepsWithdrawalsAndUnsentWork() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let other = UUID()
        _ = try await fixture.service.refresh(
            owner: owner, couple: fixture.couple, history: .init(archive: UUID(), revision: UUID())
        )
        try await fixture.seed(owner: owner)
        try await fixture.seed(owner: other)
        #expect(try await fixture.service.refresh(
            owner: owner, couple: fixture.couple, history: .init(archive: UUID(), revision: UUID())
        ))
        let hidden = await fixture.stories.snapshot(ownerUserID: owner)
        #expect(hidden.notes.isEmpty)
        #expect(hidden.takenBackPostIDs.count == 1)
        #expect(await fixture.reactions.rows(ownerUserID: owner).isEmpty)
        #expect(await fixture.chats.unsentMessages(ownerUserID: owner).map(\.body) == ["Unsent"])
        #expect(await fixture.chats.readMarks(ownerUserID: owner).count == 1)
        #expect(await fixture.stories.snapshot(ownerUserID: other).notes.count == 1)
        #expect(await fixture.reactions.rows(ownerUserID: other).count == 1)
    }

    @Test func aFreshReceiptOnlyRevokesOptInsWhenAnEarlierKeyWasLost() {
        let before = UUID()
        var access = EncryptionAccessState.HistoryAccess(archive: UUID(), revision: UUID())
        #expect(access.losesAccess(to: nil))
        #expect(!access.lostPersonalKey(after: nil))
        #expect(access.lostPersonalKey(after: before))
        access.personalHistoryIncomplete = true
        #expect(access.lostPersonalKey(after: nil))
        #expect(!access.lostPersonalKey(after: access.archive))
        access.priorArchives = [before]
        #expect(!access.lostPersonalKey(after: before))
    }

    @Test func retainingTheEarlierArchivePreservesHistoryButLosingItRequiresCleanupBeforeAdmission() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let original = UUID()
        _ = try await fixture.service.refresh(
            owner: owner, couple: fixture.couple, history: .init(archive: original, revision: UUID())
        )
        try await fixture.seed(owner: owner)
        let blocked = HistoryRefresh(
            container: fixture.container, chats: fixture.chats, stories: fixture.stories, reactions: fixture.reactions,
            reset: { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
        )
        #expect(try await blocked.refresh(
            owner: owner, couple: fixture.couple,
            history: .init(archive: UUID(), revision: UUID(), priorArchives: [original])
        ))
        #expect(await fixture.stories.snapshot(ownerUserID: owner).notes.count == 1)
        #expect(await fixture.reactions.rows(ownerUserID: owner).count == 1)
        let lost = EncryptionAccessState.HistoryAccess(archive: UUID(), revision: UUID())
        await #expect(throws: CocoaError.self) {
            try await blocked.refresh(
                owner: owner, couple: fixture.couple, history: lost
            )
        }
        #expect(try await fixture.service.refresh(
            owner: owner, couple: fixture.couple, history: lost
        ))
        #expect(await fixture.stories.snapshot(ownerUserID: owner).notes.isEmpty)
    }
}

extension HistoryRefreshTests {
    @Test func failedDiskWriteLeavesTheSameRevisionRetryable() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let couple = fixture.couple
        let cache = fixture.stories
        let service = HistoryRefresh(
            container: fixture.container, chats: fixture.chats, stories: cache, reactions: fixture.reactions
        )
        _ = try await service.refresh(owner: owner, couple: couple, history: fixture.access())
        try await fixture.seed(owner: owner)
        let previous = await cache.snapshot(ownerUserID: owner)
        let access = fixture.access()
        let path = fixture.root.appending(path: "Stories")
        let backup = fixture.root.appending(path: "Original")
        try FileManager.default.moveItem(at: path, to: backup)
        try Data().write(to: path)
        await #expect(throws: (any Error).self) {
            _ = try await service.refresh(owner: owner, couple: couple, history: access)
        }
        #expect(await cache.snapshot(ownerUserID: owner) == previous)
        let cursor = try await fixture.states.cursor(ownerUserID: owner, scope: fixture.scope, streamKey: .memories)
        #expect(cursor == fixture.cursor)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: backup, to: path)
        #expect(try await service.refresh(owner: owner, couple: couple, history: access))
        #expect(await fixture.stories.snapshot(ownerUserID: owner).cursor == nil)
    }

    @Test func aColdReadErrorCannotBeMistakenForAnEmptyCache() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let couple = fixture.couple
        let service = fixture.service
        _ = try await service.refresh(owner: owner, couple: couple, history: fixture.access())
        try await fixture.seed(owner: owner)
        let access = fixture.access()
        let file = fixture.root.appending(path: "Reactions").appending(path: owner.uuidString.lowercased() + ".json")
        let backup = fixture.root.appending(path: "Saved")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) {
            _ = try await service.refresh(owner: owner, couple: couple, history: access)
        }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        #expect(try await service.refresh(owner: owner, couple: couple, history: access))
        #expect(await fixture.reactions.cursor(ownerUserID: owner, coupleID: couple) == nil)
        #expect(await fixture.reactions.rows(ownerUserID: owner).count == 1)
    }

    @Test func overlappingNotificationsCommitOnceAndDoNotTouchAnotherPairing() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let couple = fixture.couple
        let elsewhere = UUID()
        let service = fixture.service
        _ = try await service.refresh(owner: owner, couple: couple, history: fixture.access())
        _ = try await service.refresh(owner: owner, couple: elsewhere, history: fixture.access())
        try await fixture.seed(owner: owner)
        #expect(try await service.refresh(owner: owner, couple: elsewhere, history: fixture.access()))
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner)?.coupleID == couple)
        #expect(await fixture.stories.snapshot(ownerUserID: owner).cursor?.coupleID == couple)
        #expect(await fixture.reactions.cursor(ownerUserID: owner, coupleID: couple) == "kept")
        let access = fixture.access()
        async let first = service.refresh(owner: owner, couple: couple, history: access)
        async let second = service.refresh(owner: owner, couple: couple, history: access)
        let results = try await [first, second]
        #expect(results.filter { $0 }.count == 1)
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) == nil)
        #expect(await fixture.stories.snapshot(ownerUserID: owner).cursor == nil)
        #expect(await fixture.reactions.cursor(ownerUserID: owner, coupleID: couple) == nil)
    }

    @Test func aCancelledUnlockDoesNotConsumeTheRevision() async throws {
        let fixture = try Fixture()
        defer { fixture.clean() }
        let owner = fixture.owner
        let couple = fixture.couple
        let service = fixture.service
        _ = try await service.refresh(owner: owner, couple: couple, history: fixture.access())
        try await fixture.seed(owner: owner)
        let access = fixture.access()
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.refresh(owner: owner, couple: couple, history: access)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) != nil)
        #expect(try await service.refresh(owner: owner, couple: couple, history: access))
        #expect(await fixture.chats.summaryCursor(ownerUserID: owner) == nil)
    }
}
