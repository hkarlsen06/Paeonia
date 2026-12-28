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
        var story: PostStoryOperationPayload?
        var memory: MemoryRecord?
        /// Read before anything was written, so a purge since then keeps the story's video out of the cache.
        var videoGeneration: UInt64 = 0
    }

    let outbox: any PendingSyncOperationPersisting
    let memories: any MemoryRecordPersisting
    let chats: any ThreadChatServicing
    let chatCache: any ThreadChatCaching
    let imageCache: (any MemoryMediaImageCacheWriting)?
    let operationProvider: any SyncClientOperationProviding
    var unsentPictures = FileThreadChatAttachmentDraftStore.shared
    /// The person still signed in, in the relationship the picture was taken in.
    let currentAccount: () -> Account?

    private enum Failure: Error { case unreadable, ended }

    /// Every place's write and copied files, before any of it is saved.
    private struct Parcel {
        var requests: [PendingSyncOperationRequest] = []
        var saved = Saved()
        var attachments: [ThreadChatAttachment] = []
        var uploads: [MemoryQueuedUpload] = []
        var videos: [URL] = []

        func deleteFiles() {
            ThreadChatMediaFiles.delete(attachments)
            MemoryQueuedUploads.deleteFiles(of: uploads)
            for video in videos { try? FileManager.default.removeItem(at: video) }
        }
    }

    /// The picture and what goes with it to every place.
    private struct Picture {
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
            guard isCurrent(account, picture.token), !Task.isCancelled else { throw Failure.ended }
            if let memory = parcel.saved.memory {
                try await memories.saveLocal(memory, sending: parcel.requests, in: outbox)
            } else {
                try await outbox.enqueue(parcel.requests)
            }
        } catch {
            parcel.deleteFiles()
            return nil
        }
        // From here on it is saved, so nothing may report a failure and invite a second send.
        for message in parcel.saved.messages {
            await chatCache.append(message, ownerUserID: account.userID, token: picture.token)
        }
        return parcel.saved
    }

    private func isCurrent(_ account: Account, _ token: LocalPrivacyWriteGuard.Token) -> Bool {
        LocalPrivacyWriteGuard.shared.isCurrent(token) && currentAccount() == account
    }

    // MARK: - Places

    private func packMessage(
        _ picture: Picture, to subject: ThreadChatSubject, viewOnce: Bool, into parcel: inout Parcel
    ) async throws {
        let account = picture.account
        guard let attachment = await ThreadChatAttachment.fromCamera(
            picture.media, words: picture.words, accessibilityText: picture.accessibilityText
        ) else { throw Failure.unreadable }
        parcel.attachments.append(attachment)
        guard let payload = ThreadChatAttachmentsPayload(sending: [attachment], operations: operationProvider)
        else { throw Failure.unreadable }
        let threadID = await chats.cachedThreadSummaries(ownerUserID: account.userID)
            .first { $0.subject == subject && $0.coupleID == account.coupleID }?.threadID
        let isCreating = await chats.hasPendingThreadCreation(
            ownerUserID: account.userID, coupleID: account.coupleID, subjectID: subject.id)
        let message = OutgoingChatMessage(
            ownerUserID: account.userID, coupleID: account.coupleID, subject: subject, threadID: threadID,
            body: "", attachments: payload, createThread: threadID == nil && !isCreating, replyTo: nil,
            operation: operationProvider.makeOperation(), viewOnce: viewOnce
        )
        parcel.requests.append(try message.request(privacyToken: picture.token))
        parcel.saved.messages.append(message.sendingCopy)
    }

    private func packStory(_ picture: Picture, into parcel: inout Parcel) async throws {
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
        parcel.saved.story = payload
    }

    private func packMemory(
        _ picture: Picture, title: String, now: Date, into parcel: inout Parcel
    ) async throws {
        let account = picture.account
        let item = try await MemoryDraftMedia.fromCamera(
            picture.media, words: picture.words, accessibilityText: picture.accessibilityText)
        if let video = item.video { parcel.videos.append(video.fileURL) }
        // Its own preparation, so it never touches the picks of a memory form that is open.
        let preparation = MemoryMediaPreparation(imageCache: imageCache, operationProvider: operationProvider)
        guard let prepared = await preparation.prepare(
            [item], coupleID: account.coupleID, ownerUserID: account.userID, startingSortOrder: 0,
            token: picture.token
        ) else { throw Failure.unreadable }
        let creation = try MemoryDataService.creation(
            CreateMemoryOperationPayload(
                memoryID: UUID(),
                coupleID: account.coupleID,
                title: MemoryDataService.validTitle(title),
                memoryDate: MemoryTimeline.localDateString(for: now),
                noteBody: nil,
                mediaAssetIDs: prepared.snapshots.map(\.mediaAssetID),
                optimisticMedia: prepared.snapshots,
                place: nil,
                visitID: nil,
                callID: nil,
                uploads: prepared.uploads
            ),
            ownerUserID: account.userID, operation: operationProvider.makeOperation(), privacyToken: picture.token
        )
        parcel.requests.append(creation.request)
        parcel.saved.memory = creation.record
    }
}
