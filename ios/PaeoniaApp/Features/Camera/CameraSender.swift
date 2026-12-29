import Foundation

/// Sends one photo or video from the camera in the tab bar to every place ticked in "Send to".
///
/// Each place gets its own copy of the file, its own ids and its own write in the outbox, so one
/// that fails never holds back, repeats or deletes another. All the writes go into the phone's
/// database in one save. Either every ticked place has its write when Send returns true, also when
/// the app closes right after, or none has and the picture is still in the editor.
struct CameraSender {
    struct Account: Equatable {
        let userID: UUID
        let coupleID: UUID
    }

    /// What was saved, for the screens that show it while it sends.
    struct Saved {
        var messages: [ThreadChatMessage] = []
        var stories: [PostStoryOperationPayload] = []
        var memory: MemoryRecord?
        /// Read before anything was written, so a purge since then keeps the story's video out of the cache.
        var videoGeneration: UInt64 = 0
    }

    let outbox: any PendingSyncOperationPersisting
    let memories: any MemoryRecordPersisting
    let chats: any ThreadChatServicing
    let chatCache: any ThreadChatCaching
    let imageCache: (any MemoryMediaImageCacheWriting)?
    var operationProvider: any SyncClientOperationProviding
    var unsentPictures = FileThreadChatAttachmentDraftStore.shared
    /// The person still signed in, in the relationship the picture was taken in.
    let currentAccount: () -> Account?

    enum Failure: Error { case unreadable, ended }

    /// Every place's write and copied files, before any of it is saved.
    struct Parcel {
        var requests: [PendingSyncOperationRequest] = []
        var saved = Saved()
        var attachments: [ThreadChatAttachment] = []
        var uploads: [MemoryQueuedUpload] = []
        var videos: [URL] = []
        /// Photos from the share menu, small enough for a chat, by their place in the parcel. Every chat gets the same.
        var smallPhotos: [Int: ThreadChatAttachment] = [:]

        func deleteFiles() {
            ThreadChatMediaFiles.delete(attachments)
            MemoryQueuedUploads.deleteFiles(of: uploads)
            for video in videos { try? FileManager.default.removeItem(at: video) }
        }
    }

    /// The picture and what goes with it to every place.
    struct Picture {
        let media: StoryPostMedia
        let words: String
        let accessibilityText: String
        let account: Account
        let token: LocalPrivacyWriteGuard.Token
    }

    /// Returns nil when nothing was saved. `token` is from when the camera took the picture, so
    /// nothing goes out after a breakup or a sign-out since then.
    func send(
        _ media: StoryPostMedia, to choice: CameraSendChoice, words: String, accessibilityText: String,
        from account: Account, token: LocalPrivacyWriteGuard.Token, now: Date = .now
    ) async -> Saved? {
        guard !choice.places.isEmpty, isCurrent(account, token) else { return nil }
        let picture = Picture(
            media: media, words: words, accessibilityText: accessibilityText, account: account, token: token)
        let unsent = unsentPicture(of: account)
        await unsent.save(media, words: words, accessibilityText: accessibilityText)
        let saved = await queue(picture, to: choice, now: now)
        // Either it is queued, or the editor still has it.
        await unsent.remove()
        return saved
    }

    func unsentPicture(of account: Account) -> CameraUnsentPicture {
        CameraUnsentPicture(ownerUserID: account.userID, coupleID: account.coupleID, store: unsentPictures)
    }

    private func queue(_ picture: Picture, to choice: CameraSendChoice, now: Date) async -> Saved? {
        let account = picture.account
        var parcel = Parcel()
        parcel.saved.videoGeneration = await VideoFileCache.shared?.privacyGeneration ?? 0
        do {
            for place in choice.places {
                switch place {
                case .justUs: try await packMessage(picture, to: .couple, viewOnce: true, into: &parcel)
                case let .question(id): try await packMessage(picture, to: .question(id), viewOnce: false, into: &parcel)
                case .story: try await packStory(picture, into: &parcel)
                case .memories:
                    try await packMemory(picture, title: choice.savedMemoryTitle(on: now), now: now, into: &parcel)
                }
            }
            try await save(parcel, from: account, token: picture.token)
        } catch {
            parcel.deleteFiles()
            return nil
        }
        return parcel.saved
    }

    /// Saves every write at once, or none of them.
    func save(_ parcel: Parcel, from account: Account, token: LocalPrivacyWriteGuard.Token) async throws {
        guard isCurrent(account, token), !Task.isCancelled else { throw Failure.ended }
        if let memory = parcel.saved.memory {
            try await memories.saveLocal(memory, sending: parcel.requests, in: outbox)
        } else {
            try await outbox.enqueue(parcel.requests)
        }
        // From here on it is saved, so nothing may report a failure and invite a second send.
        for message in parcel.saved.messages {
            await chatCache.append(message, ownerUserID: account.userID, token: token)
        }
    }

    private func isCurrent(_ account: Account, _ token: LocalPrivacyWriteGuard.Token) -> Bool {
        LocalPrivacyWriteGuard.shared.isCurrent(token) && currentAccount() == account
    }

    // MARK: - Places

    func packMessage(
        _ picture: Picture, to subject: ThreadChatSubject, viewOnce: Bool, into parcel: inout Parcel
    ) async throws {
        guard let attachment = await ThreadChatAttachment.fromCamera(
            picture.media, words: picture.words, accessibilityText: picture.accessibilityText
        ) else { throw Failure.unreadable }
        parcel.attachments.append(attachment)
        guard let payload = ThreadChatAttachmentsPayload(sending: [attachment], operations: operationProvider)
        else { throw Failure.unreadable }
        try await packMessage(
            "", payload, to: subject, viewOnce: viewOnce, from: picture.account, token: picture.token, into: &parcel)
    }

    /// One message, with text or attachments.
    func packMessage(
        _ body: String, _ attachments: ThreadChatAttachmentsPayload?, to subject: ThreadChatSubject, viewOnce: Bool,
        from account: Account, token: LocalPrivacyWriteGuard.Token, into parcel: inout Parcel
    ) async throws {
        let threadID = await chats.cachedThreadSummaries(ownerUserID: account.userID)
            .first { $0.subject == subject && $0.coupleID == account.coupleID }?.threadID
        // Also when an earlier message of the same send makes the chat.
        var isCreating = parcel.saved.messages.contains { $0.subjectID == subject.id }
        if !isCreating {
            isCreating = await chats.hasPendingThreadCreation(
                ownerUserID: account.userID, coupleID: account.coupleID, subjectID: subject.id)
        }
        let message = OutgoingChatMessage(
            ownerUserID: account.userID, coupleID: account.coupleID, subject: subject, threadID: threadID,
            body: body, attachments: attachments, createThread: threadID == nil && !isCreating, replyTo: nil,
            operation: operationProvider.makeOperation(), viewOnce: viewOnce
        )
        parcel.requests.append(try message.request(privacyToken: token))
        parcel.saved.messages.append(message.sendingCopy)
    }

    func packStory(_ picture: Picture, into parcel: inout Parcel) async throws {
        let mediaAssetID = UUID()
        guard let prepared = await StoryQueuedMedia.prepare(picture.media, mediaAssetID: mediaAssetID)
        else { throw Failure.unreadable }
        let payload = prepared.makePayload(
            using: operationProvider, mediaAssetID: mediaAssetID, coupleID: picture.account.coupleID,
            caption: picture.words, accessibilityText: picture.accessibilityText
        )
        parcel.uploads.append(payload.upload)
        parcel.requests.append(try payload.request(
            ownerUserID: picture.account.userID, operation: operationProvider.makeOperation(),
            privacyToken: picture.token))
        parcel.saved.stories.append(payload)
    }

    private func packMemory(
        _ picture: Picture, title: String, now: Date, into parcel: inout Parcel
    ) async throws {
        try await packMemory([picture], title: title, day: MemoryTimeline.localDateString(for: now), into: &parcel)
    }

    /// One memory with every picture, in order.
    func packMemory(_ pictures: [Picture], title: String, day: String, into parcel: inout Parcel) async throws {
        guard let account = pictures.first?.account, let token = pictures.first?.token else { return }
        var items: [MemoryDraftMedia] = []
        for picture in pictures {
            let item = try await MemoryDraftMedia.fromCamera(
                picture.media, words: picture.words, accessibilityText: picture.accessibilityText)
            if let video = item.video { parcel.videos.append(video.fileURL) }
            items.append(item)
        }
        // Its own preparation, so it never touches the picks of a memory form that is open.
        let preparation = MemoryMediaPreparation(imageCache: imageCache, operationProvider: operationProvider)
        guard let prepared = await preparation.prepare(
            items, coupleID: account.coupleID, ownerUserID: account.userID, startingSortOrder: 0, token: token
        ) else { throw Failure.unreadable }
        let creation = try MemoryDataService.creation(
            CreateMemoryOperationPayload(
                memoryID: UUID(),
                coupleID: account.coupleID,
                title: MemoryDataService.validTitle(title),
                memoryDate: day,
                noteBody: nil,
                mediaAssetIDs: prepared.snapshots.map(\.mediaAssetID),
                optimisticMedia: prepared.snapshots,
                place: nil,
                visitID: nil,
                callID: nil,
                uploads: prepared.uploads
            ),
            ownerUserID: account.userID, operation: operationProvider.makeOperation(), privacyToken: token
        )
        parcel.requests.append(creation.request)
        parcel.saved.memory = creation.record
    }
}
