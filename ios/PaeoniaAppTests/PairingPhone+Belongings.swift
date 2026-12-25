#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp

/// What this person made for one partner and nobody else has yet, one of each kind that the phone
/// keeps in its own way.
struct Belongings {
    enum Kind: CaseIterable {
        case queuedMessage, chatBubble, photoAnswer, memory, memoryDraft, letterDraft, widgetDraft, gameDrawing
        /// The app has one store for these, which every purge test in this process empties. So a test
        /// can tell that they are gone, never that they are kept.
        case voiceDraft, captionDraft

        static let kept = Set(allCases).subtracting([.voiceDraft, .captionDraft])
    }

    let couple: UUID
    let id = UUID()
    var words: String { "only for you \(id)" }
}

extension PairingPhone {
    func makeThings(for couple: UUID) async throws -> Belongings {
        try await openKeys(of: couple)
        let things = Belongings(couple: couple)
        let bytes = Data(things.words.utf8)
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: things.id, clientSequence: 1),
            operationKind: .sendThreadMessage, idempotencyScope: "thread", requestData: bytes, coupleID: couple
        ))
        await chats.append(ThreadChatMessage(
            id: things.id, threadID: nil, subjectID: ThreadChatSubject.coupleChatID, senderUserID: owner,
            body: things.words, createdAt: .now, clientOperationID: things.id, delivery: .sending
        ), ownerUserID: owner)
        try photos.writeStagedMedia(bytes, instanceID: things.id)
        _ = try await memories.createMemory(
            ownerUserID: owner, coupleID: couple, title: things.words, memoryDate: "2026-12-24", noteBody: "note",
            operation: operation()
        )
        try LocalMemoryDraftStore.shared.setDraft(MemoryDraft(note: things.words), for: owner)
        let letter = LetterDraft(content: LetterContent(templateKey: .blank, body: things.words))
        #expect(await mail.saveDraft(letter, ownerUserID: owner, ifGeneration: await mail.draftGeneration))
        try FileWidgetDrawingDraftStore.shared.saveDraft(
            bytes, base: "", description: "", for: WidgetDrawingDraftKey(ownerUserID: owner, coupleID: couple)
        )
        drawings.saveRescuedDrawing(bytes, ownerUserID: owner)
        try saveChatDrafts(things)
        return things
    }

    /// The things that are still on this phone, wherever they would show.
    func kinds(of things: Belongings) async throws -> Set<Belongings.Kind> {
        var found = try draftsAtHand(of: things)
        let queued = try await queue.operationsForMediaRetention(ownerUserID: owner, kind: .sendThreadMessage) ?? []
        if queued.contains(where: { $0.operation.clientID == things.id }) { found.insert(.queuedMessage) }
        let bubbles = await chats.messages(ownerUserID: owner, subjectID: ThreadChatSubject.coupleChatID)
        if bubbles.contains(where: { $0.id == things.id }) { found.insert(.chatBubble) }
        let saved = try await memories.loadCachedMemories(ownerUserID: owner)
        if saved.contains(where: { $0.snapshot.title == things.words }) { found.insert(.memory) }
        if try await mail.storedDraft(ownerUserID: owner).draft?.content.body == things.words {
            found.insert(.letterDraft)
        }
        return found
    }

    /// Those that can be read without a wait, so a test sees them the moment something is on screen.
    func draftsAtHand(of things: Belongings) throws -> Set<Belongings.Kind> {
        let bytes = Data(things.words.utf8)
        var found: Set<Belongings.Kind> = []
        if photos.stagedMediaData(instanceID: things.id) != nil { found.insert(.photoAnswer) }
        if try LocalMemoryDraftStore.shared.draft(for: owner)?.note == things.words { found.insert(.memoryDraft) }
        if drawings.rescuedDrawing(ownerUserID: owner) == bytes { found.insert(.gameDrawing) }
        let drawing = WidgetDrawingDraftKey(ownerUserID: owner, coupleID: things.couple)
        if FileWidgetDrawingDraftStore.shared.draft(for: drawing) == bytes { found.insert(.widgetDraft) }
        let voices = FileThreadChatVoiceDraftStore.shared
        if try voices.read(voiceKey(things.couple), generation: voices.generation)?.transcript == things.words {
            found.insert(.voiceDraft)
        }
        let captions = FileThreadChatAttachmentDraftStore.shared
        if try captions.read(captionKey(things.couple), generation: captions.generation)?.caption == things.words {
            found.insert(.captionDraft)
        }
        return found
    }

    func removeSharedDrafts() {
        LocalMemoryDraftStore.shared.clearDraft(for: owner)
        FileWidgetDrawingDraftStore.shared.clearDraft(for: owner)
    }

    var memories: MemoryDataService {
        MemoryDataService(
            memoryStore: SwiftDataMemoryRecordRepository(container: fixture.localStore.container, mediaCache: nil),
            pendingOperationStore: queue
        )
    }

    private func saveChatDrafts(_ things: Belongings) throws {
        let voices = FileThreadChatVoiceDraftStore.shared
        let voice = voiceKey(things.couple)
        if let writer = voices.beginEditing(voice, generation: voices.generation) {
            let draft = ThreadChatVoiceDraft(audio: Data([1]), durationMs: 1, transcript: things.words)
            try voices.save(draft, for: voice, generation: voices.generation, writerID: writer)
        }
        let captions = FileThreadChatAttachmentDraftStore.shared
        let caption = captionKey(things.couple)
        if let writer = captions.beginEditing(caption, generation: captions.generation) {
            let draft = ThreadChatAttachmentDraft(attachments: [], caption: things.words)
            try captions.save(draft, for: caption, generation: captions.generation, writerID: writer)
        }
    }

    private func voiceKey(_ couple: UUID) -> ThreadChatVoiceDraftKey {
        ThreadChatVoiceDraftKey(ownerUserID: owner, coupleID: couple, subject: .couple)
    }

    private func captionKey(_ couple: UUID) -> ThreadChatAttachmentDraftKey {
        ThreadChatAttachmentDraftKey(ownerUserID: owner, coupleID: couple, subject: .couple)
    }
}
#endif
