import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct EncryptedMediaRetryTests {
    @Test func droppedUploadResendsIdenticalCiphertextAndRejectsChangedInput() async throws {
        let stub = try MediaUploadStub()
        let uploader = MediaUploader(client: try stub.makeClient())
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let finalize = SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
        let photo = try EncryptedMediaTests.photo()
        let upload = MediaUpload.widgetPhoto(parentID: UUID(), coupleID: stub.coupleID, width: 20, height: 10)
        stub.failsUploads = true
        await #expect(throws: (any Error).self) {
            try await uploader.upload(photo, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        }
        let ciphertext = try #require(stub.uploadedBody)
        let intent = try #require(stub.reserveArgs["p_encrypted_reservation"] as? String)
        #expect(ciphertext != photo)
        stub.failsUploads = false
        var changed = photo
        changed[20] ^= 1
        await #expect(throws: ContentProtectionError.conflictingRevision) {
            try await uploader.upload(changed, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        }
        #expect(stub.requestLabels.filter { $0 == "upload" }.count == 1)
        let id = try await uploader.upload(photo, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        #expect(stub.reserveArgs["p_encrypted_reservation"] as? String == intent)
        #expect(id == stub.mediaAssetID)
        #expect(stub.uploadedBody == ciphertext)
        try stub.verifyUpload(original: photo)
    }

    @Test func droppedFinalReplyOnlyRetriesTheExactFinalization() async throws {
        let stub = try MediaUploadStub()
        let uploader = MediaUploader(client: try stub.makeClient())
        let photo = try EncryptedMediaTests.photo()
        let upload = MediaUpload.widgetPhoto(parentID: UUID(), coupleID: stub.coupleID, width: 20, height: 10)
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let finalize = SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
        stub.loseNextFinalReply()
        let id = try await uploader.upload(photo, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        #expect(id == stub.mediaAssetID)
        #expect(stub.finalizations.count == 2)
        #expect(stub.finalizations.first == stub.finalizations.last)
        #expect(stub.requestLabels.filter { $0 == "upload" }.count == 1)
        try stub.verifyUpload(original: photo)
    }

    @Test func finalizationAfterLockCannotRetryEvenWithTheSameKeys() async throws {
        let pair = EncryptionFixture.Pair()
        let phone = PaeoniaEncryption.inMemory()
        let keys = pair.session(for: pair.alice)
        phone.install(keys)
        let stub = try MediaUploadStub(alice: phone, bob: .inMemory())
        let uploader = MediaUploader(client: try stub.makeClient())
        let photo = try EncryptedMediaTests.photo()
        let upload = MediaUpload.widgetPhoto(parentID: UUID(), coupleID: stub.coupleID, width: 20, height: 10)
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let finalize = SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
        stub.loseNextFinalReply {
            phone.lock()
            phone.install(keys)
        }
        await #expect(throws: ContentProtectionError.revoked) {
            try await uploader.upload(photo, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        }
        #expect(stub.finalizations.count == 1)
    }

    @Test func aRestartAuthenticatesEverySegmentOfTheStagedFileWithoutAPlaintextChecksum() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let temporary = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let upload = MediaUpload.widgetDrawing(
            revisionID: UUID(), coupleID: try alice.requireIdentity().coupleID, pathContext: .widgetCanvas(UUID())
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let context = try upload.context(for: operation, encryption: alice)
        let original = Data(repeating: 71, count: 2_097_152)
        let before = EncryptedMediaUploadStore(directory: temporary)
        let first = try await before.prepare(original, metadata: upload.metadata, context: context, encryption: alice)
        let ciphertext = try Data(contentsOf: first.url)
        let saved = try Data(contentsOf: first.url.deletingLastPathComponent().appending(path: "reference"))
        #expect(!saved.contains(Data(SHA256.hash(data: original).paeoniaHexString.utf8)))
        let after = EncryptedMediaUploadStore(directory: temporary)
        let next = try await after.prepare(original, metadata: upload.metadata, context: context, encryption: alice)
        #expect(next.reference == first.reference)
        #expect(try Data(contentsOf: next.url) == ciphertext)
        #expect(try EncryptedMedia.open(ciphertext, reference: next.reference, encryption: bob) == original)
        await #expect(throws: ContentProtectionError.wrongContext) {
            try await after.prepare(original, metadata: upload.metadata, context: context, encryption: bob)
        }
        var modified = ciphertext
        modified[1_100_000] ^= 1
        try modified.write(to: next.url)
        await #expect(throws: (any Error).self) {
            try await after.prepare(original, metadata: upload.metadata, context: context, encryption: alice)
        }
        try await after.removeAll()
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
    }

    @Test func sweepingAbandonedWidgetReceiptsRespectsTheReaderAgeAndConcurrentRetries() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let temporary = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let upload = MediaUpload.widgetDrawing(
            revisionID: UUID(), coupleID: try alice.requireIdentity().coupleID, pathContext: .widgetCanvas(UUID())
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let context = try upload.context(for: operation, encryption: alice)
        let owner = context.item.ownerUserID
        let bytes = Data(repeating: 19, count: 2_097_152)
        let initial = EncryptedMediaUploadStore(directory: temporary)
        async let one = initial.prepare(bytes, metadata: upload.metadata, context: context, encryption: alice)
        async let two = initial.prepare(bytes, metadata: upload.metadata, context: context, encryption: alice)
        let (first, second) = try await (one, two)
        #expect(first.reference == second.reference)
        #expect(first.url == second.url)
        #expect(await initial.sweepCandidates(owner: owner, before: .distantFuture).isEmpty)
        let next = EncryptedMediaUploadStore(directory: temporary)
        let other = try bob.requireIdentity().userID
        #expect(await next.sweepCandidates(owner: other, before: .distantFuture).isEmpty)
        #expect(await next.sweepCandidates(owner: owner, before: .distantPast).isEmpty)
        let candidates = await next.sweepCandidates(owner: owner, before: .distantFuture)
        #expect(candidates == [context.item])
        _ = try await next.prepare(bytes, metadata: upload.metadata, context: context, encryption: alice)
        await next.discardAbandoned(candidates)
        #expect(FileManager.default.fileExists(atPath: first.url.path))
        await next.finalized(context.item)
        #expect(!FileManager.default.fileExists(atPath: first.url.path))
        let last = EncryptedMediaUploadStore(directory: temporary)
        let receipts = await last.sweepCandidates(owner: owner, before: .distantFuture)
        #expect(receipts == [context.item])
        let receipt = try await last.widgetReference(mediaAssetID: context.item.id, encryption: alice)
        #expect(receipt == first.reference)
        await last.discardAbandoned(receipts)
        #expect(try await last.widgetReference(mediaAssetID: context.item.id, encryption: alice) == receipt)
        let forgotten = EncryptedMediaUploadStore(directory: temporary)
        await forgotten.discardAbandoned(receipts)
        #expect(!FileManager.default.fileExists(atPath: first.url.deletingLastPathComponent().path))
    }

    @Test func anAuthenticatedLinkCannotBeUsedAfterLock() async throws {
        let stub = try MediaUploadStub()
        let sender = try stub.makeClient()
        let receiver = try stub.makeClient(as: stub.bob)
        let original = try EncryptedMediaTests.photo()
        let id = try await MediaUploader(client: sender).upload(
            original, as: .widgetPhoto(parentID: UUID(), coupleID: stub.coupleID, width: 20, height: 10),
            reserveOperation: .init(clientID: UUID(), clientSequence: 1),
            finalizeOperation: .init(clientID: UUID(), clientSequence: 2)
        )
        let link = try #require(try await receiver.authorizedMedia(for: id, use: .attachment(.init(.widgetPhoto))))
        let ciphertext = try #require(stub.uploadedBody)
        #expect(try link.open(ciphertext) == original)
        stub.bob.lock()
        #expect(throws: ContentProtectionError.locked) { try link.open(ciphertext) }
        stub.alice.lock()
        let count = stub.requestLabels.count
        await #expect(throws: ContentProtectionError.locked) {
            try await MediaUploader(client: sender).upload(
                original, as: .widgetPhoto(parentID: UUID(), coupleID: stub.coupleID, width: 20, height: 10),
                reserveOperation: .init(clientID: UUID(), clientSequence: 3),
                finalizeOperation: .init(clientID: UUID(), clientSequence: 4)
            )
        }
        #expect(stub.requestLabels.count == count)
    }

    @Test func leavingDuringAScreenshotUploadPreventsFinalizingItFromAnotherSession() async throws {
        let stub = try MediaUploadStub()
        let uploader = MediaUploader(client: try stub.makeClient())
        let original = try EncryptedMediaTests.photo()
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let screenshot = MediaUpload(
            parentKind: "problem_report", parentID: UUID(), purpose: "problem_report_screenshot", mediaType: "image",
            mimeType: "image/jpeg", fileExtension: "jpg", width: 20, height: 10
        )
        stub.beforeUpload = { [alice = stub.alice] in alice.lock() }
        await #expect(throws: ContentProtectionError.revoked) {
            try await uploader.uploadDisclosedScreenshot(
                original, as: screenshot, reserveOperation: reserve,
                finalizeOperation: SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
            )
        }
        #expect(stub.uploadedBody == original)
        #expect(stub.finalizations.isEmpty)
    }

    @Test func onlyExplicitProblemReportScreenshotsUseTheDisclosedUpload() async throws {
        let stub = try MediaUploadStub()
        let uploader = MediaUploader(client: try stub.makeClient())
        let original = try EncryptedMediaTests.photo()
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let finalize = SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
        let screenshot = MediaUpload(
            parentKind: "problem_report", parentID: UUID(), purpose: "problem_report_screenshot", mediaType: "image",
            mimeType: "image/jpeg", fileExtension: "jpg", width: 20, height: 10
        )
        await #expect(throws: ContentProtectionError.wrongContext) {
            try await uploader.upload(original, as: screenshot, reserveOperation: reserve, finalizeOperation: finalize)
        }
        await #expect(throws: ContentProtectionError.wrongContext) {
            try await uploader.uploadDisclosedScreenshot(
                original, as: .widgetPhoto(parentID: UUID(), coupleID: stub.coupleID, width: 20, height: 10),
                reserveOperation: reserve, finalizeOperation: finalize
            )
        }
        #expect(stub.requestLabels.isEmpty)
        stub.loseNextFinalReply()
        _ = try await uploader.uploadDisclosedScreenshot(
            original, as: screenshot, reserveOperation: reserve, finalizeOperation: finalize
        )
        #expect(stub.finalizations.count == 2)
        #expect(stub.finalizations.first == stub.finalizations.last)
        #expect(stub.requestLabels.filter { $0 == "upload" }.count == 1)
        #expect(stub.uploadedBody == original)
        #expect(stub.reserveArgs["p_support_disclosure"] as? Bool == true)
        #expect(stub.finalizeArgs["p_support_disclosure"] as? Bool == true)
        #expect(stub.finalizeArgs["p_encrypted_descriptor"] == nil)
    }
}
