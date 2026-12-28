import Foundation
import Testing
@testable import PaeoniaApp

struct UnconfirmedDeliveryTextTests {
    private let owner = UUID()
    private let couple = UUID()
    private let memory = UUID()
    private let send = SyncClientOperation(clientID: UUID(), clientSequence: 3)
    private var identity: EncryptionIdentity {
        .init(userID: owner, deviceID: UUID(), coupleID: couple, partnerID: UUID(), epochID: UUID())
    }

    @Test func onlyTheStoppedNotesOwnerCanReadItInItsOriginalCouple() throws {
        let note = UpsertMemoryNoteOperationPayload(memoryID: memory, expectedRevision: 2, body: "First\nSecond")
        let scope = "memory-note:\(memory.encryptionID)"
        var stopped = try queued(.upsertMemoryNote, scope, note)
        #expect(read(stopped) == note.body)
        for status in SyncPendingOperationStatus.allCases where status != .unconfirmed {
            let other = try queued(.upsertMemoryNote, scope, note, status: status)
            #expect(read(other) == nil)
        }
        let switched = EncryptionIdentity(
            userID: UUID(), deviceID: UUID(), coupleID: couple, partnerID: owner, epochID: UUID()
        )
        #expect(UnconfirmedDeliveryText.read(stopped, for: switched) == nil)
        let locked = EncryptionIdentity(
            userID: owner, deviceID: UUID(), coupleID: couple, partnerID: UUID(), epochID: nil
        )
        #expect(UnconfirmedDeliveryText.read(stopped, for: locked) == nil)
        stopped.coupleID = UUID()
        #expect(read(stopped) == nil)
        stopped.coupleID = nil
        #expect(read(stopped) == nil)
        #expect(try read(queued(.upsertMemoryNote, "memory-note:\(UUID().encryptionID)", note)) == nil)
        #expect(try read(queued(.deleteMemoryNote, scope, note)) == nil)
        #expect(try read(queued(.upsertMemoryNote, scope, ["body": "Incomplete"])) == nil)
    }

    @Test func joinedNoteOnlyShowsTheLocalContribution() throws {
        let scope = "memory-note:\(memory.encryptionID)"
        var note = UpsertMemoryNoteOperationPayload(memoryID: memory, expectedRevision: 2, body: "Old\n\nAdded")
        note.joinedWriting = creation(couple: couple)
        #expect(try read(queued(.upsertMemoryNote, scope, note)) == "Added")
        note.joinedWriting = creation(couple: UUID())
        #expect(try read(queued(.upsertMemoryNote, scope, note)) == nil)
        let mismatch = UpsertMemoryNoteOperationPayload(
            memoryID: memory, expectedRevision: 2, body: "Other note", joinedWriting: creation(couple: couple)
        )
        #expect(try read(queued(.upsertMemoryNote, scope, mismatch)) == nil)
    }

    @Test func newMemoryRequiresAgreementBetweenQueueCreationAndEveryUpload() throws {
        let scope = "memory:\(memory.encryptionID)"
        var created = creation(couple: couple)
        created.joinedFrom = nil
        #expect(try read(queued(.createMemory, scope, created)) == "Summer\n\nAdded")
        var legacy = try queued(.createMemory, scope, created)
        legacy.coupleID = nil
        #expect(read(legacy) == nil)
        #expect(try read(queued(.createMemory, scope, creation(couple: UUID()))) == nil)
        let uploads = [upload(couple: couple), upload(couple: UUID())]
        let conflict = CreateMemoryOperationPayload(
            memoryID: memory, coupleID: couple, title: "Summer", memoryDate: "2026-07-05", noteBody: "Added",
            mediaAssetIDs: uploads.map(\.mediaAssetID), optimisticMedia: uploads.map { media($0, author: owner) },
            place: nil, uploads: uploads
        )
        #expect(try read(queued(.createMemory, scope, conflict)) == nil)
    }

    @Test func anUploadDescriptionRequiresTheMatchingVisibleLocalMedia() throws {
        let video = upload(couple: couple)
        let scope = "memory-media:\(memory.encryptionID)"
        func attached(_ snapshot: MemoryMediaSnapshot) throws -> String? {
            let payload = AttachMemoryMediaOperationPayload(
                memoryID: memory, mediaAssetIDs: [video.mediaAssetID], optimisticMedia: [snapshot], uploads: [video]
            )
            return try read(queued(.attachMemoryMedia, scope, payload))
        }
        #expect(try attached(media(video, author: owner)) == "Video")
        #expect(try attached(media(video, author: UUID())) == nil)
        #expect(try attached(media(video, author: owner, hidden: true)) == nil)
        #expect(try attached(media(upload(couple: couple), author: owner)) == nil)
    }

    /// The write still names a photo the person removed. Only its own description leaves with it.
    @Test func aRemovedPhotoHidesNothingElseThePersonWrote() throws {
        let videos = [upload(couple: couple), upload(couple: couple)]
        let created = CreateMemoryOperationPayload(
            memoryID: memory, coupleID: couple, title: "Summer", memoryDate: "2026-07-05", noteBody: "Added",
            mediaAssetIDs: videos.map(\.mediaAssetID), optimisticMedia: videos.map { media($0, author: owner) },
            place: nil, uploads: videos
        ).remembering(removalOf: videos[0].memoryMediaID, at: .now)
        let scope = "memory:\(memory.encryptionID)"
        #expect(try read(queued(.createMemory, scope, created)) == "Summer\n\nAdded\n\nVideo")
    }

    @Test func aDateEditDoesNotRepeatThePartnersTitle() throws {
        let scope = "memory:\(memory.encryptionID)"
        var edit = UpdateMemoryOperationPayload(
            memoryID: memory, expectedRevision: 3, title: "Earlier title", memoryDate: "2026-02-10",
            baseTitle: "Earlier title", baseMemoryDate: "2026-02-09"
        )
        #expect(try read(queued(.updateMemory, scope, edit)) == nil)
        edit.photoDescriptions = [.init(mediaAssetID: UUID(), text: "A red bird")]
        #expect(try read(queued(.updateMemory, scope, edit)) == "A red bird")
    }

    @Test func planSavesHaveWritingAndCheckmarksDoNot() throws {
        let countdown = CustomCountdown(id: UUID(), title: "Summer trip", targetDate: "2027-07-05")
        let item = SaveTogetherItemPayload(id: UUID(), title: "Bake bread")
        let done = SetTogetherItemDonePayload(id: UUID(), title: "Someone else's plan", isDone: true)
        #expect(try read(queued(.saveCountdown, "couple_dates", countdown)) == countdown.title)
        #expect(try read(queued(.saveTogetherItem, "visits", item)) == item.title)
        #expect(try read(queued(.saveTogetherItem, "couple_dates", item)) == nil)
        #expect(try read(queued(.setTogetherItemDone, "visits", done)) == nil)
        #expect(try read(queued(.saveTogetherItem, "visits", done)) == nil)
    }

    @Test func storyChainReturnsTheAuthorsWritingAndSkipsSuggestedWords() throws {
        var line = StoryChainQueuedLine(
            storyID: UUID(), lineID: UUID(), text: "A sun rose.", isLast: false,
            dareWord: "Signal", dareWordID: "catalog", createdAt: .now
        )
        let scope = "story-chain-line:\(line.lineID.encryptionID)"
        #expect(try read(queued(.storyChainAddLine, scope, line)) == line.text)
        line.dareWordID = nil
        #expect(try read(queued(.storyChainAddLine, scope, line)) == "A sun rose.\n\nSignal")
        let name = StoryChainQueuedName(storyID: line.storyID, title: "Before dawn")
        let titleScope = "story-chain-name:\(line.storyID.encryptionID)"
        #expect(try read(queued(.storyChainNameStory, titleScope, name)) == name.title)
        #expect(try read(queued(.storyChainNameStory, scope, name)) == nil)
    }

    @Test func aCustomTopicLeavesOutTheSecretPlacementAndCatalogText() throws {
        let round = UUID()
        let scope = "consensio-place:\(round.encryptionID)"
        let own = ConsensioPlacePayload(
            roundID: round, roundNumber: 2, topic: .own(subject: "Trip", leftEnd: "Beach", rightEnd: "Hills"),
            spot: 47, createdAt: .now
        )
        let catalog = ConsensioPlacePayload(
            roundID: round, roundNumber: 2, topic: .catalog(.init(
                topicID: "key", language: .en, subject: "Remote", leftEnd: "One", rightEnd: "Two"
            )), spot: 47, createdAt: .now
        )
        #expect(try read(queued(.placeConsensioSpot, scope, own)) == "Trip\n\nBeach\n\nHills")
        #expect(try read(queued(.placeConsensioSpot, scope, catalog)) == nil)
        let locked = MindMeldLockPayload(roundID: round, gameID: UUID(), word: "Secret", createdAt: .now)
        #expect(try read(queued(.lockMindMeldWord, "mind-meld-lock:\(round.encryptionID)", locked)) == nil)
    }

    @Test func onlyTheBoardStakeAndMatchingWidgetDescriptionAreReadable() throws {
        let move = BoardGameMovePayload(
            kind: .connectFour, gameID: UUID(), gameNumber: 1, expectedVersion: 1, move: 3,
            stake: "Winner picks the movie", ludoColor: nil, createdAt: .now
        )
        let scope = BoardGamePendingWork.scope(for: .connectFour)
        #expect(try read(queued(.boardGameMove, scope, move)) == move.stake)
        #expect(try read(queued(.boardGameMove, BoardGamePendingWork.scope(for: .ludo), move)) == nil)
        let target = MediaAlternativeTarget.widgetDrawing(revisionID: UUID())
        let edit = MediaAlternativeEdit(coupleID: couple, target: target, text: "Blue sky")
        #expect(try read(queued(.updateMediaAlternative, target.scope, edit)) == edit.text)
        let previous = MediaAlternativeEdit(coupleID: UUID(), target: target, text: "Earlier")
        #expect(try read(queued(.updateMediaAlternative, target.scope, previous)) == nil)
        let answer = MediaAlternativeEdit(coupleID: couple, target: .daily(answerID: UUID()), text: "Private")
        #expect(try read(queued(.updateMediaAlternative, answer.target.scope, answer)) == nil)
    }

    /// The drafts keep the newer answer, so this is the only place left to read the refused one.
    @Test func aRefusedDailyAnswerCanBeRead() throws {
        let instance = UUID()
        let answer = DailySubmitAnswerOperationPayload(
            instanceID: instance, answerID: UUID(), content: .text("Original"), coupleID: couple
        )
        #expect(try read(queued(.submitDailyAnswer, "daily-answer:\(instance.encryptionID)", answer)) == "Original")
        #expect(try read(queued(.submitDailyAnswer, "daily-answer:\(UUID().encryptionID)", answer)) == nil)
    }

    @Test func theReviewCannotBypassRetractionOrPrivateTopicChecks() throws {
        let photo = MemoryQueuedUpload(
            mediaAssetID: UUID(), memoryMediaID: memory, coupleID: couple,
            local: .photo(Data([1]), mimeType: "image/jpeg", fileExtension: "jpg"), width: 5, height: 5,
            durationMs: nil, accessibilityText: "", reserveOperation: send, finalizeOperation: send
        )
        let post = PostStoryOperationPayload(
            storyID: memory, caption: "Taken back", upload: photo,
            createdAt: .now, deleteOperation: send
        )
        #expect(try read(queued(.postStory, "story:\(memory.encryptionID)", post)) == nil)
        let question = UUID()
        let instance = TopicInstanceID.make(coupleID: couple, questionID: question)
        let answer = DailySubmitAnswerOperationPayload(
            instanceID: instance, answerID: UUID(), content: .text("Private"),
            topicQuestionID: question, coupleID: couple
        )
        #expect(try read(queued(.submitDailyAnswer, "daily-answer:\(instance.encryptionID)", answer)) == nil)
    }

    @Test func neverFallsBackToDiagnosticsIdentifiersPathsOrSealedData() throws {
        let scope = "memory-note:\(memory.encryptionID)"
        for value in ["\n", #"{"secret":"payload"}"#, owner.uuidString, "file:///tmp/private", " p1.g.wire"] {
            let note = UpsertMemoryNoteOperationPayload(memoryID: memory, expectedRevision: nil, body: value)
            #expect(try read(queued(.upsertMemoryNote, scope, note)) == nil)
        }
    }

    private func creation(couple: UUID) -> CreateMemoryOperationPayload {
        .init(memoryID: memory, coupleID: couple, title: "Summer", memoryDate: "2026-07-05",
              noteBody: "Added", mediaAssetIDs: [], optimisticMedia: [], place: nil, joinedFrom: UUID())
    }

    private func upload(couple: UUID) -> MemoryQueuedUpload {
        .init(mediaAssetID: UUID(), memoryMediaID: UUID(), coupleID: couple, local: .video(fileName: "private.mov"),
              width: 200, height: 100, durationMs: 1_000, accessibilityText: "Video", reserveOperation: send,
              finalizeOperation: send)
    }

    private func media(_ upload: MemoryQueuedUpload, author: UUID, hidden: Bool = false) -> MemoryMediaSnapshot {
        .init(memoryMediaID: upload.memoryMediaID, mediaAssetID: upload.mediaAssetID, ownerUserID: author,
              kind: .video, sortOrder: 1, moderationStatus: hidden ? .hidden : .visible, updatedAt: .now)
    }

    private func queued(
        _ kind: SyncPendingOperationKind, _ scope: String, _ payload: some Encodable,
        status: SyncPendingOperationStatus = .unconfirmed
    ) throws -> PendingSyncOperationSnapshot {
        PendingSyncOperationSnapshot(
            ownerUserID: owner, operation: send, operationKind: kind, idempotencyScope: scope,
            requestHash: nil, requestData: try JSONEncoder().encode(payload), status: status,
            attemptCount: 1, lastAttemptAt: .now, nextRetryAt: nil, lastError: "Server diagnostic",
            completedAt: nil, coupleID: couple
        )
    }

    private func read(_ operation: PendingSyncOperationSnapshot) -> String? {
        UnconfirmedDeliveryText.read(operation, for: identity)
    }
}
