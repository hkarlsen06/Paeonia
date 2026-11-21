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
        let queued = try #require(try await fixture.queuedOperations(.sendThreadMessage).first)
        let result = try await SendChatMessageOperationHandler(
            gateway: fixture.gateway,
            cache: fixture.cache,
            mediaUploadService: uploader
        ).send(queued, context: chatSyncContext(ownerUserID: fixture.ownerUserID))

        #expect(result == .succeeded)
        #expect(await uploader.uploadedParentIDs == [fixture.messageID])
        #expect(await uploader.uploadedAccessibilityTexts == ["Jeg savner deg. En hund bjeffer."])
        #expect(await fixture.gateway.lastMediaAssetIDs == [assetID])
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
        let pending = viewModel.messages.last
        #expect(pending?.attachments?.map(\.localBytes) == [Data([1]), Data([2])])
        #expect(pending?.body == "Look")

        let uploader = ChatVoiceUploader(assetID: UUID())
        let queued = try #require(try await fixture.queuedOperations(.sendThreadMessage).first)
        let result = try await SendChatMessageOperationHandler(
            gateway: fixture.gateway,
            cache: fixture.cache,
            mediaUploadService: uploader
        ).send(queued, context: chatSyncContext(ownerUserID: fixture.ownerUserID))

        #expect(result == .succeeded)
        #expect(await uploader.uploadedPurposes == [.threadPhoto, .threadPhoto])
        #expect(await uploader.uploadedAccessibilityTexts == ["The red boat", "The old dock"])
        // Both photos are reserved under the message's own id, which the server requires.
        let parentIDs = await uploader.uploadedParentIDs
        #expect(Set(parentIDs).count == 1)
        #expect(parentIDs.first == pending?.id)
        #expect(await fixture.gateway.lastMediaAssetIDs?.count == 2)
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
