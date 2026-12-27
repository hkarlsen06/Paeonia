import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ThreadChatVoiceTests {
    private func queueVoice(_ fixture: ChatTestFixture, _ service: ThreadChatService, data: Data) async throws {
        _ = try await service.queueVoiceMessage(
            ownerUserID: fixture.ownerUserID,
            coupleID: fixture.question.coupleID,
            subject: .question(fixture.question.questionID),
            threadID: fixture.threadID,
            voice: ThreadChatVoicePayload(
                messageID: fixture.messageID,
                data: data,
                durationMs: 1_500,
                reserveOperation: fixture.operationProvider.makeOperation(),
                finalizeOperation: fixture.operationProvider.makeOperation(),
                transcript: "Jeg savner deg. En hund bjeffer."
            ),
            createThread: false,
            replyTo: nil,
            operation: fixture.operationProvider.makeOperation()
        )
    }

    @Test func aRefusedVoiceQueueKeepsTheRecordingForEditingAndRetry() async throws {
        let fixture = ChatTestFixture()
        let viewModel = fixture.makeViewModel()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes = Data([1, 2, 3])
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let tooLong = String(repeating: "x", count: PhotoDescription.maximumLength + 1)
        let queued = await viewModel.sendVoice(fileURL: url, durationMs: 1_000, transcript: tooLong)
        #expect(!queued)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @Test func aQueuedVoiceMessageUploadsItsRecordingAndSendsTheUpload() async throws {
        let fixture = ChatTestFixture()
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let service = fixture.makeService()
        let recording = Data([1, 2, 3])
        try await queueVoice(fixture, service, data: recording)

        let pending = await fixture.pendingMessages(service)
        #expect(pending.map(\.id) == [fixture.messageID])
        #expect(pending.first?.voice?.data == recording)
        #expect(pending.first?.voice?.transcript == "Jeg savner deg. En hund bjeffer.")

        let assetID = UUID()
        let uploader = ChatVoiceUploader(assetID: assetID)
        let copies = EvictionRecorder()
        let queued = try #require(try await fixture.queuedOperations(.sendThreadMessage).first)
        let result = try await SendChatMessageOperationHandler(
            gateway: fixture.gateway,
            cache: fixture.cache,
            mediaUploadService: uploader,
            imageCache: copies
        ).send(queued, context: chatSyncContext(ownerUserID: fixture.ownerUserID))

        #expect(result == .succeeded)
        #expect(await uploader.uploadedParentIDs == [fixture.messageID])
        #expect(await uploader.uploadedAccessibilityTexts == ["Jeg savner deg. En hund bjeffer."])
        #expect(await fixture.gateway.lastMediaAssetIDs == [assetID])
        let context = MediaReadContext(.voice, parentID: fixture.messageID, authorID: fixture.ownerUserID)
        #expect(await copies.cached[assetID] == .init(data: recording, context: context))
        let cached = await fixture.cachedMessages()
        #expect(cached.first?.delivery == .sent)
        #expect(cached.first?.voice?.transcript == "Jeg savner deg. En hund bjeffer.")
    }

    @Test func aFailedVoiceSendKeepsItsRecordingAndTranscriptForRetry() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let recording = Data([1, 2, 3])
        try await queueVoice(fixture, service, data: recording)
        let operation = try #require(try await fixture.queuedOperations(.sendThreadMessage).first)
        await SendChatMessageOperationHandler(gateway: fixture.gateway, cache: fixture.cache)
            .gaveUp(on: operation, context: chatSyncContext(ownerUserID: fixture.ownerUserID))
        let cached = await fixture.cachedMessages()
        #expect(cached.first?.delivery == .failed)
        #expect(cached.first?.voice?.data == recording)
        #expect(cached.first?.voice?.transcript == "Jeg savner deg. En hund bjeffer.")
    }

    @Test func aConfirmedVoiceMessageKeepsPlayingFromThisPhone() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatVoice-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let owner = UUID()
        let operationID = UUID()
        let message = ThreadChatMessage(
            id: UUID(), threadID: nil, subjectID: UUID(), senderUserID: owner, body: "",
            createdAt: Date(timeIntervalSince1970: 1), clientOperationID: operationID, delivery: .sending,
            voice: ThreadChatVoice(data: Data([7]), durationMs: 900, transcript: "A dog barks.")
        )
        await cache.append(message, ownerUserID: owner)

        await cache.confirm(
            ThreadChatConfirmedSend(
                subject: .question(message.subjectID),
                coupleID: UUID(),
                clientOperationID: operationID,
                threadID: UUID(),
                messageID: message.id,
                body: "",
                senderUserID: owner,
                createdAt: message.createdAt
            ),
            ownerUserID: owner
        )

        let reopened = FileThreadChatCache(directoryURL: directory)
        let confirmed = try #require(await reopened.messages(ownerUserID: owner, subjectID: message.subjectID).first)
        #expect(confirmed.delivery == .sent)
        #expect(confirmed.voice == message.voice)
    }

    @Test func aPhotoMessageUploadsEachPhotoAsAChatPhotoAndSendsThemInOrder() async throws {
        let fixture = ChatTestFixture()
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        await fixture.cache.saveMessages(
            [fixture.remoteMessage(body: "Earlier")],
            ownerUserID: fixture.ownerUserID,
            subjectID: fixture.question.questionID
        )
        let viewModel = fixture.makeViewModel()
        await viewModel.prepare()
        let attachments = [
            ThreadChatAttachment(
                kind: .photo, local: .bytes(Data([1])), width: 400, height: 300, accessibilityText: "The red boat"
            ),
            ThreadChatAttachment(
                kind: .photo, local: .bytes(Data([2])), width: 300, height: 400, accessibilityText: "The old dock"
            ),
        ]

        #expect(await viewModel.send("Look", attachments: attachments))
        let pending = try #require(viewModel.messages.last)
        #expect(pending.attachments?.map(\.localBytes) == [Data([1]), Data([2])])
        #expect(pending.body == "Look")

        let copies = EvictionRecorder()
        let uploader = OutOfOrderPhotoUploader(copies: copies)
        let queued = try #require(try await fixture.queuedOperations(.sendThreadMessage).first)
        let result = try await SendChatMessageOperationHandler(
            gateway: fixture.gateway, cache: fixture.cache, mediaUploadService: uploader, imageCache: copies
        ).send(queued, context: chatSyncContext(ownerUserID: fixture.ownerUserID))

        #expect(result == .succeeded)
        let ids = try #require(await fixture.gateway.lastMediaAssetIDs)
        let uploaded = await uploader.uploaded
        let sent = ids.compactMap { uploaded[$0] }
        #expect(sent.map(\.purpose) == [.threadPhoto, .threadPhoto])
        #expect(sent.map(\.accessibilityText) == ["The red boat", "The old dock"])
        #expect(await uploader.parentIDs == [pending.id])
        let context = MediaReadContext(.chat, parentID: pending.id, authorID: fixture.ownerUserID)
        let cached = await copies.cached
        #expect(ids.compactMap { cached[$0]?.data } == [Data([1]), Data([2])])
        #expect(ids.compactMap { cached[$0]?.context } == [context, context])
    }

    @Test func aViewOncePhotoLeavesNoSentCopyForItsAuthor() async throws {
        let fixture = ChatTestFixture()
        let item = ThreadChatAttachmentsPayload.Item(
            kind: .photo, local: .bytes(Data([1])), width: 400, height: 300,
            reserveOperation: fixture.operationProvider.makeOperation(),
            finalizeOperation: fixture.operationProvider.makeOperation()
        )
        _ = try await fixture.makeService().queueViewOnceMessage(
            ownerUserID: fixture.ownerUserID, coupleID: fixture.question.coupleID,
            subject: .question(fixture.question.questionID), threadID: nil,
            attachments: .init(messageID: fixture.messageID, items: [item]),
            createThread: true, operation: fixture.operationProvider.makeOperation()
        )
        let queued = try #require(try await fixture.queuedOperations(.createChatThreadWithMessage).first)
        let copies = EvictionRecorder()
        let assetID = UUID()
        let result = try await CreateChatThreadOperationHandler(
            gateway: fixture.gateway, cache: fixture.cache,
            mediaUploadService: ChatVoiceUploader(assetID: assetID), imageCache: copies
        ).send(queued, context: chatSyncContext(ownerUserID: fixture.ownerUserID))

        #expect(result == .succeeded)
        #expect(await fixture.gateway.lastMediaAssetIDs == [assetID])
        #expect(await copies.cached.isEmpty)
    }

    @Test func aQueuedVideoKeepsItsKindAndFileUntilTheSendIsSaved() async throws {
        let fixture = ChatTestFixture()
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let bytes = Data("a prepared video".utf8)
        let name = "\(UUID().uuidString.lowercased()).mp4"
        try FileManager.default.createDirectory(at: ThreadChatMediaFiles.directory, withIntermediateDirectories: true)
        try bytes.write(to: ThreadChatMediaFiles.url(named: name))
        defer { try? FileManager.default.removeItem(at: ThreadChatMediaFiles.url(named: name)) }
        let video = ThreadChatAttachment(
            kind: .video, local: .file(name: name), width: 720, height: 1_280, durationMs: 42_000,
            accessibilityText: "Waves on the pier"
        )

        let viewModel = fixture.makeViewModel()
        await viewModel.prepare()
        #expect(await viewModel.send("", attachments: [video]))
        let queued = try #require(try await fixture.queuedOperations(.sendThreadMessage).first)
        let requestData = try #require(queued.requestData)
        #expect(!requestData.contains(Data(bytes.base64EncodedString().utf8)))

        // A new screen reads the message back from the send queue.
        let reopened = fixture.makeViewModel()
        await reopened.prepare()
        let pending = try #require(reopened.messages.last?.attachments?.first)
        #expect(pending.kind == .video)
        #expect(pending.localFileURL == ThreadChatMediaFiles.url(named: name))
        #expect(pending.durationMs == 42_000)

        let uploader = ChatVoiceUploader(assetID: UUID())
        let handler = SendChatMessageOperationHandler(
            gateway: fixture.gateway,
            cache: fixture.cache,
            mediaUploadService: uploader
        )
        let context = chatSyncContext(ownerUserID: fixture.ownerUserID)
        #expect(try await handler.send(queued, context: context) == .succeeded)
        #expect(await uploader.uploadedMimeTypes == ["video/mp4"])
        #expect(await uploader.uploadedAccessibilityTexts == ["Waves on the pier"])

        // The app may stop before the send queue saves the success, and then sends again.
        #expect(try await handler.send(queued, context: context) == .succeeded)
        await handler.didRecordSuccess(of: queued)
        #expect(!FileManager.default.fileExists(atPath: ThreadChatMediaFiles.url(named: name).path))
        // Before the live row arrives the viewer already needs to read the uploaded copy.
        let sent = try #require(await fixture.cachedMessages().first)
        let expected = MediaReadContext(.chat, parentID: sent.id, authorID: fixture.ownerUserID)
        #expect(sent.attachments?.first?.mediaContext == expected)
    }

    @Test func theServerCopyOfAVoiceMessageIsMatchedByItsID() {
        let me = UUID()
        func pendingVoice(_ id: UUID) -> ThreadChatMessage {
            ThreadChatMessage(
                id: id, threadID: nil, subjectID: UUID(), senderUserID: me, body: "",
                createdAt: Date(timeIntervalSince1970: 1), clientOperationID: UUID(), delivery: .sending,
                voice: ThreadChatVoice(data: Data([1]))
            )
        }
        let first = pendingVoice(UUID())
        let second = pendingVoice(UUID())
        let remoteSecond = ThreadChatMessage(
            id: second.id, threadID: UUID(), subjectID: second.subjectID, senderUserID: me, body: "",
            createdAt: Date(timeIntervalSince1970: 2), clientOperationID: nil, delivery: .sent,
            voice: ThreadChatVoice(mediaAssetID: UUID())
        )

        let claimed = ThreadChatMessage.claimingPending(
            remote: [remoteSecond],
            cached: [],
            pending: [first, second]
        )

        #expect(claimed.first?.clientOperationID == second.clientOperationID)
    }
}

/// Hold the first upload until the second has reached the local cache.
private actor OutOfOrderPhotoUploader {
    let copies: EvictionRecorder
    private(set) var uploaded: [UUID: DailyAnswerUploadMedia] = [:]
    private(set) var parentIDs: Set<UUID> = []

    init(copies: EvictionRecorder) {
        self.copies = copies
    }

    func uploadMedia(
        _ media: DailyAnswerUploadMedia, answerID: UUID, coupleID _: UUID,
        reserveOperation: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) async throws -> UUID {
        if media.data == Data([1]) {
            guard await waitUntil({ [copies] in await copies.cached.count == 1 }) else {
                throw ChatTestError.requested
            }
        }
        parentIDs.insert(answerID)
        uploaded[reserveOperation.id] = media
        return reserveOperation.id
    }
}

extension OutOfOrderPhotoUploader: DailyAnswerMediaUploading {}
