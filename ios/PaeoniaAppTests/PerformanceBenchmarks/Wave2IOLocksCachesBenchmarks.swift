import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

@Suite("PerfBench Wave 2: Keychain, Disk I/O & Caches")
struct Wave2IOLocksCachesBenchmarks {
    /// B2.1: `HomeWidgetPreviewLoader.load()` repeated reads on `@MainActor` (hits uncached
    /// Keychain IPC + symlink resolution + file read + AES-GCM + PNG decode every time).
    @Test @MainActor func b2_1_homeWidgetPreviewLoad() throws {
        let container = PerfBench.tempDirectory("WidgetPreview")
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let previewsDir = container.appendingPathComponent("Widget/previews", isDirectory: true)
        try FileManager.default.createDirectory(at: previewsDir, withIntermediateDirectories: true)

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 240))
        let png = renderer.pngData { ctx in
            UIColor.systemPink.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 240))
        }
        let previewURL = previewsDir.appendingPathComponent("systemSmall.png")
        try WidgetProjection.write(png, to: previewURL, in: container)

        let payload = WidgetSharePayload(
            revisionID: "rev-1",
            localPublicationID: nil,
            authorName: "Alex",
            createdAt: Date(timeIntervalSince1970: 1_750_000_000),
            renderedAt: Date(timeIntervalSince1970: 1_750_000_000),
            privacyMode: .normal,
            isRedacted: false,
            contentHash: "hash-abc",
            previews: ["systemSmall": "Widget/previews/systemSmall.png"],
            canvasSide: 360
        )
        let payloadData = try WidgetSharePayload.encoder().encode(payload)
        let payloadURL = container.appendingPathComponent("Widget/current.json")
        try WidgetProjection.write(payloadData, to: payloadURL, in: container)

        let suiteName = "perf.bench.widget.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

        let loader = HomeWidgetPreviewLoader(
            containerURL: container,
            payloadPath: "Widget/current.json",
            defaults: defaults
        )

        PerfBench.measureSync("B2.1_HomeWidgetPreview_10Loads", warmup: 1, iterations: 5) {
            for _ in 0..<10 {
                let content = loader.load()
                #expect(content.image != nil)
            }
        }
    }

    /// B2.2: `AppStoragePrivacy.prepareFiles(in:)` cold-launch sweep over 28 dirs + 40 StoriesCache files.
    @Test @MainActor func b2_2_appStoragePrivacyPrepareFiles() throws {
        let support = PerfBench.tempDirectory("AppStoragePrivacy")
        defer { try? FileManager.default.removeItem(at: support) }

        let folders = [
            "BoardGamesCache", "ChatAttachmentDrafts", "ChatVoiceDrafts", "ConsensioCache",
            "CoupleDatesCache", "DailyAnswerMediaDrafts", "DailyChallengeSnapshotCache",
            "ExquisiteCorpseCache", "FavoritesCache", "GameDrawings", "GamesCache", "GuessMySpotCache",
            "GuessMySpotPhotos", "HeartsCache", "LookBackCache", "MailCache", "MemoryDrafts",
            "MindMeldCache", "OutgoingMedia", "PiccanteCache", "ReactionsCache", "RecapCache",
            "StoriesCache", "StoryChainCache", "ThreadChatCache", "TopicsCache", "VisitsCache",
            "WidgetDrawingDrafts",
        ]
        for folder in folders {
            try FileManager.default.createDirectory(
                at: support.appendingPathComponent(folder, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
        let storiesDir = support.appendingPathComponent("StoriesCache", isDirectory: true)
        for i in 0..<40 {
            try Data("{\"id\":\(i)}".utf8).write(to: storiesDir.appendingPathComponent("story-\(i).json"))
        }

        PerfBench.measureSync("B2.2_AppStoragePrivacy_PrepareFiles", warmup: 1, iterations: 9) {
            AppStoragePrivacy.prepareFiles(in: support)
        }
    }

    /// B2.3: Repeated reads on `FileFavoritesCache`, `FileVisitsCache`, `FileCoupleDatesCache`
    /// simulating `.pendingOperations` broadcast storms (no in-memory cache).
    @Test func b2_3_uncachedFileStoreReads() async throws {
        let owner = PerfBench.deterministicUUID(70_000)
        let dir = PerfBench.tempDirectory("FileCaches")
        defer { try? FileManager.default.removeItem(at: dir) }

        let favCache = FileFavoritesCache(directoryURL: dir.appendingPathComponent("favs", isDirectory: true))
        let favs = (0..<150).map { i in
            FavoriteRef(
                target: .question(PerfBench.deterministicUUID(71_000 + i)),
                createdAt: Date(timeIntervalSince1970: Double(1_750_000_000 + i * 60))
            )
        }
        await favCache.save(favs, ownerUserID: owner)

        let visitsCache = FileVisitsCache(directoryURL: dir.appendingPathComponent("visits", isDirectory: true))
        let visits = (0..<30).map { i in
            Visit(
                id: PerfBench.deterministicUUID(72_000 + i),
                startDate: "2026-07-\(String(format: "%02d", (i % 28) + 1))",
                endDate: "2026-07-\(String(format: "%02d", (i % 28) + 1))"
            )
        }
        await visitsCache.save(CoupleVisits(visits: visits, items: []), ownerUserID: owner)

        let datesCache = FileCoupleDatesCache(directoryURL: dir.appendingPathComponent("dates", isDirectory: true))
        let countdowns = (0..<40).map { i in
            CustomCountdown(
                id: PerfBench.deterministicUUID(73_000 + i),
                title: "Milestone \(i)",
                targetDate: "2026-08-\(String(format: "%02d", (i % 28) + 1))"
            )
        }
        await datesCache.save(CoupleDates(countdowns: countdowns, birthdays: [:]), ownerUserID: owner)

        await PerfBench.measureMainActorAsync("B2.3a_FileFavoritesCache_20Reads_150Items", warmup: 2, iterations: 9) {
            for _ in 0..<20 {
                let loaded = await favCache.favorites(ownerUserID: owner)
                #expect(loaded.count == 150)
            }
        }

        await PerfBench.measureMainActorAsync("B2.3b_FileVisitsCache_20Reads_30Visits", warmup: 2, iterations: 9) {
            for _ in 0..<20 {
                let loaded = await visitsCache.state(ownerUserID: owner)
                #expect(loaded.visits.visits.count == 30)
            }
        }

        await PerfBench.measureMainActorAsync("B2.3c_FileCoupleDatesCache_20Reads_40Dates", warmup: 2, iterations: 9) {
            for _ in 0..<20 {
                let loaded = await datesCache.dates(ownerUserID: owner)
                #expect(loaded.countdowns.count == 40)
            }
        }
    }

    /// B2.4: `FileDailyAnswerMediaDraftStore.stagedMediaData` 30 repeated reads of a 1.5 MB photo
    /// on `@MainActor` (simulating 15 keystrokes in photo answer composer).
    @Test @MainActor func b2_4_dailyAnswerMediaDraftStoreReads() throws {
        let dir = PerfBench.tempDirectory("DailyAnswerDrafts")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileDailyAnswerMediaDraftStore(directoryURL: dir)
        let instanceID = PerfBench.deterministicUUID(74_000)
        let photoBytes = PerfBench.deterministicBytes(count: 1_500_000)
        try store.writeStagedMedia(photoBytes, instanceID: instanceID)

        PerfBench.measureSync("B2.4_DailyAnswerMediaDraftStore_30Reads_1.5MB", warmup: 1, iterations: 9) {
            for _ in 0..<30 {
                let data = store.stagedMediaData(instanceID: instanceID)
                #expect(data?.count == 1_500_000)
            }
        }
    }
}
