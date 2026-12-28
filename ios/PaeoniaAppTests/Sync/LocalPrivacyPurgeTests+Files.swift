import Foundation
import PencilKit
import Testing
import UIKit
@testable import PaeoniaApp

extension LocalPrivacyPurgeTests {
    enum BlockedFolder: String, CaseIterable, Sendable {
        case daily, drawings, downloads, snapshots

        var scope: LocalPrivacyPurgeScope {
            switch self {
            case .daily, .drawings: .departingUser
            case .downloads, .snapshots: .relationshipAccessHidden
            }
        }
    }

    @Test(.serialized, arguments: BlockedFolder.allCases)
    func failedDraftDeletionKeepsThePurgeQueuedUntilTheFilesAreGone(_ folder: BlockedFolder) async throws {
        let files = FileManager.default
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let drawingFolder = root.appending(path: "drawings")
        let hidden = folder.scope == .relationshipAccessHidden
        let blocked = (hidden ? drawingFolder : root).appending(path: folder.rawValue)
        defer {
            try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
            try? files.removeItem(at: root)
        }
        let daily = FileDailyAnswerMediaDraftStore(directoryURL: root.appending(path: "daily"))
        let drawings = FileGameDrawingStore(directoryURL: drawingFolder)
        let owner = UUID(), instance = UUID(), bytes = Data([1, 2])
        try daily.writeStagedMedia(bytes, instanceID: instance)
        drawings.saveDraft(bytes, ownerUserID: owner, roundID: instance)
        try files.createDirectory(at: blocked, withIntermediateDirectories: true)
        let marker = blocked.appending(path: "private")
        try bytes.write(to: marker)
        try files.setAttributes([.posixPermissions: 0o500], ofItemAtPath: blocked.path)
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: root.appending(path: "memory"),
            dailyDrafts: daily, drawings: drawings
        )
        #expect(await fixture.purger.purge(ownerUserID: owner, scope: folder.scope) == .recordsPendingRetry)
        try #require(files.fileExists(atPath: marker.path))
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: blocked.path)
        #expect(await fixture.purger.retryPendingPurges() == .completed)
        #expect(!files.fileExists(atPath: blocked.path))
        #expect(daily.stagedMediaData(instanceID: instance) == (hidden ? bytes : nil))
        #expect(drawings.draft(ownerUserID: owner, roundID: instance) == (hidden ? bytes : nil))
    }

    @Test(arguments: everyPurgeScope)
    func onlyATemporaryHideKeepsThePartnersContact(scope: LocalPrivacyPurgeScope) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await confirmation(expectedCount: scope == .relationshipAccessHidden ? 0 : 1) { forgotten in
            let fixture = try LivePurgeFixture(
                widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: folder,
                forgetPartnerContact: { forgotten() })
            #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: scope) == .completed)
        }
    }

    @Test(arguments: everyPurgeScope)
    func everyPurgeForgetsThePartnersNameInNotifications(scope: LocalPrivacyPurgeScope) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "partner-name")
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let names = PartnerNameNotifications(file: file, defaults: defaults)
        names.follow("Robin")
        #expect(NotificationPartnerName.read(from: file) == nil)
        names.remember(true)
        try #require(NotificationPartnerName.read(from: file) == "Robin")
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: folder.appending(path: "media"),
            partnerNameNotifications: names)
        #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: scope) == .completed)
        // A setting read that finishes after the purge writes nothing back.
        names.remember(true)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test @MainActor func signingOutForgetsTheHiddenLaunchAvatar() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: folder)
        let couple = UUID()
        let visibility = PresenceAvatarVisibility()
        visibility.setHidden(true, for: couple)
        try #require(visibility.isHidden(for: couple))
        #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: .departingUser) == .completed)
        #expect(!visibility.isHidden(for: couple))
    }

    @Test(arguments: everyPurgeScope)
    func everyPurgeRemovesCachedMemoryPhotos(scope: LocalPrivacyPurgeScope) async throws {
        let memoryMediaURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalPrivacyPurgeTests-\(UUID().uuidString)", isDirectory: true)
        let diskCache = MemoryMediaImageDiskCache(directoryURL: memoryMediaURL)
        let encryption = try EncryptionFixture.makePair().alice
        let photoID = try #require(MediaReadContext(.memory).cacheKey(for: UUID(), encryption: encryption))
        await diskCache.store(Data([0xFF, 0xD8, 0xFF]), for: photoID, encryption: encryption)
        let photoURL = diskCache.fileURL(for: photoID)
        try #require(FileManager.default.fileExists(atPath: photoURL.path))
        let widgets = WidgetCanvasTestEnvironment()
        let fixture = try LivePurgeFixture(widgetCanvas: widgets.makeService(), memoryMediaURL: memoryMediaURL)

        #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: scope) == .completed)

        #expect(!FileManager.default.fileExists(atPath: photoURL.path))
    }

    /// The phone can lock while the server says the subscription ended, and the story file can't be read then.
    @Test(arguments: everyPurgeScope)
    func onlyThePaywallKeepsWhichStoriesWereTakenBack(scope: LocalPrivacyPurgeScope) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (owner, storyID, directory) = (UUID(), UUID(), folder.appending(path: "stories"))
        await FileStoriesCache(directoryURL: directory, mediaCache: nil).save(StoriesSnapshot(
            notes: [StoryNote(userID: UUID(), text: "from the partner", createdAt: .now)], takenBackPostIDs: [storyID]
        ), ownerUserID: owner)
        let file = directory.appending(path: owner.uuidString.lowercased() + ".json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let stories = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: folder.appending(path: "media"),
            stories: stories)

        let result = await fixture.purger.purge(ownerUserID: owner, scope: scope)

        guard scope == .relationshipAccessHidden else {
            #expect(result == .completed)
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            return
        }
        #expect(result == .recordsPendingRetry)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(await fixture.purger.retryPendingPurges() == .completed)
        #expect(await stories.snapshot(ownerUserID: owner) == StoriesSnapshot(takenBackPostIDs: [storyID]))
    }

    @Test(arguments: everyPurgeScope)
    func everyPurgeRemovesWhatSearchKeeps(scope: LocalPrivacyPurgeScope) async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = HistoryArchive(directoryURL: folder.appending(path: "archive"))
        let owner = HistoryArchive.Owner(userID: UUID(), coupleID: UUID())
        let before = await archive.purgeCount()
        await archive.save([UUID(): PhotoContents(text: "Pizzeria")], of: owner, unlessPurgedSince: before)
        try #require(await archive.photos(of: owner).count == 1)
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(), memoryMediaURL: folder.appending(path: "media"),
            historyArchive: archive)
        #expect(await fixture.purger.purge(ownerUserID: owner.userID, scope: scope) == .completed)
        #expect(!FileManager.default.fileExists(atPath: archive.directoryURL.path))
    }

    @Test(arguments: everyPurgeScope)
    func everyPurgeRemovesWhatTheLockScreenAndHomeScreenWidgetsShow(
        scope: LocalPrivacyPurgeScope
    ) async throws {
        let widgets = WidgetCanvasTestEnvironment()
        let widgetCanvas = widgets.makeService()
        try await widgetCanvas.saveDrawing(
            makeNonEmptyDrawing().dataRepresentation(),
            canvasSize: CGSize(width: 300, height: 300),
            authorName: "Hjalmar",
            createdAt: Date()
        )
        // The Lock Screen widgets and the Home Screen widgets other than the drawing read this file.
        let lockScreenURL = widgets.url(relativePath: LockScreenCache.relativePath)
        try Data(#"{"snapshot":"names, dates and countdown titles"}"#.utf8).write(to: lockScreenURL)
        try #require(FileManager.default.fileExists(atPath: widgets.payloadURL.path))
        try #require(!widgets.previewFiles.isEmpty)
        let fixture = try LivePurgeFixture(
            widgetCanvas: widgetCanvas,
            memoryMediaURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalPrivacyPurgeTests-\(UUID().uuidString)", isDirectory: true)
        )
        let reloadsBeforePurge = widgets.reloader.reloadCount

        #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: scope) == .completed)

        #expect(!FileManager.default.fileExists(atPath: lockScreenURL.path))
        #expect(!FileManager.default.fileExists(atPath: widgets.payloadURL.path))
        #expect(widgets.previewFiles.isEmpty)
        // Widgets keep showing their last timeline until they reload.
        #expect(widgets.reloader.reloadCount > reloadsBeforePurge)
    }

    // The cases share the system web cache, so they run one at a time.
    @Test(.serialized, arguments: everyPurgeScope)
    func everyPurgeRemovesPrivateResponsesFromTheSystemWebCache(scope: LocalPrivacyPurgeScope) async throws {
        let marker = "memory-note-\(UUID().uuidString)"
        let url = try #require(URL(string: "https://privacy-purge.invalid/api/mutation/\(marker)"))
        let response = try #require(HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json", "Cache-Control": "max-age=3600"]
        ))
        URLCache.shared.storeCachedResponse(
            CachedURLResponse(response: response, data: Data(#"{"note":"\#(marker)"}"#.utf8)),
            for: URLRequest(url: url)
        )
        try #require(await waitUntil { Self.cachesDirectoryContains(marker) })
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalPrivacyPurgeTests-\(UUID().uuidString)", isDirectory: true),
            webCache: .shared
        )

        #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: scope) == .completed)

        #expect(await waitUntil { !Self.cachesDirectoryContains(marker) })
    }

    private static func cachesDirectoryContains(_ marker: String) -> Bool {
        let needle = Data(marker.utf8)
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let files = FileManager.default.enumerator(at: caches, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.contains(needle) {
                return true
            }
        }
        return false
    }

    @Test func signOutPurgeForgetsTheSavedConvexToken() async throws {
        let payload = Data(#"{"exp":\#(Int(Date().timeIntervalSince1970) + 900)}"#.utf8)
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        ConvexTokenStore.save("header.\(payload).signature", sessionID: "sess_leaving")
        try #require(ConvexTokenStore.token(sessionID: "sess_leaving", minimumLifetime: 60) != nil)
        let fixture = try LivePurgeFixture(
            widgetCanvas: WidgetCanvasTestEnvironment().makeService(),
            memoryMediaURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalPrivacyPurgeTests-\(UUID().uuidString)", isDirectory: true)
        )

        #expect(await fixture.purger.purge(ownerUserID: UUID(), scope: .departingUser) == .completed)

        #expect(ConvexTokenStore.token(sessionID: "sess_leaving", minimumLifetime: 60) == nil)
    }

    @Test(arguments: everyPurgeScope)
    func guessMySpotOwnedDraftSurvivesOnlyATemporaryAccessHide(scope: LocalPrivacyPurgeScope) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let photos = FileGuessMySpotPhotoStore(directoryURL: directory.appendingPathComponent("photos"))
        let owner = UUID(), couple = UUID(), round = UUID()
        let ticket = photos.draftTicket(ownerUserID: owner)
        let draft = GuessMySpotStoredDraft(
            roundID: round,
            photo: GuessMySpotPreparedPhoto(jpeg: Data("private photo".utf8), width: 4, height: 3,
                                            spot: nil, takenOn: nil),
            spot: nil, place: nil, refusedRoundID: nil, accessibilityText: "A snowy mountain."
        )
        try #require(try photos.saveDraft(draft, ownerUserID: owner, coupleID: couple, ticket: ticket))
        let widgets = WidgetCanvasTestEnvironment()
        let fixture = try LivePurgeFixture(widgetCanvas: widgets.makeService(),
                                           memoryMediaURL: directory.appendingPathComponent("memory"),
                                           guessMySpotPhotos: photos)
        #expect(await fixture.purger.purge(ownerUserID: owner, scope: scope) == .completed)
        #expect((try? photos.saveDraft(draft, ownerUserID: owner, coupleID: couple, ticket: ticket)) != true)
        if scope == .relationshipAccessHidden {
            #expect(try photos.draft(ownerUserID: owner, coupleID: couple) == draft)
            #expect(photos.photo(ownerUserID: owner, roundID: round) == draft.photo.jpeg)
            #expect(try photos.saveDraft(draft, ownerUserID: owner, coupleID: couple,
                                         ticket: photos.draftTicket(ownerUserID: owner)))
        } else {
            #expect(try photos.draft(ownerUserID: owner, coupleID: couple) == nil)
            #expect(photos.photo(ownerUserID: owner, roundID: round) == nil)
        }
    }
}
