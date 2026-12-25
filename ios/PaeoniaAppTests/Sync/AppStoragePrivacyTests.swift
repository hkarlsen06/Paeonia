import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct AppStoragePrivacyTests {
    @Test func migratedPreferenceValuesAreSealedAndBoundToTheirOwner() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = UUID()
        let question = UUID()
        let first = "paeonia.firstDay.answerDrafts.\(owner.uuidString)"
        let otherOwner = UUID()
        let other = "paeonia.firstDay.answerDrafts.\(otherOwner.uuidString)"
        let memory = "paeonia.memories.draft.v2.\(owner.uuidString)"
        let code = "paeonia.pairing.pendingJoinInviteCode"
        let marker = "private-preferences-\(UUID().uuidString)"
        defaults.set([question.uuidString: marker], forKey: first)
        defaults.set(Data(marker.utf8), forKey: memory)
        defaults.set(marker, forKey: code)
        defaults.set("unchanged-setting", forKey: "unrelated")
        try AppPrivatePreferences.migrate(in: defaults)
        #expect(!String(describing: defaults.persistentDomain(forName: suite)).contains(marker))
        #expect(defaults.string(forKey: "unrelated") == "unchanged-setting")
        #expect(try defaults.privateData(forKey: memory) == Data(marker.utf8))
        #expect(defaults.privateString(forKey: code) == marker)
        let draft = UserDefaultsFirstDayAnswerDraftStore(defaults: defaults)
        #expect(draft.texts(for: owner)[question] == marker)
        let sealed = try #require(defaults.data(forKey: first))
        #expect(!sealed.contains(Data(marker.utf8)))
        defaults.set(sealed, forKey: other)
        #expect(throws: (any Error).self) { try defaults.privateData(forKey: other) }
        defaults.set(Data(marker.utf8), forKey: other)
        #expect(throws: (any Error).self) { try defaults.privateData(forKey: other) }
        defaults.set(sealed.dropLast(), forKey: other)
        #expect(throws: (any Error).self) { try defaults.privateData(forKey: other) }
        draft.setText("replacement", for: question, userID: otherOwner)
        draft.clearText(for: question, userID: otherOwner)
        #expect(defaults.data(forKey: other) == sealed.dropLast())
        #expect(draft.takeText(for: question, userID: owner) == marker)
        #expect(draft.texts(for: owner).isEmpty)
        #expect(defaults.object(forKey: first) == nil)
    }

    @Test func sessionDisplayDataStaysSealedAndLateCleanupRespectsTheNextOwner() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let owner = UUID()
        let marker = "PRIVATE-AUTH-DISPLAY-\(UUID().uuidString)"
        let session = AuthSession(
            id: owner.uuidString.lowercased(), provider: .apple, displayName: marker,
            timeZoneID: "Europe/Oslo", profileStatus: .complete, customProfilePhotoAssetID: UUID()
        )
        guard let writer = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadUnknown) }
        let cache = UserDefaultsAuthSessionCache(defaults: writer)
        await cache.save(session, accountID: "test-account")
        let bytes = try #require(defaults.data(forKey: "auth.cachedSession.v2"))
        #expect(!bytes.contains(Data(marker.utf8)))
        #expect(!bytes.contains(Data("Europe/Oslo".utf8)))
        await cache.clear(ownerUserID: UUID())
        #expect(await cache.load(accountID: "test-account") == session)
        #expect(await cache.load(accountID: "other") == nil)
        await cache.clear(ownerUserID: owner)
        #expect(defaults.data(forKey: "auth.cachedSession.v2") == nil)
    }

    @Test func oldAndRecreatedStoryFilesAreExcludedAndProtectedWithoutLosingTheSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appending(path: "StoriesCache")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let owner = UUID()
        let url = directory.appending(path: owner.uuidString.lowercased() + ".json")
        let marker = Data("old-private-story".utf8)
        try marker.write(to: url)
        AppStoragePrivacy.prepareFiles(in: root)
        try checkStoryProtection(directory, url)
        #expect(try Data(contentsOf: url) == marker)
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        await cache.clearAll()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        var snapshot = StoriesSnapshot()
        snapshot.takenBackPostIDs = [UUID()]
        await cache.save(snapshot, ownerUserID: owner)
        try checkStoryProtection(directory, url)
        let reopened = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        #expect(await reopened.snapshot(ownerUserID: owner) == snapshot)
        #expect(await reopened.snapshot(ownerUserID: UUID()) == StoriesSnapshot())
        await reopened.clearAll()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    private func checkStoryProtection(_ directory: URL, _ file: URL) throws {
        #expect(AppStoragePrivacy.completeWriteOptions == [.atomic, .completeFileProtection])
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        try checkCompleteProtection(file)
    }

    private func checkCompleteProtection(_ url: URL) throws {
        #expect(AppStoragePrivacy.completeAttributes[.protectionKey] == .complete)
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        // The simulator can check the requested policy and on-disk backup flag,
        // but only a physical device can attest the applied Data Protection class.
        #if os(iOS) && !targetEnvironment(simulator)
        let properties = try url.resourceValues(forKeys: [.fileProtectionKey])
        #expect(properties.fileProtection == .complete)
        #endif
    }

    @Test func leftoverPlaybackCopiesAreRemovedWithoutDisturbingPendingOrUnrelatedFiles() throws {
        let temporary = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        let original = temporary.appending(path: UUID().uuidString + ".mp4")
        let unrelated = temporary.appending(path: "view-once-other.mov")
        let legacy = temporary.appending(path: "view-once-\(UUID().uuidString).mov")
        let marker = Data("private-playback".utf8)
        for url in [original, unrelated, legacy] { try marker.write(to: url) }
        let copy = try PrivateMediaWorkspace.viewOnceCopy(of: original, in: temporary)
        let directory = try PrivateMediaWorkspace.directory(in: temporary)
        let clip = directory.appending(path: UUID().uuidString + ".mp4")
        try marker.write(to: clip)
        #expect(try Data(contentsOf: copy) == marker)
        try checkCompleteProtection(directory)
        try checkCompleteProtection(copy)
        try PrivateMediaWorkspace.purge(in: temporary)
        try PrivateMediaWorkspace.purge(in: temporary)
        for url in [copy, clip, legacy] { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        for url in [original, unrelated] { #expect(try Data(contentsOf: url) == marker) }
    }

    @Test func siriAccessRequiresTheActiveEnrolledCouple() {
        let owner = UUID(), partner = UUID(), couple = UUID()
        let granted = SiriAccess.allowed(
            SiriCouple(ownerUserID: owner, coupleID: couple, partnerUserID: partner, partnerName: "private")
        )
        let active = EncryptionIdentity(
            userID: owner, deviceID: UUID(), coupleID: couple, partnerID: partner, epochID: UUID()
        )
        #expect(granted.authorized(for: active) == granted)
        #expect(granted.authorized(for: nil) == .noAccess)
        for (user, pair, other, epoch) in [
            (UUID(), couple, partner, active.epochID),
            (owner, UUID(), partner, active.epochID),
            (owner, couple, UUID(), active.epochID),
            (owner, couple, partner, nil),
        ] {
            let different = EncryptionIdentity(
                userID: user, deviceID: UUID(), coupleID: pair, partnerID: other, epochID: epoch
            )
            #expect(granted.authorized(for: different) == .noAccess)
        }
        #expect(SiriAccess.signedOut.authorized(for: active) == .signedOut)
    }
}
