import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct MediaUploadRotationTests {
    @Test func aQueuedFileFromAnotherInstallationInTheSamePeriodStopsWithoutReplacingTheBytes() async throws {
        let pair = EncryptionFixture.Pair()
        let original = pair.session(for: pair.alice)
        let service = PaeoniaEncryption.inMemory()
        service.install(original)
        let upload = MediaUpload.widgetDrawing(
            revisionID: UUID(), coupleID: pair.couple, pathContext: .widgetCanvas(UUID())
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let context = try upload.context(for: operation, encryption: service)
        let folder = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = EncryptedMediaUploadStore(directory: folder)
        let bytes = Data(repeating: 71, count: 1_024)
        let file = try await store.prepare(bytes, metadata: upload.metadata, context: context, encryption: service)
        let encrypted = try Data(contentsOf: file.url)
        let identity = EncryptionIdentity(
            userID: pair.alice.id, deviceID: UUID(), coupleID: pair.couple, partnerID: pair.bob.id, epochID: pair.epoch
        )
        let signing = P256.Signing.PrivateKey()
        var signers = original.signers
        signers[identity.deviceID] = VerifiedSigner(
            author: identity.userID, archive: original.archiveID, key: signing.publicKey
        )
        service.install(EncryptionSession(
            identity: identity, archiveID: original.archiveID, archiveKey: original.archiveKey, signingKey: signing,
            archives: original.archives, epochs: original.epochs, signers: signers
        ))
        let current = try upload.context(for: operation, encryption: service)
        #expect(throws: ContentProtectionError.revoked) { try current.needsFreshFile(file.reference, using: service) }
        await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            await #expect(throws: DeliveryUnconfirmed.self) {
                try await store.prepare(bytes, metadata: upload.metadata, context: current, encryption: service)
            }
        }
        #expect(try Data(contentsOf: file.url) == encrypted)
    }

    @Test(arguments: [false, true])
    func onlyAConfirmedRetryReplacesTheStagedFileAfterEitherPersonRotates(ownerRotated: Bool) async throws {
        let pair = EncryptionFixture.Pair()
        let old = pair.session(for: pair.alice)
        let current = rotated(pair, replaceOwner: ownerRotated)
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory.appending(path: "seals")))
        service.install(old)
        let upload = MediaUpload.widgetDrawing(
            revisionID: UUID(), coupleID: pair.couple, pathContext: .widgetCanvas(UUID())
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let context = try upload.context(for: operation, encryption: service)
        let bytes = Data(repeating: 71, count: 1_234_567)
        let folder = directory.appending(path: "uploads")
        let initial = EncryptedMediaUploadStore(directory: folder)
        let staged = try await initial.prepare(bytes, metadata: upload.metadata, context: context, encryption: service)
        let first = try Data(contentsOf: staged.url)
        await PaeoniaEncryption.$pendingIdentity.withValue(old.identity) { await initial.finalized(context.item) }

        service.install(current)
        let fresh = try upload.context(for: operation, encryption: service)
        let store = EncryptedMediaUploadStore(directory: folder)
        let next = try await replaceStagedFile(staged, data: bytes, previous: context, using: service) { data in
            try await store.prepare(data, metadata: upload.metadata, context: fresh, encryption: service)
        }
        let encrypted = try Data(contentsOf: next.url)
        #expect(fresh.item == context.item)
        #expect(encrypted != first)
        #expect(next.reference.sha256 != staged.reference.sha256)
        #expect(try service.inspect(next.reference.encryptedDescriptor).epoch == current.identity.epochID)
        #expect(try EncryptedMedia.open(encrypted, reference: next.reference, encryption: service) == bytes)
        let restart = EncryptedMediaUploadStore(directory: folder)
        let replay = try await restart.prepare(bytes, metadata: upload.metadata, context: fresh, encryption: service)
        #expect(try Data(contentsOf: replay.url) == encrypted)
        #expect(replay.reference == next.reference)
        let retired = PaeoniaEncryption.inMemory()
        retired.install(ownerRotated ? old : pair.session(for: pair.bob))
        #expect(throws: (any Error).self) {
            try EncryptedMedia.open(encrypted, reference: next.reference, encryption: retired)
        }
    }

    private func replaceStagedFile(
        _ staged: EncryptedMediaUploadStore.Prepared, data bytes: Data,
        previous original: MediaUploadContext, using service: PaeoniaEncryption,
        prepare: @Sendable (Data) async throws -> EncryptedMediaUploadStore.Prepared
    ) async throws -> EncryptedMediaUploadStore.Prepared {
        let previous = try #require(original.epochID)
        let first = try Data(contentsOf: staged.url)
        return try await PaeoniaEncryption.$pendingIdentity.withValue(service.requireIdentity()) {
            await #expect(throws: RotationRequired(previousEpoch: previous)) { try await prepare(bytes) }
            #expect(throws: RotationRequired(previousEpoch: previous)) { try original.validate(using: service) }
            await PaeoniaEncryption.$retryEpoch.withValue(UUID()) {
                await #expect(throws: ContentProtectionError.revoked) { try await prepare(bytes) }
            }
            return try await PaeoniaEncryption.$retryEpoch.withValue(previous) {
                var changed = bytes
                changed[1_100_000] ^= 1
                await #expect(throws: ContentProtectionError.conflictingRevision) { try await prepare(changed) }
                #expect(try Data(contentsOf: staged.url) == first)
                return try await prepare(bytes)
            }
        }
    }

    @Test func aLostPostKeepsTheLogicalIdsAndTheNewCiphertext() async throws {
        let pair = EncryptionFixture.Pair()
        let old = pair.session(for: pair.alice)
        let current = rotated(pair, replaceOwner: true)
        let directory = URL.temporaryDirectory.appending(path: UUID().encryptionID)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        service.install(old)
        let stub = try MediaUploadStub()
        let uploader = MediaUploader(client: try stub.makeClient(as: service))
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let finalize = SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
        let data = try EncryptedMediaTests.photo()
        var info = MediaUpload.memoryPhoto(parentID: UUID(), coupleID: pair.couple, width: 20, height: 10)
        info.accessibilityText = "synthetic drawing"
        let upload = info
        @Sendable func send() async throws -> UUID {
            try await uploader.upload(data, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        }
        stub.failsUploads = true
        await #expect(throws: (any Error).self) { try await send() }
        service.install(current)
        try await verifyRetry(stub, using: service, pair: pair, reserve: reserve, send: send)
        #expect(stub.finalizeArgs["p_client_operation_id"] as? String == finalize.id.uuidString)
        let currentContext = try upload.context(for: reserve, encryption: service)
        await EncryptedMediaUploadStore.shared.finalized(currentContext.item)
        let failure = PaeoniaConvexError.server(
            code: "42501", message: "media upload requires rotation from \(pair.epoch.encryptionID)"
        )
        try PaeoniaEncryption.$pendingIdentity.withValue(current.identity) {
            let error = try currentContext.reservationError(failure, using: service)
            #expect(error as? RotationRequired == RotationRequired(previousEpoch: pair.epoch))
        }
    }

    private func verifyRetry(
        _ stub: MediaUploadStub, using service: PaeoniaEncryption, pair: EncryptionFixture.Pair,
        reserve: SyncClientOperation, send: @Sendable () async throws -> UUID
    ) async throws {
        let before = try #require(stub.uploadedBody)
        let original = try #require(stub.reserveArgs["p_encrypted_reservation"] as? String)
        let description = try #require(stub.reserveArgs["p_accessibility_text"] as? String)
        let count = stub.requestLabels.count
        let current = try service.requireIdentity()
        try await PaeoniaEncryption.$pendingIdentity.withValue(current) {
            await #expect(throws: RotationRequired(previousEpoch: pair.epoch)) { try await send() }
            #expect(stub.requestLabels.count == count)
            await PaeoniaEncryption.$retryEpoch.withValue(pair.epoch) {
                await #expect(throws: (any Error).self) { try await send() }
            }
            let proof = try #require(stub.reserveArgs["p_encrypted_rotation"] as? String)
            let signature = try service.inspect(proof)
            #expect(signature.epoch == current.epochID)
            #expect(signature.binding.revision == "\(reserve.id.encryptionID):\(pair.epoch.encryptionID)")
            #expect(signature.binding.kind == "media_rotate_memory_photo")
            #expect(try service.open(proof, for: signature.binding, author: pair.alice.id) == Data([1]))
            let after = try #require(stub.uploadedBody)
            #expect(after != before)
            #expect(stub.reserveArgs["p_encrypted_reservation"] as? String != original)
            #expect(stub.reserveArgs["p_accessibility_text"] as? String != description)
            stub.failsUploads = false
            #expect(try await send() == reserve.id)
            #expect(stub.uploadedBody == after)
            #expect(stub.reserveArgs["p_encrypted_rotation"] == nil)
        }
    }

    @Test func aCrashBetweenFileRotationAndReserveKeepsBothRetryChecks() async throws {
        let pair = EncryptionFixture.Pair()
        let stub = try MediaUploadStub()
        let service = stub.alice
        service.install(pair.session(for: pair.alice))
        let uploader = MediaUploader(client: try stub.makeClient())
        let reserve = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let finalize = SyncClientOperation(clientID: reserve.clientID, clientSequence: 2)
        let data = try EncryptedMediaTests.photo()
        let upload = MediaUpload.memoryPhoto(parentID: UUID(), coupleID: pair.couple, width: 20, height: 10)
        @Sendable func send() async throws -> UUID {
            try await uploader.upload(data, as: upload, reserveOperation: reserve, finalizeOperation: finalize)
        }
        stub.failsUploads = true
        await #expect(throws: (any Error).self) { try await send() }
        let before = stub.requestLabels
        let next = rotated(pair, replaceOwner: false)
        service.install(next)
        let context = try upload.context(for: reserve, encryption: service)
        let second = try #require(next.identity.epochID)
        let store = EncryptedMediaUploadStore.shared
        try await PaeoniaEncryption.$pendingIdentity.withValue(next.identity) {
            _ = try await PaeoniaEncryption.$retryEpoch.withValue(pair.epoch) {
                try await store.prepare(data, metadata: upload.metadata, context: context, encryption: service)
            }
        }
        let current = rotated(pair, replaceOwner: false, previous: next)
        service.install(current)
        stub.failsUploads = false
        try await PaeoniaEncryption.$pendingIdentity.withValue(current.identity) {
            await #expect(throws: RotationRequired(previousEpoch: second)) { try await send() }
            await PaeoniaEncryption.$retryEpoch.withValue(second) {
                await #expect(throws: ContentProtectionError.revoked) { try await send() }
            }
            await #expect(throws: RotationRequired(previousEpoch: pair.epoch)) { try await send() }
            #expect(stub.requestLabels == before)
            let result = try await PaeoniaEncryption.$retryEpoch.withValue(pair.epoch) { try await send() }
            #expect(result == reserve.id)
        }
        await store.finalized(context.item)
    }

    private func rotated(
        _ pair: EncryptionFixture.Pair, replaceOwner: Bool, previous: EncryptionSession? = nil
    ) -> EncryptionSession {
        let old = previous ?? pair.session(for: pair.alice)
        let device = replaceOwner ? UUID() : pair.alice.device
        let epoch = UUID()
        let signing = replaceOwner ? P256.Signing.PrivateKey() : pair.alice.signing
        let archive = replaceOwner ? UUID() : pair.alice.archive
        let secret = replaceOwner ? SymmetricKey(size: .bits256) : pair.alice.key
        var archives = old.archives
        archives[archive] = secret
        var periods = old.epochs
        periods[epoch] = SymmetricKey(size: .bits256)
        var signers = old.signers
        signers[device] = VerifiedSigner(author: pair.alice.id, archive: archive, key: signing.publicKey)
        return EncryptionSession(
            identity: EncryptionIdentity(
                userID: pair.alice.id, deviceID: device, coupleID: pair.couple, partnerID: pair.bob.id, epochID: epoch
            ),
            archiveID: archive, archiveKey: secret, signingKey: signing,
            archives: archives, epochs: periods, signers: signers
        )
    }
}
