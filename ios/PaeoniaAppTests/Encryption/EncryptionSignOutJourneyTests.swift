// The purge below also runs the app's own shared caches, as at sign-out. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Bob's phone holds Alice's approved note and photo, keeps reading the notes feed and is
/// sending a photo when Bob signs out. Everything goes, nothing late brings it back, the
/// next person on the phone gets none of it, and Bob gets it back only through his keys.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct EncryptionSignOutJourneyTests {
    private struct Note {
        let binding: ContentBinding
        let sealed: String
        let page: Data
    }

    // One journey: each step reads the state the previous one left on the phone.
    // swiftlint:disable:next function_body_length
    @Test func signOutPurgesApprovedContentAndOnlyTheSameKeysRecoverIt() async throws {
        let root = URL.temporaryDirectory.appending(path: "EncryptionSignOutJourney-\(UUID().uuidString)")
        let suite = "EncryptionSignOutJourneyTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let widgets = WidgetCanvasTestEnvironment()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: widgets.containerURL.deletingLastPathComponent())
            defaults.removePersistentDomain(forName: suite)
        }

        // Two approved devices: each verified the other's code through the real coordinator.
        let pair = try await RestorePair()
        let (aliceKeys, bobKeys) = try await pair.confirm()
        let aliceID = aliceKeys.identity.userID, bobID = bobKeys.identity.userID
        let couple = try #require(bobKeys.identity.coupleID)
        let member = OfflineMembership(owner: bobID, couple: couple, partner: aliceID)
        let alice = PaeoniaEncryption.inMemory()
        alice.install(aliceKeys)

        let sealedOperations = root.appending(path: "SealedOperations")
        let phone = PaeoniaEncryption(retries: ContentRetryStore(directory: sealedOperations))
        let approvals = OfflineApprovalStore(in: root)
        let approvalFile = root.appending(path: "EncryptionIdentity/offline-approval")
        let access = EncryptionAccess(encryption: phone, approvals: approvals, coordinator: Self.coordinator(pair.bob))
        await access.open(user: bobID) { member }
        try #require(access.canOpen(user: bobID, couple: couple))
        #expect(FileManager.default.fileExists(atPath: approvalFile.path))

        // Alice shares a story photo, and Bob's phone shows and caches it.
        let stub = try MediaUploadStub(alice: alice, bob: phone)
        let photo = try EncryptedMediaTests.photo()
        let storyID = UUID()
        let shared = try await LiveMemoryMediaUploadService(client: stub.makeClient(), isSignedIn: { true })
            .uploadMedia(
                MemoryUploadMedia(
                    data: photo, purpose: .story, mimeType: "image/jpeg", fileExtension: "jpg",
                    width: 20, height: 10, durationMs: nil, mediaAssetID: UUID()
                ),
                memoryMediaID: storyID, coupleID: couple,
                reserveOperation: .init(clientID: UUID(), clientSequence: 1),
                finalizeOperation: .init(clientID: UUID(), clientSequence: 2)
            )
        let sealedPhoto = try #require(stub.uploadedBody)
        let photoReference = try stub.reference()
        let photoContext = MediaReadContext(.story, parentID: storyID, authorID: aliceID)
        let photoCache = root.appending(path: "MemoryMedia")
        let photos = MemoryMediaImageService(
            client: try stub.makeClient(as: phone), directoryURL: photoCache,
            fetchFile: Self.serve(sealedPhoto, from: root)
        )
        #expect(await photos.imageData(for: shared.mediaAssetID, context: photoContext) == photo)
        #expect(!Self.files(in: photoCache).isEmpty)

        // The phone's real sign-out path: the root, sync, live feeds and privacy purge.
        let storiesDirectory = root.appending(path: "StoriesCache")
        let stories = FileStoriesCache(directoryURL: storiesDirectory, mediaCache: photos)
        let transport = NotePageTransport()
        let feeds = LiveSyncCoordinator(
            feeds: [StoriesLiveFeed(cache: stories)], live: LiveQueryService(transport: transport, encryption: phone)
        )
        let uploadsDirectory = root.appending(path: "EncryptedMediaUploads")
        let uploads = EncryptedMediaUploadStore(directory: uploadsDirectory)
        let ledger = UserDefaultsLocalPrivacyPurgeRetryStore(defaults: defaults)
        let records = try PaeoniaLocalStore(inMemory: true)
        let purger = LocalPrivacyPurgeService(
            recordStore: SwiftDataLocalPrivacyRecordStore(container: records.container),
            privateContentPurger: LiveLocalPrivateContentPurger(
                widgetSync: NoOpWidgetCanvasSync(),
                widgetCanvas: widgets.makeService(sharedDefaults: defaults),
                partnerAvatar: nil,
                dailyAnswerMediaCache: nil,
                memoryMediaCache: photos,
                videoFileCache: nil,
                profilePhotoCache: nil,
                storiesCache: stories,
                temporaryDirectory: root,
                encryption: phone,
                offlineApprovals: approvals,
                mediaUploads: uploads
            ),
            entityIndex: FakeSpotlightIndex(),
            retryStore: ledger,
            automaticallyRetry: false
        )
        let sync = PaeoniaSyncService(
            streams: [RecordingSyncStream(streamKey: .relationship)],
            stateStore: InMemorySyncStateRepository(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository(),
            localPrivacyPurger: purger,
            liveSync: feeds
        )
        let owners = InMemoryRootDeviceOwnerStore()
        let bob = AuthSession.test(id: bobID.uuidString, profileStatus: .complete)
        let model = Self.root(
            sync: sync, feeds: feeds, owners: owners,
            auth: FlowAuthService(restoredSession: bob, signInSession: bob),
            access: .pairedForFlowTest(ownerUserID: bobID, coupleID: couple)
        )
        await model.start()
        try #require(model.state == .paired)

        let note = try Self.note("Walk at sunset", by: alice, couple: couple)
        try #require(await waitUntil { transport.count >= 1 })
        transport.send(note.page)
        try #require(await waitUntil {
            await stories.snapshot(ownerUserID: bobID).notes.first?.text == "Walk at sunset"
        })
        #expect(!Self.files(in: storiesDirectory).isEmpty)

        // Bob's own photo is sealed, staged and on its way when he signs out.
        let (posting, posted) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        stub.beforeUpload = {
            posted.yield()
            release.wait()
        }
        let client = try stub.makeClient(as: phone)
        let upload = Task {
            try await MediaUploader(client: client, store: uploads).upload(
                photo, as: .memoryPhoto(parentID: UUID(), coupleID: couple, width: 20, height: 10),
                reserveOperation: .init(clientID: UUID(), clientSequence: 3),
                finalizeOperation: .init(clientID: UUID(), clientSequence: 4)
            )
        }
        var waiting = posting.makeAsyncIterator()
        _ = await waiting.next()
        stub.beforeUpload = nil
        #expect(Self.files(in: uploadsDirectory).contains { $0.lastPathComponent == "ciphertext" })
        #expect(!Self.files(in: sealedOperations).isEmpty)

        await model.signOut()

        #expect(model.state == .unauthenticated)
        #expect(model.notice == nil)
        #expect(owners.ownerUserID == nil)
        #expect(try await ledger.pendingRequests().isEmpty)
        #expect(throws: ContentProtectionError.locked) { try phone.requireIdentity() }
        #expect(!FileManager.default.fileExists(atPath: approvalFile.path))
        #expect(!FileManager.default.fileExists(atPath: sealedOperations.path))
        #expect(!FileManager.default.fileExists(atPath: uploadsDirectory.path))
        #expect(Self.files(in: photoCache).isEmpty)
        #expect(Self.files(in: storiesDirectory).isEmpty)

        // The upload's answer and a new note page both arrive after the purge.
        release.signal()
        await #expect(throws: (any Error).self) { try await upload.value }
        transport.send(try Self.note("Late reply", by: alice, couple: couple).page)
        try await Task.sleep(for: .milliseconds(200))
        #expect(stub.requestLabels.filter { $0 == "mutation media:finalize_media_upload" }.count == 1)
        #expect(!FileManager.default.fileExists(atPath: uploadsDirectory.path))
        #expect(!FileManager.default.fileExists(atPath: sealedOperations.path))
        #expect(await stories.snapshot(ownerUserID: bobID) == StoriesSnapshot())
        #expect(Self.files(in: storiesDirectory).isEmpty)
        #expect(Self.files(in: photoCache).isEmpty)

        // Someone unrelated signs in next on the same phone, with keys of their own.
        let carolID = UUID()
        let carol = Self.root(
            sync: sync, feeds: feeds, owners: owners,
            auth: FlowAuthService(signInSession: .test(id: carolID.uuidString, profileStatus: .complete)),
            access: .unpairedForFlowTest
        )
        await carol.start()
        #expect(await carol.signInWithEmailCode("000000") == nil)
        try #require(carol.currentSession?.id == carolID.uuidString)
        let carolKeys = try #require(try await EncryptionCoordinator(
            vault: EncryptionVault(user: carolID, storage: LifecycleStore()), remote: LifecycleDirectory(user: carolID)
        ).resolve(.create).session)
        phone.install(carolKeys)
        #expect(await stories.snapshot(ownerUserID: carolID) == StoriesSnapshot())
        #expect(await stories.snapshot(ownerUserID: bobID) == StoriesSnapshot())
        #expect(throws: (any Error).self) { try phone.openText(note.sealed, for: note.binding) }
        #expect(throws: (any Error).self) {
            try EncryptedMedia.open(sealedPhoto, reference: photoReference, encryption: phone)
        }
        // Even handed the sealed bytes, her phone cannot open or keep Alice's photo.
        #expect(await photos.imageData(for: shared.mediaAssetID, context: photoContext) == nil)
        #expect(Self.files(in: photoCache).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: uploadsDirectory.path))
        await carol.signOut()
        #expect(throws: ContentProtectionError.locked) { try phone.requireIdentity() }

        // Bob signs in again. His kept keys open nothing until the directory approves them.
        let enrollment = await pair.server.attempts
        #expect(await model.signInWithEmailCode("000000") == nil)
        try #require(model.state == .paired)
        #expect(throws: ContentProtectionError.locked) { try phone.requireIdentity() }
        #expect(throws: ContentProtectionError.locked) { try phone.openText(note.sealed, for: note.binding) }
        #expect(await stories.snapshot(ownerUserID: bobID) == StoriesSnapshot())
        let back = EncryptionAccess(encryption: phone, approvals: approvals, coordinator: Self.coordinator(pair.bob))
        await back.open(user: bobID) { member }
        #expect(back.canOpen(user: bobID, couple: couple))
        #expect(try phone.requireIdentity() == bobKeys.identity)
        #expect(await pair.server.attempts == enrollment)
        #expect(try phone.openText(note.sealed, for: note.binding) == "Walk at sunset")
        #expect(try EncryptedMedia.open(sealedPhoto, reference: photoReference, encryption: phone) == photo)

        await model.signOut()
    }

    private static func coordinator(_ device: RestorePhone) -> EncryptionCoordinator {
        EncryptionCoordinator(
            vault: EncryptionVault(user: device.user, storage: device.storage), remote: device, endOtherSignIns: {}
        )
    }

    private static func root(
        sync: PaeoniaSyncService, feeds: LiveSyncCoordinator, owners: InMemoryRootDeviceOwnerStore,
        auth: FlowAuthService, access: AccessRouteResolution
    ) -> RootViewModel {
        RootViewModel(
            syncService: sync,
            authService: auth,
            accessRouteService: ScriptedAccessRouteService([access]),
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            inviteStore: TestPairingInviteStore(),
            pairingCelebrationStore: TestPairingCelebrationStore(),
            systemSideEffects: NoOpRootSystemSideEffects(),
            liveSync: feeds,
            deviceOwnerStore: owners,
            authProviderSessionIsActive: { true }
        )
    }

    /// A `stories:get_stories` page with `author`'s note, sealed the way the app sets one.
    private static func note(_ text: String, by author: PaeoniaEncryption, couple: UUID) throws -> Note {
        let user = try author.requireIdentity().userID.encryptionID
        let revision = UUID().encryptionID
        let binding = ContentBinding("note", object: user, revision: revision)
        let sealed = try author.sealText(text, for: binding)
        let row: [String: Any] = [
            "user_id": user, "created_at": "2026-12-14T00:00:00.000Z", "text_revision": revision, "text": sealed
        ]
        let page = try JSONSerialization.data(withJSONObject: [
            "couple_id": couple.encryptionID, "stories": [], "notes": [row]
        ])
        return Note(binding: binding, sealed: sealed, page: page)
    }

    /// The signed download returns these sealed bytes, as the object store would.
    private static func serve(_ bytes: Data, from root: URL) -> EncryptedMediaDownload.FetchFile {
        { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            let file = root.appending(path: "download-\(UUID().uuidString)")
            try bytes.write(to: file)
            return (file, response)
        }
    }

    private static func files(in directory: URL) -> [URL] {
        let found = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        return (found?.allObjects as? [URL] ?? []).filter {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }
}

/// Hands each `stories:get_stories` subscription the pages a test builds.
private final class NotePageTransport: LiveQueryTransport, @unchecked Sendable {
    private let continuations = LockedBox<[AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation]>([])

    var count: Int {
        continuations.value.count
    }

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream { continuation in
            self.continuations.mutate { $0.append(continuation) }
        }
    }

    /// Sends to the newest subscription, like the server pushes to the live one.
    func send(_ data: Data) {
        continuations.value.last?.yield(.value(data))
    }
}
#endif
